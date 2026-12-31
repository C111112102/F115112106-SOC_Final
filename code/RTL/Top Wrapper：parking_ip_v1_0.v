`timescale 1 ns / 1 ps

module parking_ip_v1_0 #(
    parameter integer C_S00_AXI_DATA_WIDTH = 32,
    parameter integer C_S00_AXI_ADDR_WIDTH = 6,
    parameter integer BURST_LEN            = 16,
    parameter integer MAX_IMG_WIDTH        = 1280,
    parameter integer DEBOUNCE_CYC         = 1_000_000
)(
    // 外部實體腳位與中斷
    input  wire [7:0] sws_8bits,
    output wire [7:0] leds_8bits,
    output wire       irq_out,

    // AXI4-Lite Slave (接 M_AXI_GP0)
    input  wire                                  s00_axi_aclk,
    input  wire                                  s00_axi_aresetn,
    input  wire [C_S00_AXI_ADDR_WIDTH-1:0]       s00_axi_awaddr,
    input  wire [2:0]                            s00_axi_awprot,
    input  wire                                  s00_axi_awvalid,
    output wire                                  s00_axi_awready,
    input  wire [C_S00_AXI_DATA_WIDTH-1:0]       s00_axi_wdata,
    input  wire [(C_S00_AXI_DATA_WIDTH/8)-1:0]   s00_axi_wstrb,
    input  wire                                  s00_axi_wvalid,
    output wire                                  s00_axi_wready,
    output wire [1:0]                            s00_axi_bresp,
    output wire                                  s00_axi_bvalid,
    input  wire                                  s00_axi_bready,
    input  wire [C_S00_AXI_ADDR_WIDTH-1:0]       s00_axi_araddr,
    input  wire [2:0]                            s00_axi_arprot,
    input  wire                                  s00_axi_arvalid,
    output wire                                  s00_axi_arready,
    output wire [C_S00_AXI_DATA_WIDTH-1:0]       s00_axi_rdata,
    output wire [1:0]                            s00_axi_rresp,
    output wire                                  s00_axi_rvalid,
    input  wire                                  s00_axi_rready,

    // AXI4-Full Master (接 S_AXI_HP0，共時脈 s00_axi_aclk)
    output wire [0:0]  m00_axi_aruser, // 若 Vivado 未要求可移除
    output wire [0:0]  m00_axi_arid,
    output wire [31:0] m00_axi_araddr,
    output wire [7:0]  m00_axi_arlen,
    output wire [2:0]  m00_axi_arsize,
    output wire [1:0]  m00_axi_arburst,
    output wire        m00_axi_arlock,
    output wire [3:0]  m00_axi_arcache,
    output wire [2:0]  m00_axi_arprot,
    output wire [3:0]  m00_axi_arqos,
    output wire        m00_axi_arvalid,
    input  wire        m00_axi_arready,
    input  wire [0:0]  m00_axi_rid,
    input  wire [31:0] m00_axi_rdata,
    input  wire [1:0]  m00_axi_rresp,
    input  wire        m00_axi_rlast,
    input  wire        m00_axi_rvalid,
    output wire        m00_axi_rready,

    output wire [0:0]  m00_axi_awid,
    output wire [31:0] m00_axi_awaddr,
    output wire [7:0]  m00_axi_awlen,
    output wire [2:0]  m00_axi_awsize,
    output wire [1:0]  m00_axi_awburst,
    output wire        m00_axi_awlock,
    output wire [3:0]  m00_axi_awcache,
    output wire [2:0]  m00_axi_awprot,
    output wire [3:0]  m00_axi_awqos,
    output wire        m00_axi_awvalid,
    input  wire        m00_axi_awready,
    output wire [31:0] m00_axi_wdata,
    output wire [3:0]  m00_axi_wstrb,
    output wire        m00_axi_wlast,
    output wire        m00_axi_wvalid,
    input  wire        m00_axi_wready,
    input  wire [0:0]  m00_axi_bid,
    input  wire [1:0]  m00_axi_bresp,
    input  wire        m00_axi_bvalid,
    output wire        m00_axi_bready
);
    assign m00_axi_aruser = 1'b0;

    wire        start_accel_pulse;
    wire        gate_open_cmd;
    wire        irq_clr_pulse;
    wire        err_clr_pulse;
    wire [31:0] img_base_addr;
    wire [31:0] img_meta;
    wire [31:0] thresh_cfg;

    wire [7:0]  sw_sync;
    wire [1:0]  irq_cause;
    wire        axi_err_latch;
    wire        gate_actual_open;

    wire        b3_busy, b4_busy;
    wire        accel_busy        = b3_busy | b4_busy;
    wire        start_accel_valid = start_accel_pulse & ~accel_busy;
    wire        err_clr_sig       = err_clr_pulse | start_accel_valid;

    wire        pix_valid;
    wire [31:0] pix_data;
    wire        pix_ready;
    wire        b3_frame_done;
    wire        axi_err_pulse;
    wire [31:0] mem_rd_cnt;
    wire [31:0] mem_wr_cnt;

    wire        accel_done_pulse;
    wire [15:0] roi_xmin, roi_xmax, roi_ymin, roi_ymax;

    wire [15:0] cfg_img_w   = img_meta[15:0];
    wire [15:0] cfg_img_h   = img_meta[31:16];
    wire [31:0] total_beats = cfg_img_w * cfg_img_h;
    wire [7:0]  cfg_edge_th = thresh_cfg[7:0];
    wire [15:0] cfg_row_th  = thresh_cfg[23:8];

    // B1: 感測中斷與防砸安全互鎖
    sensor_gate_ctrl #(
        .DEBOUNCE_CYC(DEBOUNCE_CYC)
    ) u_b1_sensor_gate (
        .clk              (s00_axi_aclk),
        .rst_n            (s00_axi_aresetn),
        .sws_8bits        (sws_8bits),
        .accel_done_pulse (accel_done_pulse),
        .axi_err_pulse    (axi_err_pulse),
        .gate_open_cmd    (gate_open_cmd),
        .irq_clr          (irq_clr_pulse),
        .err_clr          (err_clr_sig),
        .irq_out          (irq_out),
        .irq_cause        (irq_cause),
        .axi_err_latch    (axi_err_latch),
        .gate_actual_open (gate_actual_open),
        .sw_sync          (sw_sync),
        .leds_8bits       (leds_8bits)
    );

    // B2: AXI4-Lite Slave Wrapper
    parking_ip_S00_AXI #(
        .C_S_AXI_DATA_WIDTH(C_S00_AXI_DATA_WIDTH),
        .C_S_AXI_ADDR_WIDTH(C_S00_AXI_ADDR_WIDTH)
    ) u_b2_axi_lite (
        .start_accel_pulse (start_accel_pulse),
        .gate_open_cmd     (gate_open_cmd),
        .irq_clr_pulse     (irq_clr_pulse),
        .err_clr_pulse     (err_clr_pulse),
        .img_base_addr     (img_base_addr),
        .img_meta          (img_meta),
        .thresh_cfg        (thresh_cfg),
        .sw_sync           (sw_sync),
        .irq_cause         (irq_cause),
        .accel_busy        (accel_busy),
        .gate_actual_open  (gate_actual_open),
        .axi_err_latch     (axi_err_latch),
        .roi_xmin          (roi_xmin),
        .roi_xmax          (roi_xmax),
        .roi_ymin          (roi_ymin),
        .roi_ymax          (roi_ymax),
        .mem_rd_cnt        (mem_rd_cnt),
        .mem_wr_cnt        (mem_wr_cnt),
        .S_AXI_ACLK        (s00_axi_aclk),
        .S_AXI_ARESETN     (s00_axi_aresetn),
        .S_AXI_AWADDR      (s00_axi_awaddr),
        .S_AXI_AWPROT      (s00_axi_awprot),
        .S_AXI_AWVALID     (s00_axi_awvalid),
        .S_AXI_AWREADY     (s00_axi_awready),
        .S_AXI_WDATA       (s00_axi_wdata),
        .S_AXI_WSTRB       (s00_axi_wstrb),
        .S_AXI_WVALID      (s00_axi_wvalid),
        .S_AXI_WREADY      (s00_axi_wready),
        .S_AXI_BRESP       (s00_axi_bresp),
        .S_AXI_BVALID      (s00_axi_bvalid),
        .S_AXI_BREADY      (s00_axi_bready),
        .S_AXI_ARADDR      (s00_axi_araddr),
        .S_AXI_ARPROT      (s00_axi_arprot),
        .S_AXI_ARVALID     (s00_axi_arvalid),
        .S_AXI_ARREADY     (s00_axi_arready),
        .S_AXI_RDATA       (s00_axi_rdata),
        .S_AXI_RRESP       (s00_axi_rresp),
        .S_AXI_RVALID      (s00_axi_rvalid),
        .S_AXI_RREADY      (s00_axi_rready)
    );

    // B3: AXI4-Full Master Burst-16 Reader
    axi_master_reader #(
        .BURST_LEN(BURST_LEN)
    ) u_b3_axi_master (
        .clk           (s00_axi_aclk),
        .rst_n         (s00_axi_aresetn),
        .start         (start_accel_valid),
        .base_addr     (img_base_addr),
        .total_beats   (total_beats),
        .pix_valid     (pix_valid),
        .pix_data      (pix_data),
        .pix_ready     (pix_ready),
        .busy          (b3_busy),
        .frame_done    (b3_frame_done),
        .axi_err_pulse (axi_err_pulse),
        .mem_rd_cnt    (mem_rd_cnt),
        .mem_wr_cnt    (mem_wr_cnt),
        .M_AXI_ARID    (m00_axi_arid),
        .M_AXI_ARADDR  (m00_axi_araddr),
        .M_AXI_ARLEN   (m00_axi_arlen),
        .M_AXI_ARSIZE  (m00_axi_arsize),
        .M_AXI_ARBURST (m00_axi_arburst),
        .M_AXI_ARLOCK  (m00_axi_arlock),
        .M_AXI_ARCACHE (m00_axi_arcache),
        .M_AXI_ARPROT  (m00_axi_arprot),
        .M_AXI_ARQOS   (m00_axi_arqos),
        .M_AXI_ARVALID (m00_axi_arvalid),
        .M_AXI_ARREADY (m00_axi_arready),
        .M_AXI_RID     (m00_axi_rid),
        .M_AXI_RDATA   (m00_axi_rdata),
        .M_AXI_RRESP   (m00_axi_rresp),
        .M_AXI_RLAST   (m00_axi_rlast),
        .M_AXI_RVALID  (m00_axi_rvalid),
        .M_AXI_RREADY  (m00_axi_rready),
        .M_AXI_AWID    (m00_axi_awid),
        .M_AXI_AWADDR  (m00_axi_awaddr),
        .M_AXI_AWLEN   (m00_axi_awlen),
        .M_AXI_AWSIZE  (m00_axi_awsize),
        .M_AXI_AWBURST (m00_axi_awburst),
        .M_AXI_AWLOCK  (m00_axi_awlock),
        .M_AXI_AWCACHE (m00_axi_awcache),
        .M_AXI_AWPROT  (m00_axi_awprot),
        .M_AXI_AWQOS   (m00_axi_awqos),
        .M_AXI_AWVALID (m00_axi_awvalid),
        .M_AXI_AWREADY (m00_axi_awready),
        .M_AXI_WDATA   (m00_axi_wdata),
        .M_AXI_WSTRB   (m00_axi_wstrb),
        .M_AXI_WLAST   (m00_axi_wlast),
        .M_AXI_WVALID  (m00_axi_wvalid),
        .M_AXI_WREADY  (m00_axi_wready),
        .M_AXI_BID     (m00_axi_bid),
        .M_AXI_BRESP   (m00_axi_bresp),
        .M_AXI_BVALID  (m00_axi_bvalid),
        .M_AXI_BREADY  (m00_axi_bready)
    );

    // B4: 車牌 ROI 定位加速器
    plate_roi_accel #(
        .MAX_IMG_WIDTH(MAX_IMG_WIDTH)
    ) u_b4_roi_accel (
        .clk              (s00_axi_aclk),
        .rst_n            (s00_axi_aresetn),
        .start            (start_accel_valid),
        .abort            (axi_err_pulse),
        .img_w            (cfg_img_w),
        .img_h            (cfg_img_h),
        .edge_th          (cfg_edge_th),
        .row_th           (cfg_row_th),
        .pix_valid        (pix_valid),
        .rgb_in           (pix_data[23:0]),
        .pix_ready        (pix_ready),
        .accel_busy       (b4_busy),
        .accel_done_pulse (accel_done_pulse),
        .roi_xmin         (roi_xmin),
        .roi_xmax         (roi_xmax),
        .roi_ymin         (roi_ymin),
        .roi_ymax         (roi_ymax)
    );
endmodule
