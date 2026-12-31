// mmr.sv -- 任意の部品: 64KB を 4KB x 16 ページに分けて、物理 28bit (256MB) に割り当てる。CPU 本体には要らない
//
// 1 エントリ = 物理ページ番号 16bit。データと命令の読み込みの両方を、組み合わせ回路で翻訳する。
//
// 書きかたは 3 つ:
//   1. MMRW 命令 ($14): mmr_cmd_* から直接。I/O ページを外してしまっても取り戻せる
//   2. レジスタ $FF20 + n*2 (上位)、$FF21 + n*2 (下位)。読める
//   3. 番地から張る口。C のポインタのように「先に番地がある」とき用
//        $FF80-$FF83 MADDR 28bit の物理番地 (ビッグエンディアン)。$FF83 を書いた時に、ページ PSEL に 番地 >> 12 が入る
//        $FF84-$FF85 MLOG  (読み) その番地が見える論理番地
//        $FF87       PSEL  bit3-0 = ページ、bit4 = 1 なら次のページに次の塊も (15 の次は 0)
//   番地はページ 15 = I/O のとき。I/O ページの中かどうかは、つなぐ側で見て cpu_we に掛ける (sim/tb_run.sv が見本)

`default_nettype none
module mmr #(
    parameter [15:0] RST_P0  = 16'd0,
    parameter [15:0] RST_P14 = 16'd14,
    parameter [15:0] RST_P15 = 16'hFFF1
)(
    input  wire        clk,
    input  wire        rst,

    input  wire [15:0] cpu_addr,
    input  wire        cpu_we,        // I/O ページへの書き込みのときだけ 1
    input  wire [7:0]  cpu_data_out,
    output wire        is_mmr,        // I/O ページ内オフセット $20-$3F と $80-$87 (番地から張る口)
    output reg  [7:0]  data_in,       // 読み出し (is_mmr のとき有効)

    output wire [27:0] phys_addr,
    input  wire [15:0] fetch_addr,
    output wire [27:0] fetch_phys,

    input  wire        mmr_cmd_we,
    input  wire [3:0]  mmr_cmd_idx,
    input  wire [15:0] mmr_cmd_data
);
    reg [15:0] tbl [0:15];
    integer i;

    wire is_tbl = (cpu_addr[11:5] == 7'b1111_001);     // オフセット $F20-$F3F
    wire is_win = (cpu_addr[11:3] == 9'h1F0);          // オフセット $F80-$F87
    assign is_mmr = is_tbl | is_win;
    wire [3:0] idx = cpu_addr[4:1];

    // ---- 番地から張る口
    reg  [7:0]  ma [0:3];
    reg  [4:0]  psel;
    wire [15:0] blk    = {ma[0][3:0], ma[1], ma[2][7:4]};   // b3 を書くサイクル: b0-b2 は前に書いたもの
    wire        commit = cpu_we && is_win && (cpu_addr[2:0] == 3'd3);

    always @(posedge clk) begin
        if (rst) begin
            for (i = 0; i < 16; i = i + 1) tbl[i] <= i[15:0];
            tbl[0]  <= RST_P0;
            tbl[14] <= RST_P14;
            tbl[15] <= RST_P15;
            ma[0] <= 8'd0; ma[1] <= 8'd0; ma[2] <= 8'd0; ma[3] <= 8'd0; psel <= 5'd0;
        end else if (mmr_cmd_we) begin
            tbl[mmr_cmd_idx] <= mmr_cmd_data;
        end else if (cpu_we && is_tbl) begin
            if (cpu_addr[0] == 1'b0) tbl[idx][15:8] <= cpu_data_out;
            else                     tbl[idx][7:0]  <= cpu_data_out;
        end else if (cpu_we && is_win) begin
            if (cpu_addr[2] == 1'b0)   ma[cpu_addr[1:0]] <= cpu_data_out;
            if (cpu_addr[2:0] == 3'd7) psel <= cpu_data_out[4:0];
            if (commit) begin
                tbl[psel[3:0]] <= blk;
                if (psel[4]) tbl[psel[3:0] + 4'd1] <= blk + 16'd1;    // 4bit で回り込む (15 の次は 0)
            end
        end
    end

    always @(*) begin
        if (is_win)
            case (cpu_addr[2:0])
                3'd0, 3'd1, 3'd2, 3'd3: data_in = ma[cpu_addr[1:0]];
                3'd4:    data_in = {psel[3:0], ma[2][3:0]};           // MLOG 上位
                3'd5:    data_in = ma[3];                             // MLOG 下位
                3'd7:    data_in = {3'd0, psel};
                default: data_in = 8'hFF;
            endcase
        else
            data_in = cpu_addr[0] ? tbl[idx][7:0] : tbl[idx][15:8];
    end

    assign phys_addr  = {tbl[cpu_addr[15:12]],   cpu_addr[11:0]};
    assign fetch_phys = {tbl[fetch_addr[15:12]], fetch_addr[11:0]};
endmodule
`default_nettype wire
