`timescale 1 ns / 1 ps

module axi_master_reader #(
    parameter integer BURST_LEN = 16    // 每次最多 16 Beats (64B)
)(
    input  wire        clk,
    input  wire        rst_n,
    input  wire        start,           // 單拍啟動 (與 B4 同步)
    input  wire [31:0] base_addr,       // 需 4-Byte 對齊
    input  wire [31:0] total_beats,     // img_w * img_h

    // 串流介面 -> B4
    output wire        pix_valid,
    output wire [31:0] pix_data,
    input  wire        pix_ready,
    output wire        busy,
    output reg         frame_done,      // 單拍正常完成脈衝
    output reg         axi_err_pulse,   // 單拍 AXI 異常脈衝
    output reg  [31:0] mem_rd_cnt,      // -> B2 0x20
    output wire [31:0] mem_wr_cnt,      // -> B2 0x24 (純讀固定 0)

    // AXI4-Full Master Read 通道 -> S_AXI_HP0
    output wire [0:0]  M_AXI_ARID,
    output reg  [31:0] M_AXI_ARADDR,
    output reg  [7:0]  M_AXI_ARLEN,
    output wire [2:0]  M_AXI_ARSIZE,
    output wire [1:0]  M_AXI_ARBURST,
    output wire        M_AXI_ARLOCK,
    output wire [3:0]  M_AXI_ARCACHE,
    output wire [2:0]  M_AXI_ARPROT,
    output wire [3:0]  M_AXI_ARQOS,
    output reg         M_AXI_ARVALID,
    input  wire        M_AXI_ARREADY,

    input  wire [0:0]  M_AXI_RID,
    input  wire [31:0] M_AXI_RDATA,
    input  wire [1:0]  M_AXI_RRESP,
    input  wire        M_AXI_RLAST,
    input  wire        M_AXI_RVALID,
    output wire        M_AXI_RREADY,

    // 未使用 Write 通道 Tie-off
    output wire [0:0]  M_AXI_AWID,
    output wire [31:0] M_AXI_AWADDR,
    output wire [7:0]  M_AXI_AWLEN,
    output wire [2:0]  M_AXI_AWSIZE,
    output wire [1:0]  M_AXI_AWBURST,
    output wire        M_AXI_AWLOCK,
    output wire [3:0]  M_AXI_AWCACHE,
    output wire [2:0]  M_AXI_AWPROT,
    output wire [3:0]  M_AXI_AWQOS,
    output wire        M_AXI_AWVALID,
    input  wire        M_AXI_AWREADY,
    output wire [31:0] M_AXI_WDATA,
    output wire [3:0]  M_AXI_WSTRB,
    output wire        M_AXI_WLAST,
    output wire        M_AXI_WVALID,
    input  wire        M_AXI_WREADY,
    input  wire [0:0]  M_AXI_BID,
    input  wire [1:0]  M_AXI_BRESP,
    input  wire        M_AXI_BVALID,
    output wire        M_AXI_BREADY
);
    assign mem_wr_cnt    = 32'd0;
    assign M_AXI_ARID    = 1'b0;
    assign M_AXI_ARSIZE  = 3'b010;  // 4 Bytes / beat
    assign M_AXI_ARBURST = 2'b01;   // INCR
    assign M_AXI_ARLOCK  = 1'b0;
    assign M_AXI_ARCACHE = 4'b0011; // Non-cacheable bufferable (HP0 DDR3)
    assign M_AXI_ARPROT  = 3'b000;
    assign M_AXI_ARQOS   = 4'b0000;

    assign M_AXI_AWID    = 1'b0;
    assign M_AXI_AWADDR  = 32'd0;
    assign M_AXI_AWLEN   = 8'd0;
    assign M_AXI_AWSIZE  = 3'b010;
    assign M_AXI_AWBURST = 2'b01;
    assign M_AXI_AWLOCK  = 1'b0;
    assign M_AXI_AWCACHE = 4'b0011;
    assign M_AXI_AWPROT  = 3'b000;
    assign M_AXI_AWQOS   = 4'b0000;
    assign M_AXI_AWVALID = 1'b0;
    assign M_AXI_WDATA   = 32'd0;
    assign M_AXI_WSTRB   = 4'b0000;
    assign M_AXI_WLAST   = 1'b0;
    assign M_AXI_WVALID  = 1'b0;
    assign M_AXI_BREADY  = 1'b0;

    localparam [2:0]
        S_IDLE       = 3'd0,
        S_CFG_LATCH  = 3'd1,
        S_AR_REQ     = 3'd2,
        S_R_BURST    = 3'd3,
        S_CHECK_DONE = 3'd4,
        S_DONE_IRQ   = 3'd5,
        S_ERROR      = 3'd6;

    reg [2:0]  state;
    reg [31:0] cur_addr;
    reg [31:0] beats_left;
    reg [7:0]  cur_beats_reg;
    reg        err_flag;

    // 動態計算 Burst 長度：同時防止超過尾段與跨 4KB 邊界
    wire [12:0] bytes_to_4k = 13'd4096 - {1'b0, cur_addr[11:0]};
    wire [10:0] beats_to_4k = bytes_to_4k[12:2];
    wire [31:0] max_burst   = (beats_left < BURST_LEN) ? beats_left : BURST_LEN;
    wire [31:0] calc_beats  = ({21'd0, beats_to_4k} < max_burst) ? {21'd0, beats_to_4k} : max_burst;
    wire [7:0]  next_beats  = (calc_beats == 32'd0) ? 8'd1 : calc_beats[7:0];

    assign busy         = (state != S_IDLE);
    assign M_AXI_RREADY = (state == S_R_BURST) && pix_ready;
    assign pix_valid    = (state == S_R_BURST) && M_AXI_RVALID;
    assign pix_data     = M_AXI_RDATA;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state         <= S_IDLE;
            cur_addr      <= 32'd0;
            beats_left    <= 32'd0;
            cur_beats_reg <= 8'd0;
            err_flag      <= 1'b0;
            M_AXI_ARADDR  <= 32'd0;
            M_AXI_ARLEN   <= 8'd0;
            M_AXI_ARVALID <= 1'b0;
            mem_rd_cnt    <= 32'd0;
            frame_done    <= 1'b0;
            axi_err_pulse <= 1'b0;
        end else begin
            frame_done    <= 1'b0;
            axi_err_pulse <= 1'b0;

            case (state)
                S_IDLE: begin
                    M_AXI_ARVALID <= 1'b0;
                    if (start) begin
                        cur_addr   <= {base_addr[31:2], 2'b00};
                        beats_left <= total_beats;
                        mem_rd_cnt <= 32'd0;
                        err_flag   <= 1'b0;
                        state      <= (total_beats == 32'd0) ? S_ERROR : S_CFG_LATCH;
                    end
                end

                S_CFG_LATCH: begin
                    cur_beats_reg <= next_beats;
                    M_AXI_ARADDR  <= cur_addr;
                    M_AXI_ARLEN   <= next_beats - 8'd1;
                    M_AXI_ARVALID <= 1'b1;
                    state         <= S_AR_REQ;
                end

                S_AR_REQ: begin
                    if (M_AXI_ARVALID && M_AXI_ARREADY) begin
                        M_AXI_ARVALID <= 1'b0;
                        state         <= S_R_BURST;
                    end
                end

                S_R_BURST: begin
                    if (M_AXI_RVALID && M_AXI_RREADY) begin
                        mem_rd_cnt <= mem_rd_cnt + 32'd1;
                        if (M_AXI_RRESP != 2'b00)
                            err_flag <= 1'b1;
                        if (M_AXI_RLAST) begin
                            cur_addr   <= cur_addr + {22'd0, cur_beats_reg, 2'b00};
                            beats_left <= (beats_left >= {24'd0, cur_beats_reg})
                                          ? (beats_left - {24'd0, cur_beats_reg}) : 32'd0;
                            state      <= S_CHECK_DONE;
                        end
                    end
                end

                S_CHECK_DONE: begin
                    if (err_flag)
                        state <= S_ERROR;
                    else if (beats_left > 32'd0)
                        state <= S_CFG_LATCH;
                    else
                        state <= S_DONE_IRQ;
                end

                S_DONE_IRQ: begin
                    frame_done <= 1'b1;
                    state      <= S_IDLE;
                end

                S_ERROR: begin
                    axi_err_pulse <= 1'b1;
                    state         <= S_IDLE;
                end

                default: state <= S_IDLE;
            endcase
        end
    end
endmodule
