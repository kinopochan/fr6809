// tb_run.sv -- FR6809 をつなぐ見本。プログラムが走る、いちばん小さな機械 (emu/emu.c と同じ番地)
//   +bin= プログラム (物理 $1000 に置き、$1000 から走る)  +n= サイクルの上限  +stall= 0 以外なら、待ちを乱数で入れる
//   RAM 16MB (4KB ページで見る。始めは論理 = 物理)、ページ 15 は I/O:
//     $FF00 書くと 1 文字出る  $FF01 書くと終わる (値 = 終了コード)  $FF20-$FF3F, $FF80-$FF87 MMR (rtl/mmr.sv)  $FFF0-$FFFF ベクタ
`timescale 1ns/1ps
module tb_run;
  localparam [15:0] IOPG = 16'hFFF1;
  logic clk = 0, rst = 1; always #5 clk = ~clk;

  // ---- CPU
  logic [15:0] addr, iaddr, pc; logic we, oe, ireq, ivalid, ready, trap; logic [7:0] dout, din; logic [31:0] idata;
  logic mw; logic [3:0] mi; logic [15:0] md;
  core6809 cpu (.clk, .rst, .addr, .we, .oe, .dout, .din, .ready, .iaddr, .idata, .ireq, .ivalid, .irq(1'b0), .firq(1'b0), .nmi(1'b0),
    .dbg_a(), .dbg_b(), .dbg_x(), .dbg_y(), .dbg_u(), .dbg_s(), .dbg_pc(pc), .dbg_dp(), .dbg_cc(), .trap,
    .mmr_cmd_we(mw), .mmr_cmd_idx(mi), .mmr_cmd_data(md), .lock());

  // ---- 番地
  logic [27:0] pa, pf; logic ismmr; logic [7:0] mmrq;
  wire vec = addr[15:4] == 12'hFFF, io = pa[27:12] == IOPG && !vec, ior = io && addr[11:8] == 4'hF, wen = we && ready;
  mmr #(.RST_P15(IOPG)) u_mmr (.clk, .rst, .cpu_addr(addr), .cpu_we(wen && io), .cpu_data_out(dout), .is_mmr(ismmr), .data_in(mmrq), .phys_addr(pa),
    .fetch_addr(iaddr), .fetch_phys(pf), .mmr_cmd_we(mw), .mmr_cmd_idx(mi), .mmr_cmd_data(md));

  // ---- RAM。命令は 4 バイトずつ (iaddr はいつも 4 の倍数、下の番地が idata の下)
  logic [7:0] ram [0:(1 << 24) - 1]; logic go = 1;
  assign ready = go || !(oe || we);                          // データを触っていないときの ready は 1 (約束)
  always_comb begin
    if (vec) din = addr[3:0] == 4'hE ? 8'h10 : 8'h00;        // リセットの行き先 = $1000
    else if (io) din = ior && ismmr ? mmrq : 8'hFF;
    else din = pa[27:24] == 0 ? ram[pa[23:0]] : 8'hFF;
    idata = {ram[pf[23:0] + 3], ram[pf[23:0] + 2], ram[pf[23:0] + 1], ram[pf[23:0]]};
  end
  string bin; integer f, k, n = 0, lim = 2000000000, stall = 0, r;
  always @(posedge clk) begin
    if (stall != 0) begin r = $urandom(); go <= r[1:0] != 0; ivalid <= r[3:2] != 0; end
    if (!rst) begin
      n <= n + 1;
      if (wen && !vec && !io && pa[27:24] == 0) ram[pa[23:0]] <= dout;
      if (wen && ior && addr[7:0] == 8'h00) $write("%c", dout);
      if (wen && ior && addr[7:0] == 8'h01) begin $display("[exit %0d, %0d cycles]", dout, n); $finish; end
      if (trap || n > lim) begin $display("[%s, PC=%h]", trap ? "trap" : "stopped", pc); $finish; end
    end
  end
  initial begin
    if (!$value$plusargs("bin=%s", bin)) begin $display("+bin=prog.bin"); $finish; end
    void'($value$plusargs("n=%d", lim)); void'($value$plusargs("stall=%d", stall));
    f = $fopen(bin, "rb"); if (f == 0) begin $display("cannot open %s", bin); $finish; end
    k = $fread(ram, f, 24'h1000); $fclose(f); ivalid = 1; if (stall != 0) r = $urandom(stall);
    repeat (4) @(negedge clk); rst = 0;
  end
endmodule
