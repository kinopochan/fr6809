// tb_rand.sv -- 乱数の命令列を CPU で走らせ、書き込みの列をエミュレータの記録と 1 つずつ比べる (sim/run.sh rand)
//   +img= 64KB の中身 (hex)  +log= エミュレータの記録 (番地 4 桁 + 値 2 桁)  +n= 記録の数  +stall= 0 なら待ちなし、それ以外は乱数の種
//   メモリは $8000 から上が書けない。命令の後ごとに PSHS で全部のレジスタを書くので、書き込みが合えばレジスタも合っている
`timescale 1ns/1ps
module tb_rand;
  logic clk = 0, rst = 1; always #5 clk = ~clk;
  logic [15:0] addr, iaddr, pc; logic we, oe, ireq, ivalid, ready, go = 1, trap; logic [7:0] dout, din; logic [31:0] idata;
  core6809 dut (.clk, .rst, .addr, .we, .oe, .dout, .din, .ready, .iaddr, .idata, .ireq, .ivalid, .irq(1'b0), .firq(1'b0), .nmi(1'b0),
    .dbg_a(), .dbg_b(), .dbg_x(), .dbg_y(), .dbg_u(), .dbg_s(), .dbg_pc(pc), .dbg_dp(), .dbg_cc(), .trap, .mmr_cmd_we(), .mmr_cmd_idx(), .mmr_cmd_data(), .lock());
  logic [7:0] mem [0:65535]; logic [23:0] want [0:2000000]; string img, lg; integer n, stall, i = 0, cyc = 0, r = 1;
  assign ready = go || !(oe || we);                         // データを触っていないときの ready は 1 (約束)
  always_comb begin
    din = ready ? mem[addr] : 8'hA5;                       // 待たせている間は、でたらめを見せる
    idata = ivalid ? {mem[iaddr + 16'd3], mem[iaddr + 16'd2], mem[iaddr + 16'd1], mem[iaddr]} : 32'h3F3F3F3F;
  end
  always @(posedge clk) begin
    if (stall != 0) begin r = $urandom(); go <= r[1:0] != 0; ivalid <= r[3:2] != 0; end
    if (!rst) begin
      cyc <= cyc + 1;
      if (trap) begin $display("NG trap PC=%h (%0d)", pc, i); $finish; end
      if (we && ready) begin
        if ({addr, dout} !== want[i]) begin $display("NG write %0d: %h<-%h, want %h<-%h, PC=%h", i, addr, dout, want[i][23:8], want[i][7:0], pc); $finish; end
        if (!addr[15]) mem[addr] <= dout;
        i = i + 1; if (i == n) begin $display("OK %0d writes, %0d cycles", n, cyc); $finish; end
      end
      if (cyc > 20 * n + 10000) begin $display("NG timeout PC=%h (%0d)", pc, i); $finish; end
    end
  end
  initial begin
    void'($value$plusargs("img=%s", img)); void'($value$plusargs("log=%s", lg)); void'($value$plusargs("n=%d", n)); void'($value$plusargs("stall=%d", stall));
    $readmemh(img, mem); $readmemh(lg, want, 0, n - 1); ivalid = 1; if (stall != 0) r = $urandom(stall);
    repeat (4) @(negedge clk); rst = 0;
  end
endmodule
