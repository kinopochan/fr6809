// =============================================================================
// fetch_frontend.sv 
//   Instruction prefetch FIFO for the 6809 core.
//
//   - Shift-type FIFO (not circular) so branch/flush is trivial.
//   - Fills 32 bits (4 bytes) per cycle from a dedicated wide read port
//     (aligned), capturing the whole cache word instead of one byte.
//   - Exposes a combinational window of the next bytes (b0..b3) plus `avail`,
//     so the core front-end can consume several instruction bytes in one cycle
//     (opcode + postbyte + offset) — the actual source of the speed-up.
//   - `pop` (0..4) tells how many bytes the core consumed this cycle.
//   - flush/flush_pc redirect on branch/jump/interrupt.
//   - Self-modifying-code guard: a data store inside the prefetched window
//     invalidates the FIFO and refetches from the consume point.
//
//   Memory model here is the project's "hit = 1 cycle" async read: present
//   `iaddr`, get `idata` the same cycle. A cache with stalls can replace it.
// =============================================================================
module fetch_frontend (
    input  logic        clk,
    input  logic        rst,

    // wide (32-bit) instruction read port to memory (aligned).
    //   ireq : the FIFO is requesting the word at `iaddr`.
    //   ivalid: `idata` is valid for the presented `iaddr` this cycle.
    // Tie ivalid=1 for the project's async "hit=1cycle" memory (sim/memory.sv) and
    // behaviour is identical to a same-cycle read. Sync BRAM / a cache drives ivalid
    // with latency (e.g. ivalid = iaddr stable for 1 cycle); the FIFO then waits.
    output logic [15:0] iaddr,
    input  logic [31:0] idata,
    output logic        ireq,
    input  logic        ivalid,

    // combinational byte window to the core
    output logic [7:0]  b0, b1, b2, b3,
    output logic [3:0]  avail,        // valid bytes in FIFO (0..8)

    // core consumes `pop` bytes this cycle (0..4, must be <= avail)
    input  logic [2:0]  pop,

    // redirect (branch/jump/interrupt/reset)
    input  logic        flush,
    input  logic [15:0] flush_pc,

    // self-modifying-code guard: a data store this cycle
    input  logic        dwr,
    input  logic [15:0] dwr_addr
);

  logic [7:0]  fifo [0:7];
  logic [3:0]  count;
  logic [15:0] fetch_pc;    // address of the next byte to enqueue
  logic [1:0]  skip;        // bytes to drop from the next (post-flush) fill

  assign b0 = fifo[0];
  assign b1 = fifo[1];
  assign b2 = fifo[2];
  assign b3 = fifo[3];
  assign avail = count;
  // Fetch port always tracks the registered fetch_pc. A flush/SMC refills on the
  // NEXT cycle (1-bubble) so the redirect target (flush_pc, which is fed by the
  // opcode→decode→branch path) only loads a register here instead of chaining
  // through the alignment-fill into the FIFO — that kept Fmax up.
  assign iaddr = {fetch_pc[15:2], 2'b00};
  assign ireq  = ~rst;                  // continuously request the next fetch word

  // consume point = address of fifo[0] = (fetch_pc - count) once aligned;
  // before the first fill `skip` accounts for the alignment discard.
  logic [15:0] consume_pc;
  assign consume_pc = fetch_pc - {12'b0, count};

  // wide word split into bytes (avoids variable-base part-select)
  logic [7:0] ib [0:3];
  assign ib[0] = idata[7:0];
  assign ib[1] = idata[15:8];
  assign ib[2] = idata[23:16];
  assign ib[3] = idata[31:24];

  // SMC: store address inside [consume_pc, fetch_pc) makes the FIFO stale
  logic smc_hit;
  assign smc_hit = dwr && (count != 0) &&
                   (dwr_addr >= consume_pc) && (dwr_addr < fetch_pc);

  // fill when there is room for a 4-byte word after this cycle's pop
  logic do_fill;
  logic [3:0] cnt_after_pop;
  assign cnt_after_pop = count - {1'b0, pop};
  assign do_fill = (cnt_after_pop <= 4'd4);

  integer i;
  logic [7:0]  nfifo [0:7];
  logic [3:0]  ncount;
  logic [1:0]  use_skip;
  logic [2:0]  fill_n;
  logic [3:0]  si, di;       // clean 4-bit array indices (iverilog dislikes
                             // computed integer indices on array reads)

  always_ff @(posedge clk) begin
    if (rst) begin
      count <= 0; fetch_pc <= 0; skip <= 0;
      for (i=0;i<8;i=i+1) fifo[i] <= 8'h00;
    end else if (flush) begin
      // registered (1-bubble) redirect: just record the target; the normal path
      // refills from fetch_pc next cycle (honouring `skip` for misalignment).
      // The core's istall holds S_FETCH until avail>=needed, so this is automatic.
      count <= 0; fetch_pc <= flush_pc; skip <= flush_pc[1:0];
      for (i=0;i<8;i=i+1) fifo[i] <= 8'h00;
    end else if (smc_hit) begin
      // drop everything, refetch from where the core is still reading
      count <= 0; fetch_pc <= consume_pc; skip <= consume_pc[1:0];
      for (i=0;i<8;i=i+1) fifo[i] <= 8'h00;
    end else begin
      // 1) shift out `pop` consumed bytes
      for (i=0;i<8;i=i+1) begin
        si = i[3:0] + {1'b0, pop};
        nfifo[i] = (si < 4'd8) ? fifo[si] : 8'h00;
      end
      ncount = count - {1'b0, pop};

      // 2) optionally append a freshly read word (skipping the misaligned head).
      //    Only when the requested word is valid (ivalid); otherwise hold iaddr=
      //    fetch_pc and wait — the core's istall covers any underrun.
      use_skip = skip;
      fill_n   = 3'(4 - use_skip);
      if (do_fill && ivalid) begin
        for (i=0;i<4;i=i+1)
          if (i[3:0] >= {2'b0, use_skip}) begin
            di = ncount + (i[3:0] - {2'b0, use_skip});
            nfifo[di] = ib[i[1:0]];
          end
        ncount   = ncount + {1'b0, fill_n};
        fetch_pc <= fetch_pc + {13'b0, fill_n};
        skip     <= 2'd0;
      end

      for (i=0;i<8;i=i+1) fifo[i] <= nfifo[i];
      count <= ncount;
    end
  end

endmodule
