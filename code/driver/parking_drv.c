#include <linux/module.h>
#include <linux/kernel.h>
#include <linux/init.h>
#include <linux/fs.h>
#include <linux/miscdevice.h>
#include <linux/uaccess.h>
#include <linux/io.h>
#include <linux/interrupt.h>
#include <linux/irq.h>
#include <linux/irqdomain.h>
#include <linux/of.h>
#include <linux/of_irq.h>
#include <linux/wait.h>
#include <linux/spinlock.h>
#include <linux/mutex.h>

#define PARKING_BASE_ADDR   0x43C00000
#define PARKING_MAP_SIZE    0x1000
#define HW_SPI_IRQ_ID       61

#define REG_CTRL            0x00
#define REG_SW              0x04
#define REG_IRQ_CLR         0x08
#define REG_STATUS          0x0C
#define REG_ROI_X           0x10
#define REG_ROI_Y           0x14
#define REG_IMG_BASE        0x18
#define REG_IMG_META        0x1C
#define REG_RD_CNT          0x20
#define REG_WR_CNT          0x24
#define REG_THRESH          0x28

#define EVT_RING_SIZE       8

/* API 契約：sizeof == 20 Bytes */
struct parking_evt {
    u32 status;
    u32 roi_x;
    u32 roi_y;
    u32 rd_cnt;
    u32 wr_cnt;
};

/* API 契約：sizeof == 16 Bytes */
struct parking_cmd {
    u32 ctrl;
    u32 img_base;
    u32 img_meta;
    u32 thresh_cfg;
};

static void __iomem *ip_base;
static int linux_irq = -1;
static DECLARE_WAIT_QUEUE_HEAD(irq_wq);
static DEFINE_MUTEX(wr_lock);

/* ISR 快照環形緩衝區：先存狀態再寫 0x08 清中斷 */
static DEFINE_SPINLOCK(evt_lock);
static struct parking_evt evt_ring[EVT_RING_SIZE];
static unsigned int ring_head = 0, ring_tail = 0, ring_cnt = 0;

static irqreturn_t parking_isr(int irq, void *dev_id)
{
    struct parking_evt evt;
    unsigned long flags;

    evt.status = ioread32(ip_base + REG_STATUS);
    evt.roi_x  = ioread32(ip_base + REG_ROI_X);
    evt.roi_y  = ioread32(ip_base + REG_ROI_Y);
    evt.rd_cnt = ioread32(ip_base + REG_RD_CNT);
    evt.wr_cnt = ioread32(ip_base + REG_WR_CNT);

    /* bit[0] 清 IRQ 與 cause；bit[1] 清 AXI 錯誤鎖存 */
    iowrite32(0x03, ip_base + REG_IRQ_CLR);

    spin_lock_irqsave(&evt_lock, flags);
    if (ring_cnt < EVT_RING_SIZE) {
        evt_ring[ring_head] = evt;
        ring_head = (ring_head + 1) % EVT_RING_SIZE;
        ring_cnt++;
    }
    spin_unlock_irqrestore(&evt_lock, flags);

    wake_up_interruptible(&irq_wq);
    return IRQ_HANDLED;
}

static ssize_t parking_read(struct file *file, char __user *buf, size_t len, loff_t *off)
{
    struct parking_evt evt;
    unsigned long flags;

    if (len < sizeof(evt))
        return -EINVAL;

    if (wait_event_interruptible(irq_wq, ring_cnt > 0))
        return -ERESTARTSYS;

    spin_lock_irqsave(&evt_lock, flags);
    if (ring_cnt == 0) {
        spin_unlock_irqrestore(&evt_lock, flags);
        return -EAGAIN;
    }
    evt = evt_ring[ring_tail];
    ring_tail = (ring_tail + 1) % EVT_RING_SIZE;
    ring_cnt--;
    spin_unlock_irqrestore(&evt_lock, flags);

    if (copy_to_user(buf, &evt, sizeof(evt)))
        return -EFAULT;
    return sizeof(evt);
}

static ssize_t parking_write(struct file *file, const char __user *buf, size_t len, loff_t *off)
{
    struct parking_cmd cmd;

    if (len < sizeof(cmd))
        return -EINVAL;
    if (copy_from_user(&cmd, buf, sizeof(cmd)))
        return -EFAULT;

    mutex_lock(&wr_lock);
    if (cmd.img_base)   iowrite32(cmd.img_base,   ip_base + REG_IMG_BASE);
    if (cmd.img_meta)   iowrite32(cmd.img_meta,   ip_base + REG_IMG_META);
    if (cmd.thresh_cfg) iowrite32(cmd.thresh_cfg, ip_base + REG_THRESH);
    iowrite32(cmd.ctrl, ip_base + REG_CTRL);
    mutex_unlock(&wr_lock);

    return sizeof(cmd);
}

static const struct file_operations parking_fops = {
    .owner = THIS_MODULE,
    .read  = parking_read,
    .write = parking_write,
};

static struct miscdevice parking_miscdev = {
    .minor = MISC_DYNAMIC_MINOR,
    .name  = "parking_io",
    .fops  = &parking_fops,
    .mode  = 0666,
};

/* 相容 PetaLinux 2018.3 (Kernel 4.14)：動態映射 GIC SPI #61 */
static int map_hw_spi_irq(unsigned int hwirq)
{
    struct device_node *np;
    struct irq_domain *domain;
    struct of_phandle_args oirq;
    int irq = 0;

    np = of_find_node_by_name(NULL, "parking_ip");
    if (np) {
        irq = irq_of_parse_and_map(np, 0);
        of_node_put(np);
        if (irq > 0)
            return irq;
    }

    np = of_find_compatible_node(NULL, NULL, "arm,cortex-a9-gic");
    if (np) {
        domain = irq_find_host(np);
        if (domain) {
            irq = irq_find_mapping(domain, hwirq);
            if (irq <= 0 && hwirq >= 32) {
                oirq.np         = np;
                oirq.args_count = 3;
                oirq.args[0]    = 0;
                oirq.args[1]    = hwirq - 32;
                oirq.args[2]    = IRQ_TYPE_EDGE_RISING;
                irq = irq_create_of_mapping(&oirq);
            }
        }
        of_node_put(np);
    }
    return irq;
}

static int __init parking_init(void)
{
    int ret;

    ip_base = ioremap(PARKING_BASE_ADDR, PARKING_MAP_SIZE);
    if (!ip_base)
        return -ENOMEM;

    iowrite32(0x00, ip_base + REG_CTRL);
    iowrite32(0x03, ip_base + REG_IRQ_CLR);

    linux_irq = map_hw_spi_irq(HW_SPI_IRQ_ID);
    if (linux_irq <= 0) {
        pr_err("parking_io: failed to map SPI #%d\n", HW_SPI_IRQ_ID);
        iounmap(ip_base);
        return -ENODEV;
    }

    ret = request_irq(linux_irq, parking_isr, IRQF_TRIGGER_RISING, "parking_io_irq", NULL);
    if (ret) {
        pr_err("parking_io: request_irq(%d) failed: %d\n", linux_irq, ret);
        iounmap(ip_base);
        return ret;
    }

    ret = misc_register(&parking_miscdev);
    if (ret) {
        free_irq(linux_irq, NULL);
        iounmap(ip_base);
        return ret;
    }

    pr_info("parking_io: loaded, IRQ=%d mapped for SPI #%d\n", linux_irq, HW_SPI_IRQ_ID);
    return 0;
}

static void __exit parking_exit(void)
{
    misc_deregister(&parking_miscdev);
    if (linux_irq > 0)
        free_irq(linux_irq, NULL);
    if (ip_base) {
        iowrite32(0x03, ip_base + REG_IRQ_CLR);
        iounmap(ip_base);
    }
    pr_info("parking_io: unloaded\n");
}

module_init(parking_init);
module_exit(parking_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("Zynq-7020 Smart Parking PL Driver");
