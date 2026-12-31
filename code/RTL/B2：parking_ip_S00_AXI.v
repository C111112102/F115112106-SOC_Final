`timescale 1 ns / 1 ps

module parking_ip_S00_AXI #(
    parameter integer C_S_AXI_DATA_WIDTH = 32,
    parameter integer C_S_AXI_ADDR_WIDTH = 6    // 定址 0x00 ~ 0x3F (16 個 32-bit 暫存器)
)(
    // 內部控制輸出 -> B1 / B3 / B4
    output reg         start_accel_pulse,
    output reg         gate_open_cmd,
    output reg         irq_clr_pulse,
    output reg         err_clr_pulse,
    output reg  [31:0] img_base_addr,
    output reg  [31:0] img_meta,          // [15:0]=width, [31:16]=height
    output reg  [31:0] thresh_cfg,        // [7:0]=edge_th, [23:8]=row_th

    // 內部狀態輸入 <- B1 / B3 / B4
    input  wire [7:0]  sw_sync,
    input  wire [1:0]  irq_cause,
    input  wire        accel_busy,
    input  wire        gate_actual_open,
    input  wire        axi_err_latch,
    input  wire [15:0] roi_xmin,
    input  wire [15:0] roi_xmax,
    input  wire [15:0] roi_ymin,
    input  wire [15:0] roi_ymax,
    input  wire [31:0] mem_rd_cnt,
    input  wire [31:0] mem_wr_cnt,

    // AXI4-Lite Slave 標準介面
    input  wire                                  S_AXI_ACLK,
    input  wire                                  S_AXI_ARESETN,
    input  wire [C_S_AXI_ADDR_WIDTH-1:0]         S_AXI_AWADDR,
    input  wire [2:0]                            S_AXI_AWPROT,
    input  wire                                  S_AXI_AWVALID,
    output wire                                  S_AXI_AWREADY,
    input  wire [C_S_AXI_DATA_WIDTH-1:0]         S_AXI_WDATA,
    input  wire [(C_S_AXI_DATA_WIDTH/8)-1:0]     S_AXI_WSTRB,
    input  wire                                  S_AXI_WVALID,
    output wire                                  S_AXI_WREADY,
    output wire [1:0]                            S_AXI_BRESP,
    output wire                                  S_AXI_BVALID,
    input  wire                                  S_AXI_BREADY,
    input  wire [C_S_AXI_ADDR_WIDTH-1:0]         S_AXI_ARADDR,
    input  wire [2:0]                            S_AXI_ARPROT,
    input  wire                                  S_AXI_ARVALID,
    output wire                                  S_AXI_ARREADY,
    output wire [C_S_AXI_DATA_WIDTH-1:0]         S_AXI_RDATA,
    output wire [1:0]                            S_AXI_RRESP,
    output wire                                  S_AXI_RVALID,
    input  wire                                  S_AXI_RREADY
);
    reg [C_S_AXI_ADDR_WIDTH-1:0] axi_awaddr;
    reg                          axi_awready;
    reg                          axi_wready;
    reg [1:0]                    axi_bresp;
    reg                          axi_bvalid;
    reg [C_S_AXI_ADDR_WIDTH-1:0] axi_araddr;
    reg                          axi_arready;
    reg [C_S_AXI_DATA_WIDTH-1:0] axi_rdata;
    reg [1:0]                    axi_rresp;
    reg                          axi_rvalid;
    reg                          aw_en;

    localparam integer ADDR_LSB          = (C_S_AXI_DATA_WIDTH / 32) + 1; // 2
    localparam integer OPT_MEM_ADDR_BITS = 3; // [5:2] 共 4-bit

    wire slv_reg_wren = axi_wready && S_AXI_WVALID && axi_awready && S_AXI_AWVALID;
    wire slv_reg_rden = axi_arready && S_AXI_ARVALID && ~axi_rvalid;
    wire [3:0] wr_idx = axi_awaddr[ADDR_LSB+OPT_MEM_ADDR_BITS:ADDR_LSB];
    wire [3:0] rd_idx = axi_araddr[ADDR_LSB+OPT_MEM_ADDR_BITS:ADDR_LSB];

    reg [C_S_AXI_DATA_WIDTH-1:0] reg_data_out;
    integer byte_index;

    assign S_AXI_AWREADY = axi_awready;
    assign S_AXI_WREADY  = axi_wready;
    assign S_AXI_BRESP   = axi_bresp;
    assign S_AXI_BVALID  = axi_bvalid;
    assign S_AXI_ARREADY = axi_arready;
    assign S_AXI_RDATA   = axi_rdata;
    assign S_AXI_RRESP   = axi_rresp;
    assign S_AXI_RVALID  = axi_rvalid;

    // AW Ready 與 aw_en 交握
    always @(posedge S_AXI_ACLK) begin
        if (!S_AXI_ARESETN) begin
            axi_awready <= 1'b0;
            aw_en       <= 1'b1;
        end else begin
            if (~axi_awready && S_AXI_AWVALID && S_AXI_WVALID && aw_en) begin
                axi_awready <= 1'b1;
                aw_en       <= 1'b0;
            end else if (S_AXI_BREADY && axi_bvalid) begin
                aw_en       <= 1'b1;
                axi_awready <= 1'b0;
            end else begin
                axi_awready <= 1'b0;
            end
        end
    end

    // 鎖存 AWADDR
    always @(posedge S_AXI_ACLK) begin
        if (!S_AXI_ARESETN)
            axi_awaddr <= {C_S_AXI_ADDR_WIDTH{1'b0}};
        else if (~axi_awready && S_AXI_AWVALID && S_AXI_WVALID && aw_en)
            axi_awaddr <= S_AXI_AWADDR;
    end

    // W Ready 交握
    always @(posedge S_AXI_ACLK) begin
        if (!S_AXI_ARESETN)
            axi_wready <= 1'b0;
        else if (~axi_wready && S_AXI_WVALID && S_AXI_AWVALID && aw_en)
            axi_wready <= 1'b1;
        else
            axi_wready <= 1'b0;
    end

    // 寫入暫存器解碼（0x00 / 0x08 單拍脈衝 + Byte Strobe 寫入保護）
    always @(posedge S_AXI_ACLK) begin
        if (!S_AXI_ARESETN) begin
            start_accel_pulse <= 1'b0;
            gate_open_cmd     <= 1'b0;
            irq_clr_pulse     <= 1'b0;
            err_clr_pulse     <= 1'b0;
            img_base_addr     <= 32'h1000_0000;
            img_meta          <= {16'd480, 16'd640};
            thresh_cfg        <= {8'd0, 16'd25, 8'd80};
        end else begin
            start_accel_pulse <= 1'b0;
            irq_clr_pulse     <= 1'b0;
            err_clr_pulse     <= 1'b0;

            if (slv_reg_wren) begin
                case (wr_idx)
                    4'h0: begin // 0x00 REG_CTRL
                        if (S_AXI_WSTRB[0]) begin
                            start_accel_pulse <= S_AXI_WDATA[0];
                            gate_open_cmd     <= S_AXI_WDATA[1];
                        end
                    end
                    4'h2: begin // 0x08 REG_IRQ_CLR
                        if (S_AXI_WSTRB[0]) begin
                            irq_clr_pulse <= S_AXI_WDATA[0];
                            err_clr_pulse <= S_AXI_WDATA[1];
                        end
                    end
                    4'h6: begin // 0x18 REG_IMG_BASE
                        for (byte_index = 0; byte_index < 4; byte_index = byte_index + 1)
                            if (S_AXI_WSTRB[byte_index])
                                img_base_addr[(byte_index*8) +: 8] <= S_AXI_WDATA[(byte_index*8) +: 8];
                    end
                    4'h7: begin // 0x1C REG_IMG_META
                        for (byte_index = 0; byte_index < 4; byte_index = byte_index + 1)
                            if (S_AXI_WSTRB[byte_index])
                                img_meta[(byte_index*8) +: 8] <= S_AXI_WDATA[(byte_index*8) +: 8];
                    end
                    4'hA: begin // 0x28 REG_THRESH
                        for (byte_index = 0; byte_index < 4; byte_index = byte_index + 1)
                            if (S_AXI_WSTRB[byte_index])
                                thresh_cfg[(byte_index*8) +: 8] <= S_AXI_WDATA[(byte_index*8) +: 8];
                    end
                    default: ;
                endcase
            end
        end
    end

    // Write Response (B 通道)
    always @(posedge S_AXI_ACLK) begin
        if (!S_AXI_ARESETN) begin
            axi_bvalid <= 1'b0;
            axi_bresp  <= 2'b00;
        end else begin
            if (axi_awready && S_AXI_AWVALID && ~axi_bvalid && axi_wready && S_AXI_WVALID) begin
                axi_bvalid <= 1'b1;
                axi_bresp  <= 2'b00; // OKAY
            end else if (S_AXI_BREADY && axi_bvalid) begin
                axi_bvalid <= 1'b0;
            end
        end
    end

    // AR Ready 與 ARADDR 鎖存
    always @(posedge S_AXI_ACLK) begin
        if (!S_AXI_ARESETN) begin
            axi_arready <= 1'b0;
            axi_araddr  <= {C_S_AXI_ADDR_WIDTH{1'b0}};
        end else begin
            if (~axi_arready && S_AXI_ARVALID) begin
                axi_arready <= 1'b1;
                axi_araddr  <= S_AXI_ARADDR;
            end else begin
                axi_arready <= 1'b0;
            end
        end
    end

    // Read Valid (R 通道)
    always @(posedge S_AXI_ACLK) begin
        if (!S_AXI_ARESETN) begin
            axi_rvalid <= 1'b0;
            axi_rresp  <= 2'b00;
        end else begin
            if (axi_arready && S_AXI_ARVALID && ~axi_rvalid) begin
                axi_rvalid <= 1'b1;
                axi_rresp  <= 2'b00; // OKAY
            end else if (axi_rvalid && S_AXI_RREADY) begin
                axi_rvalid <= 1'b0;
            end
        end
    end

    // 讀取多工（0x00 ~ 0x28）
    always @(*) begin
        case (rd_idx)
            4'h0: reg_data_out = {30'd0, gate_open_cmd, 1'b0};
            4'h1: reg_data_out = {24'd0, sw_sync};                                         // 0x04
            4'h2: reg_data_out = 32'd0;                                                    // 0x08 (WO)
            4'h3: reg_data_out = {27'd0, axi_err_latch, gate_actual_open, accel_busy, irq_cause}; // 0x0C
            4'h4: reg_data_out = {roi_xmax, roi_xmin};                                     // 0x10
            4'h5: reg_data_out = {roi_ymax, roi_ymin};                                     // 0x14
            4'h6: reg_data_out = img_base_addr;                                            // 0x18
            4'h7: reg_data_out = img_meta;                                                 // 0x1C
            4'h8: reg_data_out = mem_rd_cnt;                                               // 0x20
            4'h9: reg_data_out = mem_wr_cnt;                                               // 0x24
            4'hA: reg_data_out = thresh_cfg;                                               // 0x28
            default: reg_data_out = 32'd0;
        endcase
    end

    always @(posedge S_AXI_ACLK) begin
        if (!S_AXI_ARESETN)
            axi_rdata <= 32'd0;
        else if (slv_reg_rden)
            axi_rdata <= reg_data_out;
    end
endmodule
