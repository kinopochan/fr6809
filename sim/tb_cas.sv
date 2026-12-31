// tb_cas.sv -- CAS ($15) の試験 (sim/run.sh cas)
//   sim/cas.asm の結果 ($2000-) と、lock の出方を確かめる。
//   lock: CAS の読み書き (成功 4 回、失敗 2 回) のときだけ 1。ほかのアクセスでは 0
`timescale 1ns/1ps
module tb_cas;
    reg         clk = 0, rst = 1;
    wire [15:0] addr;  wire we, oe;  wire [7:0] dout;
    reg  [7:0]  din;
    wire [15:0] iaddr; reg [31:0] idata; wire ireq;
    wire [15:0] dbg_pc; wire trap; wire lock;
    integer     i, errors = 0, nlock = 0, nlock_bad = 0, cycles = 0;

    reg [7:0] mem [0:65535];

    core6809 u_cpu (
        .clk(clk), .rst(rst),
        .addr(addr), .we(we), .oe(oe), .dout(dout),
        .din(din), .ready(1'b1),
        .iaddr(iaddr), .idata(idata), .ireq(ireq), .ivalid(1'b1),
        .irq(1'b0), .firq(1'b0), .nmi(1'b0),
        .dbg_a(), .dbg_b(), .dbg_x(), .dbg_y(), .dbg_u(), .dbg_s(),
        .dbg_pc(dbg_pc), .dbg_dp(), .dbg_cc(), .trap(trap),
        .mmr_cmd_we(), .mmr_cmd_idx(), .mmr_cmd_data(), .lock(lock)
    );

    always @(posedge clk) if (we) mem[addr] <= dout;
    always @(*) begin
        if (addr == 16'hFFFE || addr == 16'hFFFF) din = 8'h00;
        else din = mem[addr];
        idata = {mem[iaddr + 16'd3], mem[iaddr + 16'd2], mem[iaddr + 16'd1], mem[iaddr]};
    end
    always #5 clk = ~clk;

    // lock の付いたアクセスを数え、CAS の対象番地以外で lock が立っていないかを見る
    always @(posedge clk) if (!rst && (we || oe) && lock) begin
        nlock = nlock + 1;
        if (!(addr == 16'h1000 || addr == 16'h1001 || addr == 16'h1104 || addr == 16'h1105 ||
              addr == 16'h1200 || addr == 16'h1201 || addr == 16'h1300 || addr == 16'h1301)) begin
            nlock_bad = nlock_bad + 1;
            $display("NG: lock 中に CAS 以外の番地 %h", addr);
        end
    end

    task chk16(input [15:0] a, input [15:0] exp_v, input string what);
        if ({mem[a], mem[a + 1]} !== exp_v) begin
            $display("NG: %0s: %h 期待 %h", what, {mem[a], mem[a + 1]}, exp_v); errors = errors + 1;
        end
    endtask
    task chk8(input [15:0] a, input [7:0] mask, input [7:0] exp_v, input string what);
        if ((mem[a] & mask) !== exp_v) begin
            $display("NG: %0s: %h 期待 %h (mask %h)", what, mem[a] & mask, exp_v, mask); errors = errors + 1;
        end
    endtask

    initial begin
        for (i = 0; i < 65536; i = i + 1) mem[i] = 8'h12;
        $readmemh("sim/obj/cas.hex", mem);
        repeat (4) @(negedge clk); rst = 0;
        while (mem[16'h20FF] !== 8'h5A && !trap && cycles < 20000) begin @(posedge clk); cycles = cycles + 1; end
        if (trap) begin $display("NG: trap PC=%h", dbg_pc); errors = errors + 1; end
        if (mem[16'h20FF] !== 8'h5A) begin $display("NG: 終わらない PC=%h", dbg_pc); errors = errors + 1; end
        chk8 (16'h2000, 8'h0F, 8'h04, "T1 CC (Z=1、N=V=C=0)");
        chk16(16'h2002, 16'hABCD, "T1 書いた値");
        chk16(16'h2004, 16'hABCD, "T2 D に今の値");
        chk8 (16'h2006, 8'h0F, 8'h01, "T2 CC (Z=0、C=1)");
        chk16(16'h2008, 16'hABCD, "T2 メモリはそのまま");
        chk16(16'h200A, 16'h0008, "T3 4,u");
        chk16(16'h200C, 16'h000A, "T4 10 回足す");
        chk16(16'h200E, 16'h0BEE, "T5 [$1302]");
        // lock 付きのアクセス: T1 4 + T2 2 + T3 4 + T4 10x4 + T5 4 = 54
        if (nlock != 54 || nlock_bad != 0) begin
            $display("NG: lock 付きのアクセス %0d (期待 54)、番地外 %0d", nlock, nlock_bad); errors = errors + 1;
        end
        $display("%0d サイクル、lock 付きアクセス %0d", cycles, nlock);
        if (errors == 0) $display("=== ALL PASS ===");
        else             $display("=== FAIL (%0d) ===", errors);
        $finish;
    end
endmodule
