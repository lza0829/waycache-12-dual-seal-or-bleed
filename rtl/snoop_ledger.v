`include "waycache_defs.vh"

// 邻核旁听私有戳记台账（单核一份，甲乙各持一份，互不混写）。
//
// 命中戳记以定深环形表保存最近的命中记录（标记/组号/双路命中页），并维护
// 滚动摘要 stamp_digest 与条数 stamp_live；黄金主存对读痕迹以独立计数与滚动
// 摘要 gold_digest 保存，故本核戳记与黄金对读痕迹永不混写成同一串。
//
// 邻核隔离口径：
//   `WC_ISO_SEAL  —— 邻核故障期间冻结台账：故障前戳记与黄金对读痕迹原样保留，
//                    故障在岗期间不再写入新记录，也不淘汰旧记录；
//   `WC_ISO_BLEED —— 邻核故障沿同步清零：戳记与黄金对读痕迹一并清空为空集，
//                    故障持续期间保持空集，并如实记录被串状态与丢弃条数。
module snoop_ledger (
    input  wire                  clk,
    input  wire                  rst_n,

    // 本核命中戳记与黄金主存对读痕迹写入
    input  wire                  stamp_en,
    input  wire [`WC_TAG_W-1:0]  stamp_tag,
    input  wire [`WC_IDX_W-1:0]  stamp_set,
    input  wire                  stamp_page,       // 双路命中页：0=左页 1=右页
    input  wire                  gold_en,
    input  wire [`WC_DATA_W-1:0] gold_data,

    // 邻核故障旁听钩与隔离口径
    input  wire                  neighbor_fault,   // 邻核故障告警在岗（电平）
    input  wire                  fault_event,      // 邻核故障沿（单拍）
    input  wire [1:0]            fault_context,    // 1=高频忙碌期 2=低频空闲期 3=回填半途
    input  wire [15:0]           fault_seq_in,
    input  wire                  iso_policy,       // 0=邻核密封 1=邻核被串清零

    // 台账观测
    output wire [15:0]           stamp_live,       // 当前有效戳记条数
    output wire [15:0]           gold_live,        // 当前有效黄金主存对读条数
    output wire [15:0]           drop_count,       // 被串清空的戳记条数
    output wire                  bleed_state,      // 是否处于被串状态
    output wire [1:0]            bleed_cause,      // 触发被串的上下文
    output wire [15:0]           fault_seq_view,   // 触发本次被串的邻核故障序号
    output wire [`WC_TAG_W-1:0]  head_tag,         // 最早留存戳记的标记
    output wire [`WC_IDX_W-1:0]  head_set,         // 最早留存戳记的组号
    output wire                  head_page,        // 最早留存戳记的命中页
    output wire [7:0]            stamp_digest,     // 戳记滚动摘要（八位便于观测）
    output wire [7:0]            gold_digest,      // 黄金对读滚动摘要（八位便于观测）
    output wire [`WC_DATA_W-1:0] gold_last,        // 最近一次黄金主存对读值
    output wire                  seal_hold,        // 邻核密封旁路钩已挡住串写（非直通）
    output wire                  neighbor_view     // 邻核故障旁听钩观测到的告警电平
);
    reg [`WC_TAG_W-1:0] tag_mem [0:`WC_STAMP_DEPTH-1];
    reg [`WC_IDX_W-1:0] set_mem [0:`WC_STAMP_DEPTH-1];
    reg                 page_mem[0:`WC_STAMP_DEPTH-1];

    reg [15:0] wr_ptr;       // 环形写入位置
    reg [15:0] live_cnt;     // 有效戳记条数（≤ 深度）
    reg [15:0] gold_cnt;     // 有效黄金对读条数
    reg [15:0] drop_r;       // 最近一次被串丢弃条数
    reg        bleed_r;
    reg [1:0]  cause_r;
    reg [15:0] seq_r;
    reg [7:0]  stamp_dig_r;
    reg [7:0]  gold_dig_r;
    reg [`WC_DATA_W-1:0] gold_last_r;

    wire frozen;
    wire clear_now;
    wire push_ok;
    wire gold_ok;
    wire [15:0] head_ptr;

    // 密封口径：邻核故障在岗期间冻结台账，故障前本核戳记原样保留。
    // 被串口径：故障沿清空后保持空集，不再接受新写入，确保观测始终为空集。
    assign frozen   = (neighbor_fault && (iso_policy == `WC_ISO_SEAL)) ||
                      (bleed_r && (iso_policy == `WC_ISO_BLEED));
    assign clear_now = fault_event && (iso_policy == `WC_ISO_BLEED);
    assign push_ok  = stamp_en && !frozen && !clear_now;
    assign gold_ok  = gold_en && !frozen && !clear_now;

    // 最早留存记录位置：写入指针回退有效条数
    assign head_ptr = wr_ptr - live_cnt;

    assign stamp_live     = live_cnt;
    assign gold_live      = gold_cnt;
    assign drop_count     = drop_r;
    assign bleed_state    = bleed_r;
    assign bleed_cause    = cause_r;
    assign fault_seq_view = seq_r;
    assign head_tag       = tag_mem[head_ptr[3:0]];
    assign head_set       = set_mem[head_ptr[3:0]];
    assign head_page      = page_mem[head_ptr[3:0]];
    assign stamp_digest   = stamp_dig_r;
    assign gold_digest    = gold_dig_r;
    assign gold_last      = gold_last_r;
    assign seal_hold      = frozen;
    assign neighbor_view  = neighbor_fault;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wr_ptr      <= 16'd0;
            live_cnt    <= 16'd0;
            gold_cnt    <= 16'd0;
            drop_r      <= 16'd0;
            bleed_r     <= 1'b0;
            cause_r     <= 2'd0;
            seq_r       <= 16'd0;
            stamp_dig_r <= 8'd0;
            gold_dig_r  <= 8'd0;
            gold_last_r <= {`WC_DATA_W{1'b0}};
        end else if (clear_now) begin
            // 同步清空为空集，并如实记录被串状态
            drop_r      <= live_cnt;
            live_cnt    <= 16'd0;
            gold_cnt    <= 16'd0;
            bleed_r     <= 1'b1;
            cause_r     <= fault_context;
            seq_r       <= fault_seq_in;
            stamp_dig_r <= 8'd0;
            gold_dig_r  <= 8'd0;
        end else if (push_ok) begin
            tag_mem[wr_ptr[3:0]]  <= stamp_tag;
            set_mem[wr_ptr[3:0]]  <= stamp_set;
            page_mem[wr_ptr[3:0]] <= stamp_page;
            wr_ptr      <= wr_ptr + 16'd1;
            if (live_cnt < `WC_STAMP_DEPTH) live_cnt <= live_cnt + 16'd1;
            stamp_dig_r <= ((stamp_dig_r << 1) ^ stamp_tag ^ {stamp_set, 4'd0} ^ {7'd0, stamp_page});
            if (gold_ok) begin
                gold_cnt    <= gold_cnt + 16'd1;
                gold_dig_r  <= gold_dig_r ^ gold_data[7:0];
                gold_last_r <= gold_data;
            end
        end else if (gold_ok) begin
            gold_cnt    <= gold_cnt + 16'd1;
            gold_dig_r  <= gold_dig_r ^ gold_data[7:0];
            gold_last_r <= gold_data;
        end
    end
endmodule
