`timescale 1 ns / 1 ps

module parking_ip_S00_AXI #(
    parameter integer C_S_AXI_DATA_WIDTH = 32,
    parameter integer C_S_AXI_ADDR_WIDTH = 6   // 0x00 ~ 0x3F
)(
    // 連接 B1 / B3 / B4 內部訊號
    output reg         start_accel_pulse, // 0x00[0] 單拍自清除
    output reg         gate_open_cmd,     // 0x00[1]
    output reg         irq_clr_pulse,     // 0x08[0] 單拍自清除
    output reg         err_clr_pulse,     // 0x08[1] 單拍自清除
    output reg  [31:0] img_base_addr,     // 0x18
    output reg  [31:0] img_meta,          // 0x1C [15:0]=W, [31:16]=H
    output reg  [31:0] thresh_cfg,        // 0x28 [7:0]=EDGE_TH, [23:8]=ROW_TH

    input  wire [7:0]  sw_sync,           // 0x04
    input  wire [1:0]  irq_cause,         // 0x0C[1:0]
    input  wire        accel_busy,        // 0x0C[2]
    input  wire        gate_actual_open,  // 0x0C[3]
    input  wire        axi_err_latch,     // 0x0C[4]
    input  wire [15:0] roi_xmin, roi_xmax,// 0x10
    input  wire [15:0] roi_ymin, roi_ymax,// 0x14
    input  wire [31:0] mem_rd_cnt,        // 0x20
    input  wire [31:0] mem_wr_cnt,        // 0x24

    // 標準 AXI4-Lite Slave 介面
    input  wire                              S_AXI_ACLK,
    input  wire                              S_AXI_ARESETN,
    input  wire [C_S_AXI_ADDR_WIDTH-1:0]     S_AXI_AWADDR,
    input  wire [2:0]                        S_AXI_AWPROT,
    input  wire                              S_AXI_AWVALID,
    output wire                              S_AXI_AWREADY,
    input  wire [C_S_AXI_DATA_WIDTH-1:0]     S_AXI_WDATA,
    input  wire [(C_S_AXI_DATA_WIDTH/8)-1:0] S_AXI_WSTRB,
    input  wire                              S_AXI_WVALID,
    output wire                              S_AXI_WREADY,
    output wire [1:0]                        S_AXI_BRESP,
    output wire                              S_AXI_BVALID,
    input  wire                              S_AXI_BREADY,
    input  wire [C_S_AXI_ADDR_WIDTH-1:0]     S_AXI_ARADDR,
    input  wire [2:0]                        S_AXI_ARPROT,
    input  wire                              S_AXI_ARVALID,
    output wire                              S_AXI_ARREADY,
    output wire [C_S_AXI_DATA_WIDTH-1:0]     S_AXI_RDATA,
    output wire [1:0]                        S_AXI_RRESP,
    output wire                              S_AXI_RVALID,
    input  wire                              S_AXI_RREADY
);
    // ---------------- Write Channel (支援 AW/W 分離抵達) ----------------
    reg [C_S_AXI_ADDR_WIDTH-1:0]     axi_awaddr;
    reg [C_S_AXI_DATA_WIDTH-1:0]     axi_wdata;
    reg [(C_S_AXI_DATA_WIDTH/8)-1:0] axi_wstrb;
    reg                              aw_pending, w_pending;
    reg [1:0]                        axi_bresp;
    reg                              axi_bvalid;

    assign S_AXI_AWREADY = !aw_pending && !axi_bvalid;
    assign S_AXI_WREADY  = !w_pending  && !axi_bvalid;
    assign S_AXI_BRESP   = axi_bresp;
    assign S_AXI_BVALID  = axi_bvalid;

    wire aw_hs      = S_AXI_AWVALID && S_AXI_AWREADY;
    wire w_hs       = S_AXI_WVALID  && S_AXI_WREADY;
    wire write_fire = !axi_bvalid && (aw_pending || aw_hs) && (w_pending || w_hs);

    wire [C_S_AXI_ADDR_WIDTH-1:0]     wr_addr = aw_pending ? axi_awaddr : S_AXI_AWADDR;
    wire [C_S_AXI_DATA_WIDTH-1:0]     wr_data = w_pending  ? axi_wdata  : S_AXI_WDATA;
    wire [(C_S_AXI_DATA_WIDTH/8)-1:0] wr_strb = w_pending  ? axi_wstrb  : S_AXI_WSTRB;

    always @(posedge S_AXI_ACLK) begin
        if (!S_AXI_ARESETN) begin
            axi_awaddr <= 0; aw_pending <= 1'b0;
            axi_wdata  <= 0; axi_wstrb  <= 0; w_pending <= 1'b0;
            axi_bvalid <= 1'b0; axi_bresp <= 2'b00;
        end else begin
            if (write_fire) begin
                aw_pending <= 1'b0;
                w_pending  <= 1'b0;
                axi_bvalid <= 1'b1;
                axi_bresp  <= 2'b00; // OKAY
            end else begin
                if (aw_hs) begin axi_awaddr <= S_AXI_AWADDR; aw_pending <= 1'b1; end
                if (w_hs)  begin axi_wdata  <= S_AXI_WDATA;  axi_wstrb  <= S_AXI_WSTRB; w_pending <= 1'b1; end
                if (axi_bvalid && S_AXI_BREADY) axi_bvalid <= 1'b0;
            end
        end
    end

    // ---------------- Register Write Decode ----------------
    integer i;
    always @(posedge S_AXI_ACLK) begin
        if (!S_AXI_ARESETN) begin
            start_accel_pulse <= 1'b0;
            irq_clr_pulse     <= 1'b0;
            err_clr_pulse     <= 1'b0;
            gate_open_cmd     <= 1'b0;
            img_base_addr     <= 32'h1000_0000;
            img_meta          <= {16'd480, 16'd640};          // 640x480
            thresh_cfg        <= {8'd0, 16'd25, 8'd80};       // EDGE_TH=80, ROW_TH=25
        end else begin
            start_accel_pulse <= 1'b0;
            irq_clr_pulse     <= 1'b0;
            err_clr_pulse     <= 1'b0;

            if (write_fire) begin
                case (wr_addr[5:2])
                    4'h0: if (wr_strb[0]) begin // 0x00 REG_CTRL
                        start_accel_pulse <= wr_data[0];
                        gate_open_cmd     <= wr_data[1];
                    end
                    4'h2: if (wr_strb[0]) begin // 0x08 REG_IRQ_CLR
                        irq_clr_pulse <= wr_data[0];
                        err_clr_pulse <= wr_data[1];
                    end
                    4'h6: begin                 // 0x18 REG_IMG_BASE
                        for (i = 0; i < 4; i = i + 1)
                            if (wr_strb[i]) img_base_addr[i*8 +: 8] <= wr_data[i*8 +: 8];
                    end
                    4'h7: begin                 // 0x1C REG_IMG_META
                        for (i = 0; i < 4; i = i + 1)
                            if (wr_strb[i]) img_meta[i*8 +: 8] <= wr_data[i*8 +: 8];
                    end
                    4'hA: begin                 // 0x28 REG_THRESH
                        for (i = 0; i < 4; i = i + 1)
                            if (wr_strb[i]) thresh_cfg[i*8 +: 8] <= wr_data[i*8 +: 8];
                    end
                    default: ;
                endcase
            end
        end
    end

    // ---------------- Read Channel ----------------
    reg [C_S_AXI_DATA_WIDTH-1:0] axi_rdata;
    reg [1:0]                    axi_rresp;
    reg                          axi_rvalid;

    assign S_AXI_ARREADY = !axi_rvalid;
    assign S_AXI_RDATA   = axi_rdata;
    assign S_AXI_RRESP   = axi_rresp;
    assign S_AXI_RVALID  = axi_rvalid;

    reg [31:0] rd_mux;
    always @(*) begin
        case (S_AXI_ARADDR[5:2])
            4'h0: rd_mux = {30'd0, gate_open_cmd, 1'b0};
            4'h1: rd_mux = {24'd0, sw_sync};
            4'h2: rd_mux = 32'd0;
            4'h3: rd_mux = {27'd0, axi_err_latch, gate_actual_open, accel_busy, irq_cause[1], irq_cause[0]};
            4'h4: rd_mux = {roi_xmax, roi_xmin};
            4'h5: rd_mux = {roi_ymax, roi_ymin};
            4'h6: rd_mux = img_base_addr;
            4'h7: rd_mux = img_meta;
            4'h8: rd_mux = mem_rd_cnt;
            4'h9: rd_mux = mem_wr_cnt;
            4'hA: rd_mux = thresh_cfg;
            default: rd_mux = 32'd0;
        endcase
    end

    always @(posedge S_AXI_ACLK) begin
        if (!S_AXI_ARESETN) begin
            axi_rdata  <= 32'd0;
            axi_rresp  <= 2'b00;
            axi_rvalid <= 1'b0;
        end else begin
            if (S_AXI_ARVALID && S_AXI_ARREADY) begin
                axi_rdata  <= rd_mux;
                axi_rresp  <= 2'b00;
                axi_rvalid <= 1'b1;
            end else if (axi_rvalid && S_AXI_RREADY) begin
                axi_rvalid <= 1'b0;
            end
        end
    end
endmodule
