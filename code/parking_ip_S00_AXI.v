`timescale 1 ns / 1 ps

module sensor_gate_ctrl #(
    parameter integer DEBOUNCE_CYC = 1_000_000  // 100MHz 下 10ms；Testbench 可覆寫為 2
)(
    input  wire       clk,
    input  wire       rst_n,
    input  wire [7:0] sws_8bits,        // [7]=SW7(J20) 地感, [6]=SW6(H20) 防砸
    input  wire       accel_done_pulse, // 來自 B4 單拍完成脈衝
    input  wire       axi_err_pulse,    // 來自 B3 單拍異常脈衝
    input  wire       gate_open_cmd,    // 來自 B2 0x00[1]
    input  wire       irq_clr,          // 來自 B2 0x08[0]
    input  wire       err_clr,          // 來自 B2 0x08[1] 或 start 脈衝
    output reg        irq_out,          // 接至 IRQ_F2P[0] (GIC SPI #61)
    output reg  [1:0] irq_cause,        // [0]: SW7 觸發, [1]: B4 完成
    output reg        axi_err_latch,    // 接至 REG_STATUS[4]
    output wire       gate_actual_open, // 接至 REG_STATUS[3] 與 LED0
    output wire [7:0] sw_sync,          // 同步/去彈跳後開關狀態 -> 0x04
    output wire [7:0] leds_8bits
);
    // 1. 2-FF 同步器 (消除外部非同步機械開關亞穩態)
    reg [7:0] sw_d1, sw_d2;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sw_d1 <= 8'd0;
            sw_d2 <= 8'd0;
        end else begin
            sw_d1 <= sws_8bits;
            sw_d2 <= sw_d1;
        end
    end

    // 2. SW7 / SW6 獨立硬體去彈跳
    reg [23:0] db_cnt7, db_cnt6;
    reg        sw7_db, sw7_db_d1, sw6_db;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            db_cnt7   <= 24'd0;
            sw7_db    <= 1'b0;
            sw7_db_d1 <= 1'b0;
            db_cnt6   <= 24'd0;
            sw6_db    <= 1'b0;
        end else begin
            sw7_db_d1 <= sw7_db;

            if (sw_d2[7] != sw7_db) begin
                if (db_cnt7 >= DEBOUNCE_CYC - 1) begin
                    sw7_db  <= sw_d2[7];
                    db_cnt7 <= 24'd0;
                end else begin
                    db_cnt7 <= db_cnt7 + 24'd1;
                end
            end else begin
                db_cnt7 <= 24'd0;
            end

            if (sw_d2[6] != sw6_db) begin
                if (db_cnt6 >= DEBOUNCE_CYC - 1) begin
                    sw6_db  <= sw_d2[6];
                    db_cnt6 <= 24'd0;
                end else begin
                    db_cnt6 <= db_cnt6 + 24'd1;
                end
            end else begin
                db_cnt6 <= 24'd0;
            end
        end
    end

    wire sw7_posedge = sw7_db & ~sw7_db_d1;
    wire sw6_crush   = sw6_db;
    assign sw_sync   = {sw7_db, sw6_db, sw_d2[5:0]};

    // 3. 中斷與 AXI 錯誤鎖存 (新事件優先於清除)
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            irq_out       <= 1'b0;
            irq_cause     <= 2'b00;
            axi_err_latch <= 1'b0;
        end else begin
            if (irq_clr) begin
                irq_out   <= 1'b0;
                irq_cause <= 2'b00;
            end
            if (err_clr) begin
                axi_err_latch <= 1'b0;
            end

            if (sw7_posedge) begin
                irq_out      <= 1'b1;
                irq_cause[0] <= 1'b1;
            end
            if (accel_done_pulse) begin
                irq_out      <= 1'b1;
                irq_cause[1] <= 1'b1;
            end
            if (axi_err_pulse) begin
                irq_out       <= 1'b1;
                axi_err_latch <= 1'b1;
            end
        end
    end

    // 4. 硬體防砸互鎖輸出 (即使 Linux 當機，只要 SW6=1 強制維持開閘)
    assign gate_actual_open = gate_open_cmd | sw6_crush;

    // LED0(M15): 實際開閘, LED1(L15): SW6防砸, LED2(P16): B4完成, LED3(J16): IRQ, LED4: AXI錯誤
    assign leds_8bits = {3'b000, axi_err_latch, irq_out, irq_cause[1], sw6_crush, gate_actual_open};
endmodule
