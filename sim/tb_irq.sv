// =============================================================================
// tb_irq.sv - IRQ, FIRQ, NMI, SWI, SWI2, SWI3 and RTI
//   Drives the irq/firq/nmi lines in sequence, each deasserted once its ISR
//   has set its flag (so it does not re-trigger after RTI re-enables it).
// =============================================================================
`timescale 1ns/1ps

module tb_irq;
  logic clk = 0, rst = 1;
  always #5 clk = ~clk;

  logic [15:0] addr;
  logic        we, ready, trap;
  logic [7:0]  dout, din;
  logic        irq = 0, firq = 0, nmi = 0;
  logic [7:0]  a, b, dp, cc;
  logic [15:0] x, y, u, s, pc;

  logic [15:0] iaddr;
  logic [31:0] idata;
  logic        ireq, ivalid;
  core6809 dut (
    .clk(clk), .rst(rst),
    .addr(addr), .we(we), .dout(dout), .din(din), .ready(ready),
    .iaddr(iaddr), .idata(idata),
    .ireq(ireq), .ivalid(ivalid),
    .irq(irq), .firq(firq), .nmi(nmi),
    .dbg_a(a), .dbg_b(b), .dbg_x(x), .dbg_y(y), .dbg_u(u), .dbg_s(s),
    .dbg_pc(pc), .dbg_dp(dp), .dbg_cc(cc), .trap(trap)
  );
  memory #(.INIT_HEX("sim/obj/irq.hex")) u_mem (
    .clk(clk), .addr(addr), .we(we), .dout(dout), .din(din), .ready(ready),
    .iaddr(iaddr), .idata(idata), .ireq(ireq), .ivalid(ivalid)
  );

  integer errors = 0, cyc = 0;
  // global watchdog
  always @(posedge clk) begin
    cyc <= cyc + 1;
    if (cyc > 9000) begin $display("WATCHDOG timeout"); errors=errors+1; $finish; end
    if (trap)       begin $display("TRAP at PC~%04h", pc); errors=errors+1; $finish; end
  end

  task wait_flag(input [15:0] adr);
    begin while (u_mem.mem[adr] === 8'h00) @(posedge clk); end
  endtask

  task chk(input [8*16-1:0] name, input [15:0] adr, input [7:0] exp);
    begin
      if (u_mem.mem[adr] !== exp) begin
        $display("  FAIL %0s (mem[%04h]): got %02h expected %02h",
                 name, adr, u_mem.mem[adr], exp); errors = errors + 1;
      end else $display("  ok   %0s = %02h", name, u_mem.mem[adr]);
    end
  endtask

  initial begin
    repeat (4) @(posedge clk); rst = 0;

    // IRQ (asserted early; serviced once the program clears I)
    irq = 1;  wait_flag(16'h00E0);  irq = 0;
    // FIRQ
    firq = 1; wait_flag(16'h00E1);  firq = 0;
    // NMI (edge-triggered)
    nmi = 1;  wait_flag(16'h00E2);  nmi = 0;
    // SWI/SWI2/SWI3 run on their own; wait for completion sentinel
    wait_flag(16'hFF00);

    $display("--- done (PC=%04h, S=%04h) ---", pc, s);
    chk("IRQ",  16'h00E0, 8'hAA);
    chk("FIRQ", 16'h00E1, 8'hBB);
    chk("NMI",  16'h00E2, 8'hCC);
    chk("SWI",  16'h00E3, 8'hD1);
    chk("SWI2", 16'h00E4, 8'hD2);
    chk("SWI3", 16'h00E5, 8'hD3);
    chk("X_surv_hi", 16'h00E7, 8'h12);
    chk("X_surv_lo", 16'h00E8, 8'h34);
    if (s !== 16'h2000) begin
      $display("  FAIL S not balanced: got %04h expected 2000", s); errors=errors+1;
    end else $display("  ok   S balanced = %04h", s);

    if (errors == 0) $display("\n==== IRQ PASSED ====\n");
    else             $display("\n==== IRQ FAILED: %0d error(s) ====\n", errors);
    $finish;
  end
endmodule
