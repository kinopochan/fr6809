// =============================================================================
// memory.sv  (simulation only)
//   64KB byte memory with asynchronous read and synchronous write.
//   Models the "hit = 1 cycle" assumption: read data is
//   valid in the same cycle the address is presented, and `ready` is always 1.
//   The `ready` handshake exists so a cache with stalls can replace this later.
// =============================================================================
module memory #(
    parameter string INIT_HEX = ""
) (
    input  logic        clk,
    input  logic [15:0] addr,
    input  logic        we,
    input  logic [7:0]  dout,    // CPU -> memory (write data)
    output logic [7:0]  din,     // memory -> CPU (read data)
    output logic        ready,

    // 32-bit instruction-fetch read port (aligned), for fetch_frontend.
    // Async "hit=1cycle" model: idata valid same cycle, so ivalid is always 1
    // (ireq ignored). Sync BRAM / cache substitutes its own latency handshake.
    input  logic [15:0] iaddr,
    output logic [31:0] idata,
    input  logic        ireq,
    output logic        ivalid
);
  assign ivalid = 1'b1;

  logic [7:0] mem [0:65535];

  initial begin
    integer i;
    for (i = 0; i < 65536; i = i + 1) mem[i] = 8'h00;
    if (INIT_HEX != "") $readmemh(INIT_HEX, mem);
  end

  assign ready = 1'b1;        // single-cycle (cache-hit) model

  // All async reads in one procedural block. (iverilog drops bytes when several
  // memory-array reads are mixed across continuous assigns / concatenations.)
  always @(*) begin
    din          = mem[addr];                 // data port
    idata[7:0]   = mem[iaddr];                 // 32-bit fetch port
    idata[15:8]  = mem[iaddr + 16'd1];
    idata[23:16] = mem[iaddr + 16'd2];
    idata[31:24] = mem[iaddr + 16'd3];
  end

  always_ff @(posedge clk) begin
    if (we) mem[addr] <= dout;
  end

endmodule
