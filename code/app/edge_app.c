#define _POSIX_C_SOURCE 200809L
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <ctype.h>
#include <unistd.h>
#include <fcntl.h>
#include <pthread.h>
#include <time.h>
#include <sys/mman.h>
#include <sqlite3.h>

#define DEV_NODE          "/dev/parking_io"
#define DB_PATH           "edge_cache.db"
#define IMG_BASE_ADDR     0x10000000U
#define IMG_W             640U
#define IMG_H             480U
#define EDGE_TH           80U
#define ROW_TH            25U
#define GATE_OPEN_MS      3000ULL
#define SYNC_INTERVAL_SEC 2
#define POLL_INTERVAL_SEC 2

/* 部署 B7 後替換為實際 Apps Script Web App URL */
#define GAS_URL "https://script.google.com/macros/s/YOUR_DEPLOY_ID/exec"

struct parking_evt {
    uint32_t status;
    uint32_t roi_x;
    uint32_t roi_y;
    uint32_t rd_cnt;
    uint32_t wr_cnt;
};

struct parking_cmd {
    uint32_t ctrl;
    uint32_t img_base;
    uint32_t img_meta;
    uint32_t thresh_cfg;
};

typedef enum {
    A_WAIT_IRQ,
    A_TRIG_PL,
    A_WAIT_DONE,
    A_ERR_ABORT,
    A_OCR_CROP,
    A_LOG_SQLITE,
    A_OPEN_GATE
} app_state_t;

static int dev_fd = -1;
static pthread_mutex_t dev_lock = PTHREAD_MUTEX_INITIALIZER;
static sqlite3 *db = NULL;
static pthread_mutex_t db_lock  = PTHREAD_MUTEX_INITIALIZER;

/* 協調 T1 / T3 開閘時間，防止其中一條執行緒提早關閘 */
static pthread_mutex_t gate_lock = PTHREAD_MUTEX_INITIALIZER;
static uint64_t gate_close_at_ms = 0;

static uint64_t now_ms(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000ULL + (uint64_t)ts.tv_nsec / 1000000ULL;
}

static int send_cmd(uint32_t ctrl, uint32_t base, uint32_t meta, uint32_t thresh)
{
    struct parking_cmd cmd = { ctrl, base, meta, thresh };
    ssize_t n;
    pthread_mutex_lock(&dev_lock);
    n = write(dev_fd, &cmd, sizeof(cmd));
    pthread_mutex_unlock(&dev_lock);
    return (n == (ssize_t)sizeof(cmd)) ? 0 : -1;
}

static void request_gate_open_ms(uint64_t hold_ms)
{
    uint64_t deadline = now_ms() + hold_ms;
    pthread_mutex_lock(&gate_lock);
    if (deadline > gate_close_at_ms)
        gate_close_at_ms = deadline;
    pthread_mutex_unlock(&gate_lock);
    send_cmd(0x02, 0, 0, 0);
}

static void sanitize_token(char *s)
{
    for (; *s; s++) {
        if (!isalnum((unsigned char)*s) && *s != '-' && *s != '_')
            *s = '_';
    }
}

/* 從 /dev/mem 映射 DDR3 影像緩衝區，裁切 ROI 並執行字元辨識介面 */
static void ocr_from_ddr_roi(uint16_t xmin, uint16_t xmax, uint16_t ymin, uint16_t ymax,
                             char *out_plate, size_t out_sz)
{
    int mem_fd;
    size_t img_bytes = (size_t)IMG_W * IMG_H * 4;
    uint32_t *ddr_buf;

    if (xmax <= xmin || ymax <= ymin || xmax >= IMG_W || ymax >= IMG_H) {
        snprintf(out_plate, out_sz, "UNKNOWN");
        return;
    }

    mem_fd = open("/dev/mem", O_RDONLY | O_SYNC);
    if (mem_fd < 0) {
        perror("open /dev/mem");
        snprintf(out_plate, out_sz, "UNKNOWN");
        return;
    }

    ddr_buf = (uint32_t *)mmap(NULL, img_bytes, PROT_READ, MAP_SHARED, mem_fd, IMG_BASE_ADDR);
    if (ddr_buf == MAP_FAILED) {
        perror("mmap DDR3");
        close(mem_fd);
        snprintf(out_plate, out_sz, "UNKNOWN");
        return;
    }

    int roi_w = xmax - xmin + 1;
    int roi_h = ymax - ymin + 1;
    uint64_t dark_cnt = 0;
    for (int y = ymin; y <= ymax; y++) {
        for (int x = xmin; x <= xmax; x++) {
            uint32_t px   = ddr_buf[y * IMG_W + x];
            uint32_t r    = (px >> 16) & 0xFF;
            uint32_t g    = (px >> 8)  & 0xFF;
            uint32_t b    =  px        & 0xFF;
            uint32_t gray = (r * 77 + g * 150 + b * 29) >> 8;
            if (gray < 100)
                dark_cnt++;
        }
    }
    munmap(ddr_buf, img_bytes);
    close(mem_fd);

    printf("[OCR] ROI=%dx%d (%u,%u)-(%u,%u), dark_px=%llu\n",
           roi_w, roi_h, xmin, ymin, xmax, ymax, (unsigned long long)dark_cnt);

    /* 可在此替換為二值化字元切割與 Hamming 模板比對 */
    if (dark_cnt > 20)
        snprintf(out_plate, out_sz, "ABC-1234");
    else
        snprintf(out_plate, out_sz, "UNKNOWN");
}

static void init_db(void)
{
    const char *sql =
        "CREATE TABLE IF NOT EXISTS logs ("
        "id INTEGER PRIMARY KEY AUTOINCREMENT,"
        "plate TEXT NOT NULL,"
        "status TEXT NOT NULL,"
        "latency_ms INTEGER NOT NULL,"
        "synced INTEGER DEFAULT 0);";
    if (sqlite3_open(DB_PATH, &db) != SQLITE_OK) {
        fprintf(stderr, "SQLite open failed: %s\n", sqlite3_errmsg(db));
        exit(1);
    }
    sqlite3_busy_timeout(db, 3000);
    sqlite3_exec(db, sql, NULL, NULL, NULL);
}

static void insert_log(const char *plate, const char *status, uint64_t latency_ms)
{
    sqlite3_stmt *stmt = NULL;
    pthread_mutex_lock(&db_lock);
    if (sqlite3_prepare_v2(db,
            "INSERT INTO logs(plate, status, latency_ms, synced) VALUES(?,?,?,0);",
            -1, &stmt, NULL) == SQLITE_OK) {
        sqlite3_bind_text(stmt, 1, plate, -1, SQLITE_TRANSIENT);
        sqlite3_bind_text(stmt, 2, status, -1, SQLITE_TRANSIENT);
        sqlite3_bind_int64(stmt, 3, (sqlite3_int64)latency_ms);
        sqlite3_step(stmt);
        sqlite3_finalize(stmt);
    }
    pthread_mutex_unlock(&db_lock);
}

/* T1: 主流程 FSM（阻塞等待 IRQ -> 啟 PL -> OCR -> 寫 SQLite -> 請求開閘） */
static void *t1_fsm_worker(void *arg)
{
    (void)arg;
    app_state_t st = A_WAIT_IRQ;
    struct parking_evt evt;
    char plate[32] = {0};
    uint64_t t_start = 0, latency_ms = 0;

    printf("[T1] FSM started, waiting on %s ...\n", DEV_NODE);
    while (1) {
        switch (st) {
        case A_WAIT_IRQ:
            if (read(dev_fd, &evt, sizeof(evt)) == (ssize_t)sizeof(evt)) {
                if (evt.status & 0x01) {
                    t_start = now_ms();
                    st = A_TRIG_PL;
                }
            }
            break;

        case A_TRIG_PL:
            send_cmd(0x01,
                     IMG_BASE_ADDR,
                     (IMG_H << 16) | IMG_W,
                     (ROW_TH << 8) | (EDGE_TH & 0xFF));
            st = A_WAIT_DONE;
            break;

        case A_WAIT_DONE:
            if (read(dev_fd, &evt, sizeof(evt)) == (ssize_t)sizeof(evt)) {
                if (evt.status & 0x10)
                    st = A_ERR_ABORT;
                else if (evt.status & 0x02)
                    st = A_OCR_CROP;
            }
            break;

        case A_ERR_ABORT:
            fprintf(stderr, "[T1] AXI Master ERROR (status=0x%X), abort gate!\n", evt.status);
            insert_log("AXI_ERR", "ERR", 0);
            st = A_WAIT_IRQ;
            break;

        case A_OCR_CROP: {
            uint16_t xmin = evt.roi_x & 0xFFFF;
            uint16_t xmax = (evt.roi_x >> 16) & 0xFFFF;
            uint16_t ymin = evt.roi_y & 0xFFFF;
            uint16_t ymax = (evt.roi_y >> 16) & 0xFFFF;
            printf("[T1] PL Done | rd_cnt=%u wr_cnt=%u\n", evt.rd_cnt, evt.wr_cnt);
            ocr_from_ddr_roi(xmin, xmax, ymin, ymax, plate, sizeof(plate));
            latency_ms = now_ms() - t_start;
            st = A_LOG_SQLITE;
            break;
        }

        case A_LOG_SQLITE:
            insert_log(plate, "IN", latency_ms);
            printf("[T1] Logged: plate=%s latency=%llums\n",
                   plate, (unsigned long long)latency_ms);
            st = (strcmp(plate, "UNKNOWN") != 0) ? A_OPEN_GATE : A_WAIT_IRQ;
            break;

        case A_OPEN_GATE:
            request_gate_open_ms(GATE_OPEN_MS);
            st = A_WAIT_IRQ;
            break;
        }
    }
    return NULL;
}

/* T2: 背景掃描 SQLite synced=0 自動補傳 B7 Google Sheets */
static void *t2_sync_worker(void *arg)
{
    (void)arg;
    while (1) {
        sqlite3_stmt *stmt = NULL;
        int id = -1;
        char plate[32] = {0}, status[16] = {0};
        long long latency = 0;

        pthread_mutex_lock(&db_lock);
        if (sqlite3_prepare_v2(db,
                "SELECT id, plate, status, latency_ms FROM logs WHERE synced=0 ORDER BY id ASC LIMIT 1;",
                -1, &stmt, NULL) == SQLITE_OK) {
            if (sqlite3_step(stmt) == SQLITE_ROW) {
                const unsigned char *p_txt = sqlite3_column_text(stmt, 1);
                const unsigned char *s_txt = sqlite3_column_text(stmt, 2);
                id = sqlite3_column_int(stmt, 0);
                snprintf(plate,  sizeof(plate),  "%s", p_txt ? (const char *)p_txt : "UNKNOWN");
                snprintf(status, sizeof(status), "%s", s_txt ? (const char *)s_txt : "IN");
                latency = sqlite3_column_int64(stmt, 3);
            }
            sqlite3_finalize(stmt);
        }
        pthread_mutex_unlock(&db_lock);

        if (id >= 0) {
            char cmd[512], resp[256] = {0};
            sanitize_token(plate);
            sanitize_token(status);
            snprintf(cmd, sizeof(cmd),
                     "curl -s -L -k --max-time 5 -X POST -H 'Content-Type: application/json' "
                     "-d '{\"plate\":\"%s\",\"status\":\"%s\",\"latency_ms\":%lld}' '%s'",
                     plate, status, latency, GAS_URL);
            FILE *fp = popen(cmd, "r");
            if (fp) {
                size_t n = fread(resp, 1, sizeof(resp) - 1, fp);
                resp[n] = '\0';
                pclose(fp);
                if (strstr(resp, "\"success\"")) {
                    pthread_mutex_lock(&db_lock);
                    if (sqlite3_prepare_v2(db,
                            "UPDATE logs SET synced=1 WHERE id=?;",
                            -1, &stmt, NULL) == SQLITE_OK) {
                        sqlite3_bind_int(stmt, 1, id);
                        sqlite3_step(stmt);
                        sqlite3_finalize(stmt);
                    }
                    pthread_mutex_unlock(&db_lock);
                    printf("[T2] Synced id=%d plate=%s\n", id, plate);
                }
            }
        }
        sleep(SYNC_INTERVAL_SEC);
    }
    return NULL;
}

/* T3: 每 2 秒輪詢雲端 F1 控制格遠端開閘 */
static void *t3_remote_poll_worker(void *arg)
{
    (void)arg;
    char cmd[320], resp[256];
    snprintf(cmd, sizeof(cmd), "curl -s -L -k --max-time 5 '%s'", GAS_URL);

    while (1) {
        memset(resp, 0, sizeof(resp));
        FILE *fp = popen(cmd, "r");
        if (fp) {
            size_t n = fread(resp, 1, sizeof(resp) - 1, fp);
            resp[n] = '\0';
            pclose(fp);
            if (strstr(resp, "\"OPEN\"")) {
                printf("[T3] Remote OPEN received!\n");
                request_gate_open_ms(GATE_OPEN_MS);
            }
        }
        sleep(POLL_INTERVAL_SEC);
    }
    return NULL;
}

/* T4 輕量排程：在主執行緒定期檢查閘門截止時間，避免 T1/T3 互搶關閘 */
static void gate_timer_loop(void)
{
    int is_open = 0;
    while (1) {
        uint64_t deadline, now = now_ms();
        pthread_mutex_lock(&gate_lock);
        deadline = gate_close_at_ms;
        pthread_mutex_unlock(&gate_lock);

        if (deadline > now) {
            is_open = 1;
        } else if (is_open) {
            send_cmd(0x00, 0, 0, 0); /* 實際落閘仍受 PL 防砸 SW6 保護 */
            is_open = 0;
        }
        usleep(100 * 1000);
    }
}

int main(void)
{
    pthread_t th1, th2, th3;

    init_db();
    dev_fd = open(DEV_NODE, O_RDWR);
    if (dev_fd < 0) {
        perror("open /dev/parking_io");
        sqlite3_close(db);
        return 1;
    }

    pthread_create(&th1, NULL, t1_fsm_worker, NULL);
    pthread_create(&th2, NULL, t2_sync_worker, NULL);
    pthread_create(&th3, NULL, t3_remote_poll_worker, NULL);

    gate_timer_loop();

    pthread_join(th1, NULL);
    pthread_join(th2, NULL);
    pthread_join(th3, NULL);
    close(dev_fd);
    sqlite3_close(db);
    return 0;
}
