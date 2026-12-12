`include "waycache_defs.vh"

// 双通道隔离并排壳：封装甲乙两套独立的片上缓存通道，并挂接两套旁听私有戳记台账。
//
// 邻核故障隔离口径由 iso_policy 统一选择：
//   `WC_ISO_SEAL  邻核密封  —— 邻核故障期间本核命中戳记、黄金主存对读痕迹与
//                              联检终评状态维持故障前原状；
//   `WC_ISO_BLEED 邻核被串清零 —— 邻核故障沿把本核命中戳记同步清空为空集，
//                              黄金主存对读痕迹如实反映被串清空，联检终评体现被串状态。
//
// 双核各自干净无故障时，两侧台账始终彼此分开可读，口径选择不改变既有隔离规矩。
module dual_bank_guard (
    input  wire                  clk,
    input  wire                  rst_n,

    // 邻核隔离口径与故障注入（甲乙互为邻核）
    input  wire                  iso_policy,
    input  wire                  a_fault_pulse,
    input  wire [1:0]            a_fault_ctx,
    input  wire                  b_fault_pulse,
    input  wire [1:0]            b_fault_ctx,
    input  wire                  fault_clear,

    // 通道甲请求与应答
    input  wire                  a_req_valid,
    output wire                  a_req_ready,
    input  wire [1:0]            a_req_op,
    input  wire [`WC_ADDR_W-1:0] a_req_addr,
    input  wire [`WC_DATA_W-1:0] a_req_wdata,
    input  wire [`WC_STRB_W-1:0] a_req_wstrb,
    output wire                  a_rsp_valid,
    output wire [`WC_DATA_W-1:0] a_rsp_rdata,
    output wire                  a_rsp_hit,
    output wire                  a_rsp_err,

    output wire                  a_mem_req_valid,
    output wire                  a_mem_req_write,
    output wire [`WC_ADDR_W-1:0] a_mem_req_addr,
    output wire [`WC_DATA_W-1:0] a_mem_req_wdata,
    input  wire                  a_mem_req_ready,
    input  wire                  a_mem_rsp_valid,
    input  wire [`WC_DATA_W-1:0] a_mem_rsp_rdata,
    input  wire                  a_mem_rsp_err,
    output wire [15:0]           a_cnt_miss,
    output wire [15:0]           a_cnt_wb,

    // 通道乙请求与应答
    input  wire                  b_req_valid,
    output wire                  b_req_ready,
    input  wire [1:0]            b_req_op,
    input  wire [`WC_ADDR_W-1:0] b_req_addr,
    input  wire [`WC_DATA_W-1:0] b_req_wdata,
    input  wire [`WC_STRB_W-1:0] b_req_wstrb,
    output wire                  b_rsp_valid,
    output wire [`WC_DATA_W-1:0] b_rsp_rdata,
    output wire                  b_rsp_hit,
    output wire                  b_rsp_err,

    output wire                  b_mem_req_valid,
    output wire                  b_mem_req_write,
    output wire [`WC_ADDR_W-1:0] b_mem_req_addr,
    output wire [`WC_DATA_W-1:0] b_mem_req_wdata,
    input  wire                  b_mem_req_ready,
    input  wire                  b_mem_rsp_valid,
    input  wire [`WC_DATA_W-1:0] b_mem_rsp_rdata,
    input  wire                  b_mem_rsp_err,
    output wire [15:0]           b_cnt_miss,
    output wire [15:0]           b_cnt_wb,

    // 黄金主存旁听痕迹钩（逐次对读注入，甲乙各自独立）
    input  wire                  a_gold_en,
    input  wire [`WC_DATA_W-1:0] a_gold_data,
    input  wire                  b_gold_en,
    input  wire [`WC_DATA_W-1:0] b_gold_data,

    // 通道甲台账观测
    output wire [15:0]           a_stamp_live,
    output wire [15:0]           a_gold_live,
    output wire [15:0]           a_stamp_drop,
    output wire                  a_bleed_state,
    output wire [1:0]            a_bleed_cause,
    output wire [15:0]           a_fault_seq,
    output wire [7:0]            a_stamp_digest,
    output wire [7:0]            a_gold_digest,
    output wire [7:0]            a_head_tag,
    output wire [3:0]            a_head_set,
    output wire                  a_seal_hold,
    output wire                  a_fault_alarm,

    // 通道乙台账观测
    output wire [15:0]           b_stamp_live,
    output wire [15:0]           b_gold_live,
    output wire [15:0]           b_stamp_drop,
    output wire                  b_bleed_state,
    output wire [1:0]            b_bleed_cause,
    output wire [15:0]           b_fault_seq,
    output wire [7:0]            b_stamp_digest,
    output wire [7:0]            b_gold_digest,
    output wire [7:0]            b_head_tag,
    output wire [3:0]            b_head_set,
    output wire                  b_seal_hold,
    output wire                  b_fault_alarm
);
    // 各通道最近请求观测
    wire [`WC_ADDR_W-1:0] a_dbg_lat_addr;
    wire [1:0]            a_dbg_lat_op;
    wire                  a_dbg_in_refill;
    wire                  a_dbg_hit_way;
    wire [3:0]            a_dbg_state;

    wire [`WC_ADDR_W-1:0] b_dbg_lat_addr;
    wire [1:0]            b_dbg_lat_op;
    wire                  b_dbg_in_refill;
    wire                  b_dbg_hit_way;
    wire [3:0]            b_dbg_state;

    wire [3:0]  a_parity_unused;
    wire [3:0]  b_parity_unused;
    wire [15:0] a_miss_unused;
    wire [15:0] b_miss_unused;

    // 邻核故障告警电平与故障序号（甲乙各自维护）
    reg                  a_alarm_r;
    reg                  b_alarm_r;
    reg [15:0]           fault_seq_r;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            a_alarm_r   <= 1'b0;
            b_alarm_r   <= 1'b0;
            fault_seq_r <= 16'd0;
        end else if (fault_clear) begin
            a_alarm_r   <= 1'b0;
            b_alarm_r   <= 1'b0;
        end else begin
            if (a_fault_pulse) begin
                a_alarm_r   <= 1'b1;
                fault_seq_r <= fault_seq_r + 16'd1;
            end
            if (b_fault_pulse) begin
                b_alarm_r   <= 1'b1;
                fault_seq_r <= fault_seq_r + 16'd1;
            end
        end
    end

    assign a_fault_alarm = a_alarm_r;
    assign b_fault_alarm = b_alarm_r;

    // 命中戳记写入沿：响应返回且命中时记录所在双路命中页。
    // 本核自身故障灯不影响本核记账；只有邻核故障经由台账旁听钩介入去留。
    wire a_stamp_en = a_rsp_valid && a_rsp_hit;
    wire b_stamp_en = b_rsp_valid && b_rsp_hit;

    waycache_top u_bank_alpha (
        .clk              (clk),
        .rst_n            (rst_n),
        .req_valid        (a_req_valid),
        .req_ready        (a_req_ready),
        .req_op           (a_req_op),
        .req_addr         (a_req_addr),
        .req_wdata        (a_req_wdata),
        .req_wstrb        (a_req_wstrb),
        .rsp_valid        (a_rsp_valid),
        .rsp_rdata        (a_rsp_rdata),
        .rsp_hit          (a_rsp_hit),
        .rsp_err          (a_rsp_err),
        .mem_req_valid    (a_mem_req_valid),
        .mem_req_write    (a_mem_req_write),
        .mem_req_addr     (a_mem_req_addr),
        .mem_req_wdata    (a_mem_req_wdata),
        .mem_req_ready    (a_mem_req_ready),
        .mem_rsp_valid    (a_mem_rsp_valid),
        .mem_rsp_rdata    (a_mem_rsp_rdata),
        .mem_rsp_err      (a_mem_rsp_err),
        .err_clear        (1'b0),
        .watchdog_limit   (16'd64),
        .err_sticky       (),
        .err_timeout      (),
        .err_count        (),
        .cnt_req          (),
        .cnt_rd_hit       (),
        .cnt_wr_hit       (),
        .cnt_miss         (a_cnt_miss),
        .cnt_wb           (a_cnt_wb),
        .cnt_maint        (),
        .cnt_way_conflict (),
        .dbg_state        (a_dbg_state),
        .dbg_victim_way   (),
        .dbg_hit_way      (a_dbg_hit_way),
        .dbg_byte_parity  (a_parity_unused),
        .dbg_lat_addr     (a_dbg_lat_addr),
        .dbg_lat_op       (a_dbg_lat_op),
        .dbg_in_refill    (a_dbg_in_refill)
    );

    waycache_top u_bank_beta (
        .clk              (clk),
        .rst_n            (rst_n),
        .req_valid        (b_req_valid),
        .req_ready        (b_req_ready),
        .req_op           (b_req_op),
        .req_addr         (b_req_addr),
        .req_wdata        (b_req_wdata),
        .req_wstrb        (b_req_wstrb),
        .rsp_valid        (b_rsp_valid),
        .rsp_rdata        (b_rsp_rdata),
        .rsp_hit          (b_rsp_hit),
        .rsp_err          (b_rsp_err),
        .mem_req_valid    (b_mem_req_valid),
        .mem_req_write    (b_mem_req_write),
        .mem_req_addr     (b_mem_req_addr),
        .mem_req_wdata    (b_mem_req_wdata),
        .mem_req_ready    (b_mem_req_ready),
        .mem_rsp_valid    (b_mem_rsp_valid),
        .mem_rsp_rdata    (b_mem_rsp_rdata),
        .mem_rsp_err      (b_mem_rsp_err),
        .err_clear        (1'b0),
        .watchdog_limit   (16'd64),
        .err_sticky       (),
        .err_timeout      (),
        .err_count        (),
        .cnt_req          (),
        .cnt_rd_hit       (),
        .cnt_wr_hit       (),
        .cnt_miss         (b_cnt_miss),
        .cnt_wb           (b_cnt_wb),
        .cnt_maint        (),
        .cnt_way_conflict (),
        .dbg_state        (b_dbg_state),
        .dbg_victim_way   (),
        .dbg_hit_way      (b_dbg_hit_way),
        .dbg_byte_parity  (b_parity_unused),
        .dbg_lat_addr     (b_dbg_lat_addr),
        .dbg_lat_op       (b_dbg_lat_op),
        .dbg_in_refill    (b_dbg_in_refill)
    );

    // 甲的邻核故障旁听钩：以乙核故障告警驱动甲核台账（左右互不混写）
    snoop_ledger u_ledger_alpha (
        .clk            (clk),
        .rst_n          (rst_n),
        .stamp_en       (a_stamp_en),
        .stamp_tag      (a_dbg_lat_addr[13:6]),
        .stamp_set      (a_dbg_lat_addr[5:2]),
        .stamp_page     (a_dbg_hit_way),
        .gold_en        (a_gold_en),
        .gold_data      (a_gold_data),
        .neighbor_fault (b_alarm_r),
        .fault_event    (b_fault_pulse),
        .fault_context  (b_fault_ctx),
        .fault_seq_in   (fault_seq_r),
        .iso_policy     (iso_policy),
        .stamp_live     (a_stamp_live),
        .gold_live      (a_gold_live),
        .drop_count     (a_stamp_drop),
        .bleed_state    (a_bleed_state),
        .bleed_cause    (a_bleed_cause),
        .fault_seq_view (a_fault_seq),
        .head_tag       (a_head_tag),
        .head_set       (a_head_set),
        .head_page      (),
        .stamp_digest   (a_stamp_digest),
        .gold_digest    (a_gold_digest),
        .gold_last      (),
        .seal_hold      (a_seal_hold),
        .neighbor_view  ()
    );

    // 乙的邻核故障旁听钩：以甲核故障告警驱动乙核台账（左右互不混写）
    snoop_ledger u_ledger_beta (
        .clk            (clk),
        .rst_n          (rst_n),
        .stamp_en       (b_stamp_en),
        .stamp_tag      (b_dbg_lat_addr[13:6]),
        .stamp_set      (b_dbg_lat_addr[5:2]),
        .stamp_page     (b_dbg_hit_way),
        .gold_en        (b_gold_en),
        .gold_data      (b_gold_data),
        .neighbor_fault (a_alarm_r),
        .fault_event    (a_fault_pulse),
        .fault_context  (a_fault_ctx),
        .fault_seq_in   (fault_seq_r),
        .iso_policy     (iso_policy),
        .stamp_live     (b_stamp_live),
        .gold_live      (b_gold_live),
        .drop_count     (b_stamp_drop),
        .bleed_state    (b_bleed_state),
        .bleed_cause    (b_bleed_cause),
        .fault_seq_view (b_fault_seq),
        .head_tag       (b_head_tag),
        .head_set       (b_head_set),
        .head_page      (),
        .stamp_digest   (b_stamp_digest),
        .gold_digest    (b_gold_digest),
        .gold_last      (),
        .seal_hold      (b_seal_hold),
        .neighbor_view  ()
    );
endmodule
