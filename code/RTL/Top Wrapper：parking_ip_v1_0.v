`timescale 1 ns / 1 ps

module parking_ip_v1_0 #(
    parameter integer C_S00_AXI_DATA_WIDTH = 32,
    parameter integer C_S00_AXI_ADDR_WIDTH = 6,
    parameter integer DEBOUNCE_CYC         = 1_000_000,
    parameter integer BURST_LEN            = 16,
    parameter integer MAX_WIDTH            = 1280
)(
    // 外部板卡腳位
    input  wire [7:0] sws_8bits,
    output wire [7:0] leds_8bits,
    output wire       irq_out,

    // AXI4-Lite Slave (接 M_AXI_GP0, 0x43C0_0000)
    input  wire                                  S00_AXI_ACLK,
    input  wire                                  S00_AXI_ARESETN,
    input  wire [C_S00_AXI_ADDR_WIDTH-1:0]       S00_AXI_AWADDR,
    input  wire [2:0]                            S00_AXI_AWPROT,
    input  wire                                  S00_AXI_AWVALID,
    output wire                                  S00_AXI_AWREADY,
    input  wire [C_S00_AXI_DATA_WIDTH-1:0]       S00_AXI_WDATA,
    input  wire [(C_S00_AXI_DATA_WIDTH/8)-1:0]   S00_AXI_WSTRB,
    input  wire                                  S00_AXI_WVALID,
    output wire                                  S00_AXI_WREADY,
    output wire [1:0]                            S00_AXI_BRESP,
    output wire                                  S00_AXI_BVALID,
    input  wire                                  S00_AXI_BREADY,
    input  wire [C_S00_AXI_ADDR_WIDTH-1:0]       S00_AXI_ARADDR,
    input  wire [2:0]                            S00_AXI_ARPROT,
    input  wire                                  S00_AXI_ARVALID,
    output wire                                  S00_AXI_ARREADY,
    output wire [C_S00_AXI_DATA_WIDTH-1:0]       S00_AXI_RDATA,
    output wire [1:0]                            S00_AXI_RRESP,
    output wire                                  S00_AXI_RVALID,
    input  wire                                  S00_AXI_RREADY,

    // AXI4-Full Master (接 S_AXI_HP0)
    output wire [0:0]  M00_AXI_ARID,
    output wire [31:0] M00_AXI_ARADDR,
    output wire [7:0]  M00_AXI_ARLEN,
    output wire [2:0]  M00_AXI_ARSIZE,
    output wire [1:0]  M00_AXI_ARBURST,
    output wire        M00_AXI_ARLOCK,
    output wire [3:0]  M00_AXI_ARCACHE,
    output wire [2:0]  M00_AXI_ARPROT,
    output wire [3:0]  M00_AXI_ARQOS,
    output wire        M00_AXI_ARVALID,
    input  wire        M00_AXI_ARREADY,
    input  wire [0:0]  M00_AXI_RID,
    input  wire [31:0] M00_AXI_RDATA,
    input  wire [1:0]  M00_AXI_RRESP,
    input  wire        M00_AXI_RLAST,
    input  wire        M00_AXI_RVALID,
    output wire        M00_AXI_RREADY,
    output wire [0:0]  M00_AXI_AWID,
    output wire [31:0] M00_AXI_AWADDR,
    output wire [7:0]  M00_AXI_AWLEN,
    output wire [2:0]  M00_AXI_AWSIZE,
    output wire [1:0]  M00_AXI_AWBURST,
    output wire        M00_AXI_AWLOCK,
    output wire [3:0]  M00_AXI_AWCACHE,
    output wire [2:0]  M00_AXI_AWPROT,
    output wire [3:0]  M00_AXI_AWQOS,
    output wire        M00_AXI_AWVALID,
    input  wire        M00_AXI_AWREADY,
    output wire [31:0] M00_AXI_WDATA,
    output wire [3:0]  M00_AXI_WSTRB,
    output wire        M00_AXI_WLAST,
    output wire        M00_AXI_WVALID,
    input  wire        M00_AXI_WREADY,
    input  wire [0:0]  M00_AXI_BID,
    input  wire [1:0]  M00_AXI_BRESP,
    input  wire        M00_AXI_BVALID,
    output wire        M00_AXI_BREADY
);
    wire        start_accel_pulse, irq_clr_pulse, err_clr_pulse, gate_open_cmd;
    wire [31:0] img_base_addr, img_meta, thresh_cfg;
    wire [7:0]  sw_sync;
    wire [1:0]  irq_cause;
    wire        accel_busy, gate_actual_open, axi_err_latch;
    wire [15:0] roi_xmin, roi_xmax, roi_ymin, roi_ymax;
    wire [31:0] mem_rd_cnt, mem_wr_cnt;
    wire        pix_valid, pix_ready, frame_done, axi_err_pulse, accel_done_pulse;
    wire [31:0] pix_data;

    // 鎖存 W * H 乘法結果後再送出 start_d1 給 B3/B4（改善時序）
    reg [31:0] total_beats_reg;
    reg        start_d1;
    always @(posedge S00_AXI_ACLK or negedge S00_AXI_ARESETN) begin
        if (!S00_AXI_ARESETN) begin
            total_beats_reg <= 32'd0;
            start_d1        <= 1'b0;
        end else begin
            start_d1 <= start_accel_pulse;
            if (start_accel_pulse)
                total_beats_reg <= img_meta[15:0] * img_meta[31:16];
        end
    end

    // B1: 感測去彈跳、中斷鎖存與硬體防砸
    sensor_gate_ctrl #(
        .DEBOUNCE_CYC(DEBOUNCE_CYC)
    ) u_b1 (
        .clk              (S00_AXI_ACLK),
        .rst_n            (S00_AXI_ARESETN),
        .sws_8bits        (sws_8bits),
        .accel_done_pulse (accel_done_pulse),
        .axi_err_pulse    (axi_err_pulse),
        .gate_open_cmd    (gate_open_cmd),
        .irq_clr          (irq_clr_pulse),
        .err_clr          (err_clr_pulse | start_accel_pulse),
        .irq_out          (irq_out),
        .irq_cause        (irq_cause),
        .axi_err_latch    (axi_err_latch),
        .gate_actual_open (gate_actual_open),
        .sw_sync          (sw_sync),
        .leds_8bits       (leds_8bits)
    );

    // B2: AXI4-Lite Slave 暫存器映射
    parking_ip_S00_AXI #(
        .C_S_AXI_DATA_WIDTH(C_S00_AXI_DATA_WIDTH),
        .C_S_AXI_ADDR_WIDTH(C_S00_AXI_ADDR_WIDTH)
    ) u_b2 (
        .start_accel_pulse(start_accel_pulse),
        .gate_open_cmd    (gate_open_cmd),
        .irq_clr_pulse    (irq_clr_pulse),
        .err_clr_pulse    (err_clr_pulse),
        .img_base_addr    (img_base_addr),
        .img_meta         (img_meta),
        .thresh_cfg       (thresh_cfg),
        .sw_sync          (sw_sync),
        .irq_cause        (irq_cause),
        .accel_busy       (accel_busy),
        .gate_actual_open (gate_actual_open),
        .axi_err_latch    (axi_err_latch),
        .roi_xmin         (roi_xmin),
        .roi_xmax         (roi_xmax),
        .roi_ymin         (roi_ymin),
        .roi_ymax         (roi_ymax),
        .mem_rd_cnt       (mem_rd_cnt),
        .mem_wr_cnt       (mem_wr_cnt),
        .S_AXI_ACLK       (S00_AXI_ACLK),
        .S_AXI_ARESETN    (S00_AXI_ARESETN),
        .S_AXI_AWADDR     (S00_AXI_AWADDR),
        .S_AXI_AWPROT     (S00_AXI_AWPROT),
        .S_AXI_AWVALID    (S00_AXI_AWVALID),
        .S_AXI_AWREADY    (S00_AXI_AWREADY),
        .S_AXI_WDATA      (S00_AXI_WDATA),
        .S_AXI_WSTRB      (S00_AXI_WSTRB),
        .S_AXI_WVALID     (S00_AXI_WVALID),
        .S_AXI_WREADY     (S00_AXI_WREADY),
        .S_AXI_BRESP      (S00_AXI_BRESP),
        .S_AXI_BVALID     (S00_AXI_BVALID),
        .S_AXI_BREADY     (S00_AXI_BREADY),
        .S_AXI_ARADDR     (S00_AXI_ARADDR),
        .S_AXI_ARPROT     (S00_AXI_ARPROT),
        .S_AXI_ARVALID    (S00_AXI_ARVALID),
        .S_AXI_ARREADY    (S00_AXI_ARREADY),
        .S_AXI_RDATA      (S00_AXI_RDATA),
        .S_AXI_RRESP      (S00_AXI_RRESP),
        .S_AXI_RVALID     (S00_AXI_RVALID),
        .S_AXI_RREADY     (S00_AXI_RREADY)
    );

    // B3: AXI4-Full Master Burst-16 讀 DDR3
    axi_master_reader #(
        .BURST_LEN(BURST_LEN)
    ) u_b3 (
        .clk           (S00_AXI_ACLK),
        .rst_n         (S00_AXI_ARESETN),
        .start         (start_d1),
        .base_addr     (img_base_addr),
        .total_beats   (total_beats_reg),
        .pix_valid     (pix_valid),
        .pix_data      (pix_data),
        .pix_ready     (pix_ready),
        .frame_done    (frame_done),
        .axi_err_pulse (axi_err_pulse),
        .mem_rd_cnt    (mem_rd_cnt),
        .mem_wr_cnt    (mem_wr_cnt),
        .M_AXI_ARID    (M00_AXI_ARID),
        .M_AXI_ARADDR  (M00_AXI_ARADDR),
        .M_AXI_ARLEN   (M00_AXI_ARLEN),
        .M_AXI_ARSIZE  (M00_AXI_ARSIZE),
        .M_AXI_ARBURST (M00_AXI_ARBURST),
        .M_AXI_ARLOCK  (M00_AXI_ARLOCK),
        .M_AXI_ARCACHE (M00_AXI_ARCACHE),
        .M_AXI_ARPROT  (M00_AXI_ARPROT),
        .M_AXI_ARQOS   (M00_AXI_ARQOS),
        .M_AXI_ARVALID (M00_AXI_ARVALID),
        .M_AXI_ARREADY (M00_AXI_ARREADY),
        .M_AXI_RID     (M00_AXI_RID),
        .M_AXI_RDATA   (M00_AXI_RDATA),
        .M_AXI_RRESP   (M00_AXI_RRESP),
        .M_AXI_RLAST   (M00_AXI_RLAST),
        .M_AXI_RVALID  (M00_AXI_RVALID),
        .M_AXI_RREADY  (M00_AXI_RREADY),
        .M_AXI_AWID    (M00_AXI_AWID),
        .M_AXI_AWADDR  (M00_AXI_AWADDR),
        .M_AXI_AWLEN   (M00_AXI_AWLEN),
        .M_AXI_AWSIZE  (M00_AXI_AWSIZE),
        .M_AXI_AWBURST (M00_AXI_AWBURST),
        .M_AXI_AWLOCK  (M00_AXI_AWLOCK),
        .M_AXI_AWCACHE (M00_AXI_AWCACHE),
        .M_AXI_AWPROT  (M00_AXI_AWPROT),
        .M_AXI_AWQOS   (M00_AXI_AWQOS),
        .M_AXI_AWVALID (M00_AXI_AWVALID),
        .M_AXI_AWREADY (M00_AXI_AWREADY),
        .M_AXI_WDATA   (M00_AXI_WDATA),
        .M_AXI_WSTRB   (M00_AXI_WSTRB),
        .M_AXI_WLAST   (M00_AXI_WLAST),
        .M_AXI_WVALID  (M00_AXI_WVALID),
        .M_AXI_WREADY  (M00_AXI_WREADY),
        .M_AXI_BID     (M00_AXI_BID),
        .M_AXI_BRESP   (M00_AXI_BRESP),
        .M_AXI_BVALID  (M00_AXI_BVALID),
        .M_AXI_BREADY  (M00_AXI_BREADY)
    );

    // B4: 車牌 ROI 定位加速器
    plate_roi_accel #(
        .MAX_WIDTH(MAX_WIDTH)
    ) u_b4 (
        .clk              (S00_AXI_ACLK),
        .rst_n            (S00_AXI_ARESETN),
        .start            (start_d1),
        .abort            (axi_err_pulse),
        .img_w            (img_meta[15:0]),
        .img_h            (img_meta[31:16]),
        .edge_th          (thresh_cfg[7:0]),
        .row_th           (thresh_cfg[23:8]),
        .pix_valid        (pix_valid),
        .rgb_in           (pix_data[23:0]),
        .pix_ready        (pix_ready),
        .frame_done_in    (frame_done),
        .accel_busy       (accel_busy),
        .accel_done_pulse (accel_done_pulse),
        .roi_xmin         (roi_xmin),
        .roi_xmax         (roi_xmax),
        .roi_ymin         (roi_ymin),
        .roi_ymax         (roi_ymax)
    );
endmodule
