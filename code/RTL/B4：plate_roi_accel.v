`timescale 1 ns / 1 ps

module plate_roi_accel #(
    parameter integer MAX_IMG_WIDTH = 1280  // 支援 320x240 / 640x480 / 1280x720
)(
    input  wire        clk,
    input  wire        rst_n,
    input  wire        start,
    input  wire        abort,             // 來自 B3 axi_err_pulse，防止卡死在 busy
    input  wire [15:0] img_w,
    input  wire [15:0] img_h,
    input  wire [7:0]  edge_th,
    input  wire [15:0] row_th,

    // 串流介面 <- B3
    input  wire        pix_valid,
    input  wire [23:0] rgb_in,            // {R, G, B}
    output wire        pix_ready,

    // 結果輸出 -> B1 / B2
    output reg         accel_busy,
    output reg         accel_done_pulse,
    output reg  [15:0] roi_xmin,
    output reg  [15:0] roi_xmax,
    output reg  [15:0] roi_ymin,
    output reg  [15:0] roi_ymax
);
    assign pix_ready = accel_busy;

    // Simple Dual-Port BRAM 行緩衝（Stage 0 讀 in_x，Stage 1 寫 s1_x，無同址碰撞）
    (* ram_style = "block" *) reg [7:0] line_buf0 [0:MAX_IMG_WIDTH-1]; // 保存 row - 1
    (* ram_style = "block" *) reg [7:0] line_buf1 [0:MAX_IMG_WIDTH-1]; // 保存 row - 2

    reg [15:0] img_w_reg, img_h_reg, row_th_reg;
    reg [7:0]  edge_th_reg;

    // Stage 0 -> Stage 1: 輸入座標追蹤 + 定點 RGB2Gray + BRAM 預讀
    reg [15:0] in_x, in_y;
    reg        s1_valid;
    reg [15:0] s1_x, s1_y;
    reg [7:0]  s1_gray;
    reg [7:0]  lb0_rd, lb1_rd;

    wire [7:0]  r_in = rgb_in[23:16];
    wire [7:0]  g_in = rgb_in[15:8];
    wire [7:0]  b_in = rgb_in[7:0];
    wire [15:0] gray_sum = r_in * 16'd77 + g_in * 16'd150 + b_in * 16'd29;

    // Stage 1 -> Stage 2: 寫回 Line Buffer + 3x3 滑動視窗
    reg       s2_valid;
    reg [15:0] s2_x, s2_y;
    reg [7:0] p00, p01, p02;
    reg [7:0] p10, p11, p12;
    reg [7:0] p20, p21, p22;

    // Stage 2 組合邏輯：Sobel 垂直邊緣 |Gx|
    wire [9:0] sum_pos = {2'b00, p02} + {1'b0, p12, 1'b0} + {2'b00, p22};
    wire [9:0] sum_neg = {2'b00, p00} + {1'b0, p10, 1'b0} + {2'b00, p20};
    wire signed [11:0] gx     = $signed({2'b00, sum_pos}) - $signed({2'b00, sum_neg});
    wire [11:0]        abs_gx = gx[11] ? (-gx) : gx;

    wire        window_valid = (s2_x >= 16'd2) && (s2_y >= 16'd2);
    wire        is_edge      = window_valid && (abs_gx > {4'd0, edge_th_reg});
    wire [15:0] cx           = s2_x - 16'd1;
    wire [15:0] cy           = s2_y - 16'd1;

    // Stage 3: 列投影追蹤（使用組合 next_* 修正列尾最後像素漏計）
    reg [15:0] row_edge_sum, row_xmin, row_xmax;
    reg [15:0] roi_xmin_w, roi_xmax_w, roi_ymin_w, roi_ymax_w;
    reg        found_roi;
    reg        finish_pending;

    wire [15:0] next_row_sum  = row_edge_sum + (is_edge ? 16'd1 : 16'd0);
    wire [15:0] next_row_xmin = (is_edge && (cx < row_xmin)) ? cx : row_xmin;
    wire [15:0] next_row_xmax = (is_edge && (cx > row_xmax)) ? cx : row_xmax;

    // BRAM 寫入埠（獨立 always 塊確保 Vivado 推論 Block RAM）
    always @(posedge clk) begin
        if (s1_valid && accel_busy && (s1_x < MAX_IMG_WIDTH)) begin
            line_buf1[s1_x] <= lb0_rd;
            line_buf0[s1_x] <= s1_gray;
        end
    end

    // BRAM 讀取埠
    always @(posedge clk) begin
        if (pix_valid && accel_busy && (in_x < MAX_IMG_WIDTH)) begin
            lb0_rd <= line_buf0[in_x];
            lb1_rd <= line_buf1[in_x];
        end
    end

    // 主管線與投影控制
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            accel_busy       <= 1'b0;
            accel_done_pulse <= 1'b0;
            finish_pending   <= 1'b0;
            img_w_reg        <= 16'd640;
            img_h_reg        <= 16'd480;
            edge_th_reg      <= 8'd80;
            row_th_reg       <= 16'd25;
            in_x             <= 16'd0;
            in_y             <= 16'd0;
            s1_valid         <= 1'b0;
            s1_x             <= 16'd0;
            s1_y             <= 16'd0;
            s1_gray          <= 8'd0;
            s2_valid         <= 1'b0;
            s2_x             <= 16'd0;
            s2_y             <= 16'd0;
            p00 <= 8'd0; p01 <= 8'd0; p02 <= 8'd0;
            p10 <= 8'd0; p11 <= 8'd0; p12 <= 8'd0;
            p20 <= 8'd0; p21 <= 8'd0; p22 <= 8'd0;
            row_edge_sum     <= 16'd0;
            row_xmin         <= 16'hFFFF;
            row_xmax         <= 16'd0;
            roi_xmin_w       <= 16'hFFFF;
            roi_xmax_w       <= 16'd0;
            roi_ymin_w       <= 16'hFFFF;
            roi_ymax_w       <= 16'd0;
            found_roi        <= 1'b0;
            roi_xmin         <= 16'd0;
            roi_xmax         <= 16'd0;
            roi_ymin         <= 16'd0;
            roi_ymax         <= 16'd0;
        end else begin
            accel_done_pulse <= 1'b0;

            if (abort) begin
                accel_busy     <= 1'b0;
                finish_pending <= 1'b0;
                s1_valid       <= 1'b0;
                s2_valid       <= 1'b0;
            end else if (start) begin
                img_w_reg      <= img_w;
                img_h_reg      <= img_h;
                edge_th_reg    <= edge_th;
                row_th_reg     <= row_th;
                in_x           <= 16'd0;
                in_y           <= 16'd0;
                s1_valid       <= 1'b0;
                s2_valid       <= 1'b0;
                p00 <= 8'd0; p01 <= 8'd0; p02 <= 8'd0;
                p10 <= 8'd0; p11 <= 8'd0; p12 <= 8'd0;
                p20 <= 8'd0; p21 <= 8'd0; p22 <= 8'd0;
                row_edge_sum   <= 16'd0;
                row_xmin       <= 16'hFFFF;
                row_xmax       <= 16'd0;
                roi_xmin_w     <= 16'hFFFF;
                roi_xmax_w     <= 16'd0;
                roi_ymin_w     <= 16'hFFFF;
                roi_ymax_w     <= 16'd0;
                found_roi      <= 1'b0;
                finish_pending <= 1'b0;
                accel_busy     <= (img_w >= 16'd4) && (img_h >= 16'd4) && (img_w <= MAX_IMG_WIDTH);
            end else if (accel_busy) begin
                // Stage 1: 鎖存灰階與座標
                if (pix_valid) begin
                    s1_valid <= 1'b1;
                    s1_x     <= in_x;
                    s1_y     <= in_y;
                    s1_gray  <= gray_sum[15:8];
                    if (in_x == img_w_reg - 16'd1) begin
                        in_x <= 16'd0;
                        in_y <= in_y + 16'd1;
                    end else begin
                        in_x <= in_x + 16'd1;
                    end
                end else begin
                    s1_valid <= 1'b0;
                end

                // Stage 2: 移位 3x3 視窗
                if (s1_valid) begin
                    s2_valid <= 1'b1;
                    s2_x     <= s1_x;
                    s2_y     <= s1_y;

                    p00 <= p01; p01 <= p02; p02 <= lb1_rd;
                    p10 <= p11; p11 <= p12; p12 <= lb0_rd;
                    p20 <= p21; p21 <= p22; p22 <= s1_gray;
                end else begin
                    s2_valid <= 1'b0;
                end

                // Stage 3: 投影統計與邊界更新
                if (s2_valid) begin
                    if (s2_x == img_w_reg - 16'd1) begin
                        if ((s2_y >= 16'd2) && (next_row_sum >= row_th_reg)) begin
                            found_roi <= 1'b1;
                            if (cy < roi_ymin_w)            roi_ymin_w <= cy;
                            if (cy > roi_ymax_w)            roi_ymax_w <= cy;
                            if (next_row_xmin < roi_xmin_w) roi_xmin_w <= next_row_xmin;
                            if (next_row_xmax > roi_xmax_w) roi_xmax_w <= next_row_xmax;
                        end

                        row_edge_sum <= 16'd0;
                        row_xmin     <= 16'hFFFF;
                        row_xmax     <= 16'd0;

                        if (s2_y == img_h_reg - 16'd1)
                            finish_pending <= 1'b1;
                    end else begin
                        row_edge_sum <= next_row_sum;
                        row_xmin     <= next_row_xmin;
                        row_xmax     <= next_row_xmax;
                    end
                end

                // 等待最後一列邊界暫存器寫定後，再輸出結果與單拍中斷脈衝
                if (finish_pending) begin
                    if (found_roi) begin
                        roi_xmin <= roi_xmin_w;
                        roi_xmax <= roi_xmax_w;
                        roi_ymin <= roi_ymin_w;
                        roi_ymax <= roi_ymax_w;
                    end else begin
                        roi_xmin <= 16'd0;
                        roi_xmax <= 16'd0;
                        roi_ymin <= 16'd0;
                        roi_ymax <= 16'd0;
                    end
                    accel_busy       <= 1'b0;
                    finish_pending   <= 1'b0;
                    accel_done_pulse <= 1'b1;
                end
            end
        end
    end
endmodule
