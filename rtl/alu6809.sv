// =============================================================================
// alu6809.sv
//   Combinational 8-bit ALU for the 6809 core, with full flag generation.
//   The core decides which flags to commit and whether to write the result;
//   the ALU always reports what each flag *would* be for the given op.
// =============================================================================
import cpu6809_pkg::*;

module alu6809 (
    input  logic [4:0] op,        // ALU_* operation
    input  logic [7:0] a,         // operand A (accumulator side)
    input  logic [7:0] b,         // operand B (memory / unary operand)
    input  logic       cin,       // carry-in (CC.C) for ADC/SBC/ROL/ROR

    output logic [7:0] result,
    output logic       fN,
    output logic       fZ,
    output logic       fV,
    output logic       fC,
    output logic       fH
);

  logic [8:0] sum;     // 9-bit to capture carry
  logic [4:0] h_sum;   // low-nibble add for half-carry

  always_comb begin
    // defaults
    result = 8'h00;
    fN = 1'b0; fZ = 1'b0; fV = 1'b0; fC = cin; fH = 1'b0;
    sum = 9'd0; h_sum = 5'd0;

    unique case (op)
      // ---------------- pass / logic ------------------------------------
      ALU_LD: begin
        result = b;
        fN = b[7]; fZ = (b == 8'h00); fV = 1'b0;
      end
      ALU_AND, ALU_BIT: begin
        result = a & b;
        fN = result[7]; fZ = (result == 8'h00); fV = 1'b0;
      end
      ALU_OR: begin
        result = a | b;
        fN = result[7]; fZ = (result == 8'h00); fV = 1'b0;
      end
      ALU_EOR: begin
        result = a ^ b;
        fN = result[7]; fZ = (result == 8'h00); fV = 1'b0;
      end
      ALU_TST: begin
        result = b;
        fN = b[7]; fZ = (b == 8'h00); fV = 1'b0;
      end
      ALU_CLR: begin
        result = 8'h00;
        fN = 1'b0; fZ = 1'b1; fV = 1'b0; fC = 1'b0;
      end
      ALU_COM: begin
        result = ~b;
        fN = result[7]; fZ = (result == 8'h00); fV = 1'b0; fC = 1'b1;
      end

      // ---------------- addition ----------------------------------------
      ALU_ADD, ALU_ADC: begin
        logic c;
        c     = (op == ALU_ADC) ? cin : 1'b0;
        sum   = {1'b0, a} + {1'b0, b} + {8'b0, c};
        h_sum = {1'b0, a[3:0]} + {1'b0, b[3:0]} + {4'b0, c};
        result = sum[7:0];
        fN = sum[7]; fZ = (sum[7:0] == 8'h00);
        fC = sum[8]; fH = h_sum[4];
        fV = (a[7] == b[7]) && (sum[7] != a[7]);
      end

      // ---------------- subtraction / compare ---------------------------
      ALU_SUB, ALU_SBC, ALU_CMP: begin
        logic c;
        c     = (op == ALU_SBC) ? cin : 1'b0;     // borrow-in
        sum   = {1'b0, a} - {1'b0, b} - {8'b0, c};
        result = sum[7:0];
        fN = sum[7]; fZ = (sum[7:0] == 8'h00);
        fC = sum[8];                              // borrow out
        fV = (a[7] != b[7]) && (sum[7] != a[7]);
      end
      ALU_NEG: begin
        sum   = 9'd0 - {1'b0, b};
        result = sum[7:0];
        fN = sum[7]; fZ = (sum[7:0] == 8'h00);
        fC = (b != 8'h00);                        // borrow (0 - b)
        fV = (b == 8'h80);
      end

      // ---------------- inc / dec ---------------------------------------
      ALU_INC: begin
        result = b + 8'd1;
        fN = result[7]; fZ = (result == 8'h00);
        fV = (b == 8'h7F);                        // C unaffected
      end
      ALU_DEC: begin
        result = b - 8'd1;
        fN = result[7]; fZ = (result == 8'h00);
        fV = (b == 8'h80);                        // C unaffected
      end

      // ---------------- shifts / rotates --------------------------------
      ALU_ASL, ALU_ROL: begin
        logic lsb;
        lsb    = (op == ALU_ROL) ? cin : 1'b0;
        result = {b[6:0], lsb};
        fC = b[7];
        fN = result[7]; fZ = (result == 8'h00);
        fV = b[7] ^ b[6];
      end
      ALU_LSR: begin
        result = {1'b0, b[7:1]};
        fC = b[0];
        fN = 1'b0; fZ = (result == 8'h00);
      end
      ALU_ASR: begin
        result = {b[7], b[7:1]};
        fC = b[0];
        fN = result[7]; fZ = (result == 8'h00);
      end
      ALU_ROR: begin
        result = {cin, b[7:1]};
        fC = b[0];
        fN = result[7]; fZ = (result == 8'h00);
      end

      default: ;
    endcase
  end

endmodule
