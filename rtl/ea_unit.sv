// =============================================================================
// ea_unit.sv
//   Combinational effective-address calculation for 6809 indexed addressing
//  . One 16-bit adder; the whole EA forms in one cycle.
//
//   `ea` is the *intermediate* address: for direct indexed modes it is the
//   final EA; for indirect modes it is the pointer address to be dereferenced.
//   The auto inc/dec register write-back is intentionally NOT done here — it
//   lives in index_writeback.sv so it can become a forwarding source when the
//   core is pipelined.
//
//   postbyte = 1 RR I MMMM  (bit7=1); bit7=0 is the 5-bit-offset direct form.
//     RR: 00=X 01=Y 10=U 11=S        I: indirect flag        MMMM: mode
// =============================================================================
module ea_unit (
    input  logic [7:0]  postbyte,
    input  logic [15:0] X, Y, U, S, PC,
    input  logic [7:0]  A, B,
    input  logic [7:0]  off8,     // fetched 8-bit offset byte
    input  logic [15:0] off16,    // fetched 16-bit offset

    output logic [15:0] ea,
    output logic [1:0]  extra_bytes,   // additional offset bytes to fetch (0/1/2)
    output logic        is_indirect,
    output logic        invalid        // undefined postbyte encoding
);

  logic [1:0] RR;
  logic       I;
  logic [3:0] M;
  logic [15:0] base;

  assign RR = postbyte[6:5];
  assign I  = postbyte[4];
  assign M  = postbyte[3:0];

  always_comb begin
    case (RR)
      2'b00: base = X;
      2'b01: base = Y;
      2'b10: base = U;
      default: base = S;
    endcase
  end

  always_comb begin
    ea = 16'h0000;
    extra_bytes = 2'd0;
    is_indirect = 1'b0;
    invalid     = 1'b0;

    if (~postbyte[7]) begin
      // 5-bit signed offset, direct only, no extra bytes
      ea = base + {{11{postbyte[4]}}, postbyte[4:0]};
    end else begin
      unique case (M)
        4'b0000: ea = base;                                    // ,R+   (post-inc 1)
        4'b0001: begin ea = base;           is_indirect = I; end // ,R++ (post-inc 2)
        4'b0010: ea = base - 16'd1;                            // ,R-   (pre-dec 1)
        4'b0011: begin ea = base - 16'd2;   is_indirect = I; end // ,R-- (pre-dec 2)
        4'b0100: begin ea = base;           is_indirect = I; end // ,R
        4'b0101: begin ea = base + {{8{B[7]}}, B}; is_indirect = I; end // B,R
        4'b0110: begin ea = base + {{8{A[7]}}, A}; is_indirect = I; end // A,R
        4'b1000: begin ea = base + {{8{off8[7]}}, off8}; extra_bytes = 2'd1; is_indirect = I; end // n8,R
        4'b1001: begin ea = base + off16;          extra_bytes = 2'd2; is_indirect = I; end       // n16,R
        4'b1011: begin ea = base + {A, B};         is_indirect = I; end                           // D,R
        4'b1100: begin ea = PC + {{8{off8[7]}}, off8}; extra_bytes = 2'd1; is_indirect = I; end    // n8,PCR
        4'b1101: begin ea = PC + off16;            extra_bytes = 2'd2; is_indirect = I; end        // n16,PCR
        4'b1111: begin ea = off16; extra_bytes = 2'd2; is_indirect = 1'b1; invalid = ~I; end       // [n] extended indirect
        default: invalid = 1'b1;                               // 0111 / 1010 / 1110
      endcase
      // inc/dec-by-1 forms (0000, 0010) cannot be indirect
      if ((M == 4'b0000 || M == 4'b0010) && I) invalid = 1'b1;
    end
  end

endmodule
