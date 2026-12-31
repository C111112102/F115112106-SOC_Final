`timescale 1 ns / 1 ps

module plate_roi_accel #(
    parameter integer MAX_WIDTH = 1280  // 支援 320x240 / 640x480 / 1280x720
)(
    input  wire        clk,
    input  wire        rst_n,
    input  wire        start,            // 單拍啟動
    input  wire        abort,            // 接自 B3 axi_err_pulse，異常時退出 busy
    input  wire [15:0] img_w,
    input  wire [15:0] img_h,
    input  wire [7:0]  edge_th,          // 來自 0x28[7:0] (預設 80)
    input  wire [15:0] row_th,           // 來自 0x28[23:8] (預設 25)

    // 串流介面 <- B3
    input  wire        pix_valid,
    input  wire [23:0] rgb_in,           // {R, G, B}
    output wire        pix_ready,
    input  wire        frame_done_in,

    output reg         accel_busy,
    output reg         accel_done_pulse,
    output reg  [15:0] roi_xmin, roi_xmax,
    output reg  [15:0] roi_ymin, roi_ymax
);
    assign pix_ready = 1'b1; // 單次管線全速收圖 (1 px/clk)

    // 參數鎖存 (防止運算中途被軟體覆寫)
    reg [15:0] w_reg, h_reg, row_th_reg;
    reg [7:0]  edge_th_reg;

    // 2 條 BRAM 行緩衝 (Simple Dual-Port)
    (* ram_style = "block" *) reg [7:0] line_buf0 [0:MAX_WIDTH-1]; // row y-1
    (* ram_style = "block" *) reg [7:0] line_buf1 [0:MAX_WIDTH-1]; // row y-2

    // Stage 0: RGB2Gray 定點數近似 (R*77 + G*150 + B*29) >> 8
    wire [7:0] r = rgb_in[23:16];
    wire [7:0] g = rgb_in[15:8];
    wire [7:0] b = rgb_in[7:0];
    wire [15:0] gray_acc = (r * 16'd77) + (g * 16'd150) + (b * 16'd29);
    wire [7:0]  gray_s0  = gray_acc[15:8];

    // Stage 1: BRAM 讀寫與座標對齊
    reg [15:0] x_cnt, y_cnt;
    reg [7:0]  lb0_d, lb1_d, gray_d;
    reg [15:0] x_d, y_d;
    reg        s1_valid;

    // Stage 2: 3x3 滑動視窗
    reg [7:0]  p00, p01, p02;
    reg [7:0]  p10, p11, p12;
    reg [7:0]  p20, p21, p22;
    reg [15:0] x_s2, y_s2;
    reg        s2_valid;

    // Sobel 垂直邊緣 |Gx| (飽和 8-bit)
    wire signed [11:0] gx_sum =
          $signed({4'd0, p02}) + $signed({3'd0, p12, 1'b0}) + $signed({4'd0, p22})
        - $signed({4'd0, p00}) - $signed({3'd0, p10, 1'b0}) - $signed({4'd0, p20});
    wire [11:0] abs_gx_raw = gx_sum[11] ? (~gx_sum + 12'd1) : gx_sum;
    wire [7:0]  abs_gx_sat = (abs_gx_raw > 12'd255) ? 8'd255 : abs_gx_raw[7:0];
    wire        is_edge    = (abs_gx_sat > edge_th_reg);

    // 投影統計暫存器 (內部追蹤用，結束才一次鎖存到輸出)
    reg [15:0] row_edge_sum, row_xmin, row_xmax;
    reg [15:0] cur_xmin, cur_xmax, cur_ymin, cur_ymax;
    reg        roi_found;
    reg        flushing;
    reg [1:0]  flush_cnt;

    wire [15:0] next_row_sum  = row_edge_sum + (is_edge ? 16'd1 : 16'd0);
    wire [15:0] next_row_xmin = (is_edge && (x_s2 < row_xmin)) ? x_s2 : row_xmin;
    wire [15:0] next_row_xmax = (is_edge && (x_s2 > row_xmax)) ? x_s2 : row_xmax;

    always @(posedge clk) begin
        // BRAM 讀寫（獨立區塊確保 Vivado 正確推論 Block RAM）
        if (accel_busy && pix_valid && (x_cnt < MAX_WIDTH)) begin
            lb0_d            <= line_buf0[x_cnt];
            lb1_d            <= line_buf1[x_cnt];
            line_buf0[x_cnt] <= gray_s0;
        end
        if (s1_valid && (x_d < MAX_WIDTH)) begin
            line_buf1[x_d]   <= lb0_d;
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            accel_busy       <= 1'b0;
            accel_done_pulse <= 1'b0;
            w_reg <= 16'd0; h_reg <= 16'd0;
            edge_th_reg <= 8'd80; row_th_reg <= 16'd25;
            x_cnt <= 16'd0; y_cnt <= 16'd0;
            x_d <= 16'd0; y_d <= 16'd0; gray_d <= 8'd0; s1_valid <= 1'b0;
            x_s2 <= 16'd0; y_s2 <= 16'd0; s2_valid <= 1'b0;
            p00 <= 0; p01 <= 0; p02 <= 0;
            p10 <= 0; p11 <= 0; p12 <= 0;
            p20 <= 0; p21 <= 0; p22 <= 0;
            row_edge_sum <= 16'd0; row_xmin <= 16'hFFFF; row_xmax <= 16'd0;
            cur_xmin <= 16'hFFFF; cur_xmax <= 16'd0;
            cur_ymin <= 16'hFFFF; cur_ymax <= 16'd0;
            roi_found <= 1'b0;
            flushing  <= 1'b0; flush_cnt <= 2'd0;
            roi_xmin <= 16'd0; roi_xmax <= 16'd0;
            roi_ymin <= 16'd0; roi_ymax <= 16'd0;
        end else begin
            accel_done_pulse <= 1'b0;

            if (abort) begin
                accel_busy <= 1'b0;
                flushing   <= 1'b0;
                s1_valid   <= 1'b0;
                s2_valid   <= 1'b0;
            end else if (start) begin
                accel_busy   <= 1'b1;
                flushing     <= 1'b0;
                flush_cnt    <= 2'd0;
                w_reg        <= img_w;
                h_reg        <= img_h;
                edge_th_reg  <= edge_th;
                row_th_reg   <= row_th;
                x_cnt        <= 16'd0;
                y_cnt        <= 16'd0;
                s1_valid     <= 1'b0;
                s2_valid     <= 1'b0;
                row_edge_sum <= 16'd0;
                row_xmin     <= 16'hFFFF;
                row_xmax     <= 16'd0;
                cur_xmin     <= 16'hFFFF;
                cur_xmax     <= 16'd0;
                cur_ymin     <= 16'hFFFF;
                cur_ymax     <= 16'd0;
                roi_found    <= 1'b0;
            end else if (accel_busy) begin
                // -------- Stage 0 -> Stage 1 --------
                if (pix_valid) begin
                    gray_d   <= gray_s0;
                    x_d      <= x_cnt;
                    y_d      <= y_cnt;
                    s1_valid <= 1'b1;
                    if (x_cnt + 16'd1 >= w_reg) begin
                        x_cnt <= 16'd0;
                        y_cnt <= y_cnt + 16'd1;
                    end else begin
                        x_cnt <= x_cnt + 16'd1;
                    end
                end else begin
                    s1_valid <= 1'b0;
                end

                // -------- Stage 1 -> Stage 2 (3x3 Shift) --------
                if (s1_valid) begin
                    p00 <= p01; p01 <= p02; p02 <= lb1_d;
                    p10 <= p11; p11 <= p12; p12 <= lb0_d;
                    p20 <= p21; p21 <= p22; p22 <= gray_d;
                    x_s2     <= x_d - 16'd1;
                    y_s2     <= y_d - 16'd1;
                    s2_valid <= (x_d >= 16'd2) && (y_d >= 16'd2);
                end else begin
                    s2_valid <= 1'b0;
                end

                // -------- Stage 2 -> 逐列投影更新 Bounding Box --------
                if (s2_valid) begin
                    if (x_s2 + 16'd2 >= w_reg) begin
                        // 該列最後一個有效中心像素 (img_w - 2)
                        if (next_row_sum >= row_th_reg) begin
                            roi_found <= 1'b1;
                            if (y_s2 < cur_ymin)          cur_ymin <= y_s2;
                            if (y_s2 > cur_ymax)          cur_ymax <= y_s2;
                            if (next_row_xmin < cur_xmin) cur_xmin <= next_row_xmin;
                            if (next_row_xmax > cur_xmax) cur_xmax <= next_row_xmax;
                        end
                        row_edge_sum <= 16'd0;
                        row_xmin     <= 16'hFFFF;
                        row_xmax     <= 16'd0;
                    end else begin
                        row_edge_sum <= next_row_sum;
                        row_xmin     <= next_row_xmin;
                        row_xmax     <= next_row_xmax;
                    end
                end

                // -------- 收尾排空 3 拍再鎖存 ROI 並發 done 脈衝 --------
                if (frame_done_in) begin
                    flushing  <= 1'b1;
                    flush_cnt <= 2'd0;
                end else if (flushing) begin
                    if (flush_cnt == 2'd2) begin
                        flushing         <= 1'b0;
                        accel_busy       <= 1'b0;
                        accel_done_pulse <= 1'b1;
                        roi_xmin         <= roi_found ? cur_xmin : 16'd0;
                        roi_xmax         <= roi_found ? cur_xmax : 16'd0;
                        roi_ymin         <= roi_found ? cur_ymin : 16'd0;
                        roi_ymax         <= roi_found ? cur_ymax : 16'd0;
                    end else begin
                        flush_cnt <= flush_cnt + 2'd1;
                    end
                end
            end
        end
    end
endmodule
