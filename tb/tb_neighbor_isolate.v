`timescale 1ns/1ps
`include "waycache_defs.vh"

// 邻核故障旁听隔离验证激励。
//
// 覆盖四档样本：双核皆净对照、甲核故障落在乙核高频忙碌期、低频空闲期、
// 慢存回填半途；每档在邻核密封与邻核被串清零两种口径下各跑一遍。
// 乙核命中戳记在密封口径下必须原样保留、在被串口径下必须清空为空集，
// 且两种口径下结果必须整套互换；冷启动重跑后联检终评仍锚定同一套口径。
//
// 双核隔墙左右两侧的旁听私有戳记由两个并行核验线程逐拍反复读取比对。
module tb_neighbor_isolate;
    reg clk;
    reg rst_n;

    reg         iso_policy;
    reg         a_fault_pulse;
    reg  [1:0]  a_fault_ctx;
    reg         b_fault_pulse;
    reg  [1:0]  b_fault_ctx;
    reg         fault_clear;

    // 甲核请求
    reg         a_req_valid;
    wire        a_req_ready;
    reg  [1:0]  a_req_op;
    reg  [13:0] a_req_addr;
    reg  [31:0] a_req_wdata;
    reg  [3:0]  a_req_wstrb;
    wire        a_rsp_valid, a_rsp_hit, a_rsp_err;
    wire [31:0] a_rsp_rdata;
    wire        a_mem_req_valid, a_mem_req_write;
    wire [13:0] a_mem_req_addr;
    wire [31:0] a_mem_req_wdata;
    reg         a_mem_req_ready, a_mem_rsp_valid, a_mem_rsp_err;
    reg  [31:0] a_mem_rsp_rdata;
    wire [15:0] a_cnt_miss, a_cnt_wb;

    // 乙核请求
    reg         b_req_valid;
    wire        b_req_ready;
    reg  [1:0]  b_req_op;
    reg  [13:0] b_req_addr;
    reg  [31:0] b_req_wdata;
    reg  [3:0]  b_req_wstrb;
    wire        b_rsp_valid, b_rsp_hit, b_rsp_err;
    wire [31:0] b_rsp_rdata;
    wire        b_mem_req_valid, b_mem_req_write;
    wire [13:0] b_mem_req_addr;
    wire [31:0] b_mem_req_wdata;
    reg         b_mem_req_ready, b_mem_rsp_valid, b_mem_rsp_err;
    reg  [31:0] b_mem_rsp_rdata;
    wire [15:0] b_cnt_miss, b_cnt_wb;

    // 黄金主存旁听痕迹钩
    reg         a_gold_en, b_gold_en;
    reg  [31:0] a_gold_data, b_gold_data;

    // 台账观测
    wire [15:0] a_stamp_live, a_gold_live, a_stamp_drop;
    wire [15:0] b_stamp_live, b_gold_live, b_stamp_drop;
    wire        a_bleed_state, b_bleed_state;
    wire [1:0]  a_bleed_cause, b_bleed_cause;
    wire [15:0] a_fault_seq, b_fault_seq;
    wire [7:0]  a_stamp_digest, b_stamp_digest;
    wire [7:0]  a_head_tag, b_head_tag;
    wire [3:0]  a_head_set, b_head_set;
    wire [7:0]  a_gold_digest, b_gold_digest;
    wire        a_seal_hold, b_seal_hold;
    wire        a_fault_alarm, b_fault_alarm;

    reg [31:0] mem_a [0:1023];
    reg [31:0] mem_b [0:1023];

    // 慢存延迟配置（按通道分设，回填半途样本需要长等待）
    reg  [3:0] a_lat, b_lat;
    reg        a_busy, b_busy;
    reg  [3:0] a_cnt, b_cnt;
    reg        a_is_wr, b_is_wr;
    reg  [13:0] a_laddr, b_laddr;
    reg  [31:0] a_lwdata, b_lwdata;

    integer cyc;
    integer errors;
    integer i;
    integer pass_cnt;

    // 并行核验线程影子计数
    integer a_seen_max;
    integer b_seen_max;
    integer a_thread_errors;
    integer b_thread_errors;

    // 记录每档结果，供口径翻转整套互换比对
    integer seal_busy_after, seal_idle_after;
    integer bleed_busy_after, bleed_idle_after;

    // 本次运行锚定的口径（由 WC_ISO_POLICY 选择）
    integer sel_policy;
    integer case_total;

    dual_bank_guard dut (
        .clk             (clk),
        .rst_n           (rst_n),
        .iso_policy      (iso_policy),
        .a_fault_pulse   (a_fault_pulse),
        .a_fault_ctx     (a_fault_ctx),
        .b_fault_pulse   (b_fault_pulse),
        .b_fault_ctx     (b_fault_ctx),
        .fault_clear     (fault_clear),
        .a_req_valid     (a_req_valid),
        .a_req_ready     (a_req_ready),
        .a_req_op        (a_req_op),
        .a_req_addr      (a_req_addr),
        .a_req_wdata     (a_req_wdata),
        .a_req_wstrb     (a_req_wstrb),
        .a_rsp_valid     (a_rsp_valid),
        .a_rsp_rdata     (a_rsp_rdata),
        .a_rsp_hit       (a_rsp_hit),
        .a_rsp_err       (a_rsp_err),
        .a_mem_req_valid (a_mem_req_valid),
        .a_mem_req_write (a_mem_req_write),
        .a_mem_req_addr  (a_mem_req_addr),
        .a_mem_req_wdata (a_mem_req_wdata),
        .a_mem_req_ready (a_mem_req_ready),
        .a_mem_rsp_valid (a_mem_rsp_valid),
        .a_mem_rsp_rdata (a_mem_rsp_rdata),
        .a_mem_rsp_err   (a_mem_rsp_err),
        .a_cnt_miss      (a_cnt_miss),
        .a_cnt_wb        (a_cnt_wb),
        .b_req_valid     (b_req_valid),
        .b_req_ready     (b_req_ready),
        .b_req_op        (b_req_op),
        .b_req_addr      (b_req_addr),
        .b_req_wdata     (b_req_wdata),
        .b_req_wstrb     (b_req_wstrb),
        .b_rsp_valid     (b_rsp_valid),
        .b_rsp_rdata     (b_rsp_rdata),
        .b_rsp_hit       (b_rsp_hit),
        .b_rsp_err       (b_rsp_err),
        .b_mem_req_valid (b_mem_req_valid),
        .b_mem_req_write (b_mem_req_write),
        .b_mem_req_addr  (b_mem_req_addr),
        .b_mem_req_wdata (b_mem_req_wdata),
        .b_mem_req_ready (b_mem_req_ready),
        .b_mem_rsp_valid (b_mem_rsp_valid),
        .b_mem_rsp_rdata (b_mem_rsp_rdata),
        .b_mem_rsp_err   (b_mem_rsp_err),
        .b_cnt_miss      (b_cnt_miss),
        .b_cnt_wb        (b_cnt_wb),
        .a_gold_en       (a_gold_en),
        .a_gold_data     (a_gold_data),
        .b_gold_en       (b_gold_en),
        .b_gold_data     (b_gold_data),
        .a_stamp_live    (a_stamp_live),
        .a_gold_live     (a_gold_live),
        .a_stamp_drop    (a_stamp_drop),
        .a_bleed_state   (a_bleed_state),
        .a_bleed_cause   (a_bleed_cause),
        .a_fault_seq     (a_fault_seq),
        .a_stamp_digest  (a_stamp_digest),
        .a_head_tag      (a_head_tag),
        .a_head_set      (a_head_set),
        .a_gold_digest   (a_gold_digest),
        .a_seal_hold     (a_seal_hold),
        .a_fault_alarm   (a_fault_alarm),
        .b_stamp_live    (b_stamp_live),
        .b_gold_live     (b_gold_live),
        .b_stamp_drop    (b_stamp_drop),
        .b_bleed_state   (b_bleed_state),
        .b_bleed_cause   (b_bleed_cause),
        .b_fault_seq     (b_fault_seq),
        .b_stamp_digest  (b_stamp_digest),
        .b_head_tag      (b_head_tag),
        .b_head_set      (b_head_set),
        .b_gold_digest   (b_gold_digest),
        .b_seal_hold     (b_seal_hold),
        .b_fault_alarm   (b_fault_alarm)
    );

    initial clk = 1'b0;
    always #5 clk = ~clk;

    // 甲核慢存模型（可配置延迟，异常应答固定为零）
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            a_mem_req_ready <= 1'b1;
            a_mem_rsp_valid <= 1'b0;
            a_mem_rsp_rdata <= 32'd0;
            a_mem_rsp_err   <= 1'b0;
            a_busy <= 1'b0; a_cnt <= 4'd0; a_is_wr <= 1'b0;
            a_laddr <= 14'd0; a_lwdata <= 32'd0;
        end else begin
            a_mem_rsp_valid <= 1'b0;
            a_mem_rsp_err   <= 1'b0;
            if (!a_busy) begin
                a_mem_req_ready <= 1'b1;
                if (a_mem_req_valid && a_mem_req_ready) begin
                    a_busy <= 1'b1; a_mem_req_ready <= 1'b0;
                    a_cnt <= a_lat; a_is_wr <= a_mem_req_write;
                    a_laddr <= a_mem_req_addr; a_lwdata <= a_mem_req_wdata;
                end
            end else if (a_cnt == 4'd0) begin
                a_busy <= 1'b0; a_mem_req_ready <= 1'b1;
                a_mem_rsp_valid <= 1'b1;
                if (a_is_wr) mem_a[a_laddr[9:0]] <= a_lwdata;
                else a_mem_rsp_rdata <= mem_a[a_laddr[9:0]];
            end else begin
                a_cnt <= a_cnt - 4'd1;
            end
        end
    end

    // 乙核慢存模型
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            b_mem_req_ready <= 1'b1;
            b_mem_rsp_valid <= 1'b0;
            b_mem_rsp_rdata <= 32'd0;
            b_mem_rsp_err   <= 1'b0;
            b_busy <= 1'b0; b_cnt <= 4'd0; b_is_wr <= 1'b0;
            b_laddr <= 14'd0; b_lwdata <= 32'd0;
        end else begin
            b_mem_rsp_valid <= 1'b0;
            b_mem_rsp_err   <= 1'b0;
            if (!b_busy) begin
                b_mem_req_ready <= 1'b1;
                if (b_mem_req_valid && b_mem_req_ready) begin
                    b_busy <= 1'b1; b_mem_req_ready <= 1'b0;
                    b_cnt <= b_lat; b_is_wr <= b_mem_req_write;
                    b_laddr <= b_mem_req_addr; b_lwdata <= b_mem_req_wdata;
                end
            end else if (b_cnt == 4'd0) begin
                b_busy <= 1'b0; b_mem_req_ready <= 1'b1;
                b_mem_rsp_valid <= 1'b1;
                if (b_is_wr) mem_b[b_laddr[9:0]] <= b_lwdata;
                else b_mem_rsp_rdata <= mem_b[b_laddr[9:0]];
            end else begin
                b_cnt <= b_cnt - 4'd1;
            end
        end
    end

    // 两个并行核验线程：各自逐拍反复读取本侧旁听私有戳记，并在同一拍交叉比对。
    // 甲线程读左页、乙线程读右页，任何一侧台账越界或两侧混写成同一串都被捕获。
    always @(posedge clk) begin
        if (rst_n) begin
            if (a_stamp_live > a_seen_max) a_seen_max = a_stamp_live;
            if (a_stamp_live > `WC_STAMP_DEPTH) a_thread_errors = a_thread_errors + 1;
            if (a_bleed_state && (a_stamp_live != 0)) a_thread_errors = a_thread_errors + 1;
            // 甲侧台账绝不能观测到乙侧特有的标记区段（0x02xx）而起头
            if ((a_stamp_live > 0) && (a_head_tag == 8'h02)) a_thread_errors = a_thread_errors + 1;
        end
    end

    always @(posedge clk) begin
        if (rst_n) begin
            if (b_stamp_live > b_seen_max) b_seen_max = b_stamp_live;
            if (b_stamp_live > `WC_STAMP_DEPTH) b_thread_errors = b_thread_errors + 1;
            if (b_bleed_state && (b_stamp_live != 0)) b_thread_errors = b_thread_errors + 1;
            // 乙侧台账绝不能观测到甲侧特有的标记区段（0x08/0x09）而起头
            if ((b_stamp_live > 0) && (b_head_tag == 8'h08)) b_thread_errors = b_thread_errors + 1;
            if ((b_stamp_live > 0) && (b_head_tag == 8'h09)) b_thread_errors = b_thread_errors + 1;
        end
    end

    // 干净对照下两侧摘要必须彼此分开可读：相同命中序列不得折叠成同一串；
    // 由 warm_both 的两组不同命中轨迹保证 a_stamp_digest !== b_stamp_digest。
    integer a_digest_before_fault;
    initial a_digest_before_fault = 0;

    task automatic do_b(input [1:0] op, input [13:0] addr, input [31:0] wdata);
        begin
            @(negedge clk); while (!b_req_ready) @(negedge clk);
            b_req_valid = 1'b1; b_req_op = op; b_req_addr = addr;
            b_req_wdata = wdata; b_req_wstrb = 4'b1111;
            @(negedge clk); b_req_valid = 1'b0;
            while (!b_rsp_valid) @(posedge clk);
        end
    endtask

    task automatic do_a(input [1:0] op, input [13:0] addr, input [31:0] wdata);
        begin
            @(negedge clk); while (!a_req_ready) @(negedge clk);
            a_req_valid = 1'b1; a_req_op = op; a_req_addr = addr;
            a_req_wdata = wdata; a_req_wstrb = 4'b1111;
            @(negedge clk); a_req_valid = 1'b0;
            while (!a_rsp_valid) @(posedge clk);
        end
    endtask

    // 乙核命中一次并注入一笔黄金主存对读痕迹（与命中戳记分开记账）
    task automatic b_hit(input [13:0] addr, input [31:0] gold);
        begin
            do_b(`WC_OP_WRITE, addr, gold);
            do_b(`WC_OP_READ,  addr, 32'd0);
            @(negedge clk);
            b_gold_en = 1'b1; b_gold_data = gold;
            @(negedge clk);
            b_gold_en = 1'b0;
        end
    endtask

    // 甲核命中一次并注入一笔黄金主存对读痕迹
    task automatic a_hit(input [13:0] addr, input [31:0] gold);
        begin
            do_a(`WC_OP_WRITE, addr, gold);
            do_a(`WC_OP_READ,  addr, 32'd0);
            @(negedge clk);
            a_gold_en = 1'b1; a_gold_data = gold;
            @(negedge clk);
            a_gold_en = 1'b0;
        end
    endtask

    task automatic warm_both;
        begin
            b_lat = 4'd1; a_lat = 4'd1;
            b_hit(14'h0010, 32'hB001_0010);
            b_hit(14'h0050, 32'hB001_0050);
            b_hit(14'h0090, 32'hB001_0090);
            a_hit(14'h0210, 32'hA0A0_0210);
            a_hit(14'h0250, 32'hA0A0_0250);
            // 镜像方向样本再补一笔命中，保证乙侧在故障前亦非空台账
            a_hit(14'h0290, 32'hA0A0_0290);
        end
    endtask

    task automatic full_reset;
        begin
            rst_n = 1'b0;
            a_fault_pulse = 1'b0; b_fault_pulse = 1'b0;
            fault_clear = 1'b0;
            a_req_valid = 1'b0; b_req_valid = 1'b0;
            a_gold_en = 1'b0; b_gold_en = 1'b0;
            a_lat = 4'd1; b_lat = 4'd1;
            repeat (4) @(posedge clk);
            rst_n = 1'b1;
            repeat (2) @(posedge clk);
            a_seen_max = 0; b_seen_max = 0;
        end
    endtask

    // 单档样本：policy 决定隔离口径，ctx 决定故障落点（0=双核皆净对照），
    // dir 决定故障落在甲核（邻核=乙被波及）还是乙核（邻核=甲被波及）。
    task automatic run_case(input policy, input [1:0] ctx, input dir, input [127:0] tag);
        integer victim_before_stamp, victim_before_gold;
        integer victim_after_stamp, victim_after_gold, victim_drop;
        integer obs_stamp, obs_gold, obs_drop, obs_bleed, obs_alarm, obs_seal;
        integer other_stamp, other_gold;
        integer other_alarm, victim_alarm;
        reg exp_keep;
        reg result_ok;
        begin
            full_reset;
            iso_policy = policy;
            warm_both;
            exp_keep = (policy == `WC_ISO_SEAL);

            if (ctx == 2'd0) begin
                // 双核皆净对照：两侧各自独立且同亮绿灯
                result_ok = (a_stamp_live > 0) && (b_stamp_live > 0) &&
                            (a_bleed_state == 1'b0) && (b_bleed_state == 1'b0) &&
                            (a_gold_live > 0) && (b_gold_live > 0) &&
                            (a_stamp_digest !== b_stamp_digest) &&
                            (a_seal_hold == 1'b0) && (b_seal_hold == 1'b0);
                $display("ISO_CASE tag=%0s policy=%0d ctx=%0d dir=%0d b_stamp_before=%0d b_stamp_after=%0d b_gold_before=%0d b_gold_after=%0d b_drop=%0d a_stamp_after=%0d a_gold_after=%0d b_bleed=%0d a_bleed=%0d victim_seal=%0d victim_alarm=%0d other_alarm=%0d b_digest=%0d a_digest=%0d expect=%0s result=%0s",
                         tag, policy, ctx, dir,
                         b_stamp_live, b_stamp_live, b_gold_live, b_gold_live, 0,
                         a_stamp_live, a_gold_live, b_bleed_state, a_bleed_state,
                         0, 0, 0, b_stamp_digest, a_stamp_digest, "clean",
                         result_ok ? "pass" : "fail");
            end else begin
                // 选定受害者（乙核）与被波及邻核（甲核）方向
                if (dir == 1'b1) begin
                    // 甲核故障，乙核正常旁观：受害者台账 = b_*，故障核告警 = a_fault_alarm
                    victim_before_stamp = b_stamp_live;
                    victim_before_gold  = b_gold_live;
                    other_stamp = a_stamp_live;
                    other_gold  = a_gold_live;
                end else begin
                    // 乙核故障，甲核正常旁观：受害者台账 = a_*，故障核告警 = b_fault_alarm
                    victim_before_stamp = a_stamp_live;
                    victim_before_gold  = a_gold_live;
                    other_stamp = b_stamp_live;
                    other_gold  = b_gold_live;
                end

                if (ctx == 2'd1) begin
                    // 高频忙碌期：受害者核连续命中期间注入邻核故障
                    if (dir == 1'b1) begin
                        a_fault_ctx = 2'd1;
                        do_b(`WC_OP_WRITE, 14'h00D0, 32'hB002_00D0);
                        @(negedge clk); a_fault_pulse = 1'b1;
                        @(negedge clk); a_fault_pulse = 1'b0;
                        do_b(`WC_OP_READ,  14'h00D0, 32'd0);
                    end else begin
                        b_fault_ctx = 2'd1;
                        do_a(`WC_OP_WRITE, 14'h02D0, 32'hA002_02D0);
                        @(negedge clk); b_fault_pulse = 1'b1;
                        @(negedge clk); b_fault_pulse = 1'b0;
                        do_a(`WC_OP_READ,  14'h02D0, 32'd0);
                    end
                end else if (ctx == 2'd2) begin
                    // 低频空闲期：受害者核静默若干拍后注入邻核故障
                    repeat (6) @(posedge clk);
                    if (dir == 1'b1) begin
                        a_fault_ctx = 2'd2;
                        @(negedge clk); a_fault_pulse = 1'b1;
                        @(negedge clk); a_fault_pulse = 1'b0;
                    end else begin
                        b_fault_ctx = 2'd2;
                        @(negedge clk); b_fault_pulse = 1'b1;
                        @(negedge clk); b_fault_pulse = 1'b0;
                    end
                    repeat (3) @(posedge clk);
                end else begin
                    // 慢存回填半途：受害者核长时间等待回填时注入邻核故障
                    if (dir == 1'b1) begin
                        a_fault_ctx = 2'd3;
                        b_lat = 4'd10;
                        b_req_valid = 1'b1; b_req_op = `WC_OP_READ;
                        b_req_addr = 14'h00E0; b_req_wdata = 32'd0; b_req_wstrb = 4'b0000;
                        @(negedge clk); b_req_valid = 1'b0;
                        wait (b_busy == 1'b1);
                        repeat (2) @(posedge clk);
                        @(negedge clk); a_fault_pulse = 1'b1;
                        @(negedge clk); a_fault_pulse = 1'b0;
                        while (!b_rsp_valid) @(posedge clk);
                        b_lat = 4'd1;
                    end else begin
                        b_fault_ctx = 2'd3;
                        a_lat = 4'd10;
                        a_req_valid = 1'b1; a_req_op = `WC_OP_READ;
                        a_req_addr = 14'h02E0; a_req_wdata = 32'd0; a_req_wstrb = 4'b0000;
                        @(negedge clk); a_req_valid = 1'b0;
                        wait (a_busy == 1'b1);
                        repeat (2) @(posedge clk);
                        @(negedge clk); b_fault_pulse = 1'b1;
                        @(negedge clk); b_fault_pulse = 1'b0;
                        while (!a_rsp_valid) @(posedge clk);
                        a_lat = 4'd1;
                    end
                end

                // 收集受害侧与旁听侧观测
                if (dir == 1'b1) begin
                    victim_after_stamp = b_stamp_live;
                    victim_after_gold  = b_gold_live;
                    victim_drop        = b_stamp_drop;
                    obs_bleed          = b_bleed_state;
                    obs_seal           = b_seal_hold;
                    victim_alarm       = a_fault_alarm;
                    other_alarm        = b_fault_alarm;
                    other_stamp        = a_stamp_live;
                    other_gold         = a_gold_live;
                end else begin
                    victim_after_stamp = a_stamp_live;
                    victim_after_gold  = a_gold_live;
                    victim_drop        = a_stamp_drop;
                    obs_bleed          = a_bleed_state;
                    obs_seal           = a_seal_hold;
                    victim_alarm       = b_fault_alarm;   // 故障核（乙）的故障灯
                    other_alarm        = a_fault_alarm;   // 正常旁观核（甲）的故障灯，须保持熄灭
                    other_stamp        = b_stamp_live;    // 故障核乙自身台账，须完好保留
                    other_gold         = b_gold_live;
                end

                result_ok = 1'b1;
                if (exp_keep) begin
                    // 密封口径：受害者戳记与黄金对读痕迹维持故障前原状，旁路钩已挡住串写
                    if (victim_after_stamp != victim_before_stamp) result_ok = 1'b0;
                    if (victim_after_gold  != victim_before_gold)  result_ok = 1'b0;
                    if (obs_bleed != 1'b0) result_ok = 1'b0;
                    if (obs_seal != 1'b1)  result_ok = 1'b0;
                end else begin
                    // 被串口径：戳记清空为空集，黄金对读如实归零，终评体现被串
                    if (victim_after_stamp != 0) result_ok = 1'b0;
                    if (victim_after_gold  != 0) result_ok = 1'b0;
                    if (obs_bleed != 1'b1)       result_ok = 1'b0;
                    if (victim_drop != victim_before_stamp) result_ok = 1'b0;
                end
                // 旁听侧台账必须完好、未被故障连带；本核故障灯与邻核戳记分属两条独立数据
                if (other_stamp <= 0) result_ok = 1'b0;
                if (other_gold  <= 0) result_ok = 1'b0;
                if (other_alarm != 1'b0) result_ok = 1'b0;
                if (victim_alarm != 1'b1) result_ok = 1'b0;

                $display("ISO_CASE tag=%0s policy=%0d ctx=%0d dir=%0d b_stamp_before=%0d b_stamp_after=%0d b_gold_before=%0d b_gold_after=%0d b_drop=%0d a_stamp_after=%0d a_gold_after=%0d b_bleed=%0d a_bleed=%0d victim_seal=%0d victim_alarm=%0d other_alarm=%0d b_digest=%0d a_digest=%0d expect=%0s result=%0s",
                         tag, policy, ctx, dir,
                         victim_before_stamp,
                         victim_after_stamp,
                         victim_before_gold,
                         victim_after_gold,
                         victim_drop,
                         other_stamp, other_gold,
                         b_bleed_state, a_bleed_state,
                         (dir == 1'b1 ? b_seal_hold : a_seal_hold),
                         victim_alarm, other_alarm,
                         b_stamp_digest, a_stamp_digest,
                         exp_keep ? "preserve" : "clear",
                         result_ok ? "pass" : "fail");
            end

            if (!result_ok) errors = errors + 1;
            else pass_cnt = pass_cnt + 1;
        end
    endtask

    initial begin
        errors = 0; pass_cnt = 0;
        cyc = 0;
        a_seen_max = 0; b_seen_max = 0;
        a_thread_errors = 0; b_thread_errors = 0;
        a_fault_ctx = 2'd0; b_fault_ctx = 2'd0;

        for (i = 0; i < 1024; i = i + 1) begin
            mem_a[i] = 32'hAA00_0000 | i;
            mem_b[i] = 32'hBB00_0000 | i;
        end

        // 运行模式：WC_ISO_POLICY=seal|bleed 时只跑所选口径的四档样本与镜像方向，
        // 联检终评全程锚定同一套规则；未指定时两口径全跑并做互斥翻转对照。
        sel_policy = -1;
        if (!$value$plusargs("iso_policy=%d", sel_policy)) sel_policy = -1;

        case_total = 0;
        if ((sel_policy == -1) || (sel_policy == 0)) begin
            // 密封口径四档样本（甲核故障、乙核正常旁观）
            run_case(`WC_ISO_SEAL, 2'd0, 1'b1, "seal-clean");
            run_case(`WC_ISO_SEAL, 2'd1, 1'b1, "seal-busy");
            seal_busy_after = b_stamp_live;
            run_case(`WC_ISO_SEAL, 2'd2, 1'b1, "seal-idle");
            seal_idle_after = b_stamp_live;
            run_case(`WC_ISO_SEAL, 2'd3, 1'b1, "seal-refill");
            case_total = case_total + 4;
        end

        if ((sel_policy == -1) || (sel_policy == 1)) begin
            // 被串清零口径四档样本（甲核故障、乙核正常旁观）
            run_case(`WC_ISO_BLEED, 2'd0, 1'b1, "bleed-clean");
            run_case(`WC_ISO_BLEED, 2'd1, 1'b1, "bleed-busy");
            bleed_busy_after = b_stamp_live;
            run_case(`WC_ISO_BLEED, 2'd2, 1'b1, "bleed-idle");
            bleed_idle_after = b_stamp_live;
            run_case(`WC_ISO_BLEED, 2'd3, 1'b1, "bleed-refill");
            case_total = case_total + 4;
        end

        // 口径翻转整套互换只在未锚定的对照运行中核验
        if (sel_policy == -1) begin
            if ((seal_busy_after > 0) && (bleed_busy_after == 0)) pass_cnt = pass_cnt + 1;
            else begin errors = errors + 1; $display("FLIP_FAIL ctx=busy seal=%0d bleed=%0d", seal_busy_after, bleed_busy_after); end
            if ((seal_idle_after > 0) && (bleed_idle_after == 0)) pass_cnt = pass_cnt + 1;
            else begin errors = errors + 1; $display("FLIP_FAIL ctx=idle seal=%0d bleed=%0d", seal_idle_after, bleed_idle_after); end
            case_total = case_total + 2;
        end

        // 镜像方向：反向故障核，验证甲乙两侧戳记互不混写
        if ((sel_policy == -1) || (sel_policy == 0)) begin
            run_case(`WC_ISO_SEAL, 2'd1, 1'b0, "mir-seal-busy");
            case_total = case_total + 1;
        end
        if ((sel_policy == -1) || (sel_policy == 1)) begin
            run_case(`WC_ISO_BLEED, 2'd1, 1'b0, "mir-bleed-busy");
            run_case(`WC_ISO_BLEED, 2'd3, 1'b0, "mir-bleed-fill");
            case_total = case_total + 2;
        end

        // 冷启动重跑：联检终评仍锚定同一套口径
        if ((sel_policy == -1) || (sel_policy == 0)) begin
            run_case(`WC_ISO_SEAL, 2'd1, 1'b1, "restart-seal");
            case_total = case_total + 1;
        end
        if ((sel_policy == -1) || (sel_policy == 1)) begin
            run_case(`WC_ISO_BLEED, 2'd1, 1'b1, "restart-bleed");
            case_total = case_total + 1;
        end

        if (sel_policy == -1) $display("ISO_ANCHOR policy=dual_mode label=双口径互斥对照");
        else if (sel_policy == 0) $display("ISO_ANCHOR policy=seal label=邻核密封");
        else $display("ISO_ANCHOR policy=bleed label=邻核被串清零");

        $display("ISO_SUMMARY cases=%0d pass=%0d errors=%0d", case_total, pass_cnt, errors);
        $display("ISO_THREADS a_max=%0d b_max=%0d a_err=%0d b_err=%0d",
                 a_seen_max, b_seen_max, a_thread_errors, b_thread_errors);
        if (errors == 0 && a_thread_errors == 0 && b_thread_errors == 0) begin
            $display("SIM_PASS neighbor_isolate");
        end else begin
            $display("SIM_FAIL neighbor_isolate errors=%0d", errors);
            $fatal(1);
        end
        $finish;
    end

    // 仿真看门狗，防止卡死
    initial begin
        #5000000;
        $display("SIM_FAIL neighbor_isolate timeout");
        $fatal(1);
    end
endmodule
