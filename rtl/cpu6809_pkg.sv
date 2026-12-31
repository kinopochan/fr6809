// =============================================================================
// cpu6809_pkg.sv
//   Shared constants for the 6809-compatible core.
//   Kept to localparams (no enums) for maximum tool portability
//   (Icarus -g2012 / Quartus).
// =============================================================================
package cpu6809_pkg;

  // ---- Condition Code register bit positions (CC = E F H I N Z V C) --------
  localparam int CC_C = 0;  // carry / borrow
  localparam int CC_V = 1;  // signed overflow
  localparam int CC_Z = 2;  // zero
  localparam int CC_N = 3;  // negative
  localparam int CC_I = 4;  // IRQ mask
  localparam int CC_H = 5;  // half-carry (bit3->bit4)
  localparam int CC_F = 6;  // FIRQ mask
  localparam int CC_E = 7;  // entire flag

  // ---- ALU operation codes -------------------------------------------------
  // Unary ops act on operand B; binary ops act on A (op) B.
  localparam logic [4:0] ALU_LD  = 5'd0;   // pass B            : NZ, V=0
  localparam logic [4:0] ALU_ADD = 5'd1;   // A + B            : HNZVC
  localparam logic [4:0] ALU_ADC = 5'd2;   // A + B + C        : HNZVC
  localparam logic [4:0] ALU_SUB = 5'd3;   // A - B            : NZVC
  localparam logic [4:0] ALU_SBC = 5'd4;   // A - B - C        : NZVC
  localparam logic [4:0] ALU_AND = 5'd5;   // A & B            : NZ, V=0
  localparam logic [4:0] ALU_OR  = 5'd6;   // A | B            : NZ, V=0
  localparam logic [4:0] ALU_EOR = 5'd7;   // A ^ B            : NZ, V=0
  localparam logic [4:0] ALU_CMP = 5'd8;   // A - B (no wb)    : NZVC
  localparam logic [4:0] ALU_BIT = 5'd9;   // A & B (no wb)    : NZ, V=0
  localparam logic [4:0] ALU_INC = 5'd10;  // B + 1            : NZV
  localparam logic [4:0] ALU_DEC = 5'd11;  // B - 1            : NZV
  localparam logic [4:0] ALU_COM = 5'd12;  // ~B              : NZ, V=0, C=1
  localparam logic [4:0] ALU_NEG = 5'd13;  // 0 - B            : NZVC
  localparam logic [4:0] ALU_LSR = 5'd14;  // B >> 1 (logical) : NZ(N=0)C
  localparam logic [4:0] ALU_ROR = 5'd15;  // rotate right thru C
  localparam logic [4:0] ALU_ASR = 5'd16;  // B >>> 1 (arith)  : NZC
  localparam logic [4:0] ALU_ASL = 5'd17;  // B << 1           : NZVC
  localparam logic [4:0] ALU_ROL = 5'd18;  // rotate left thru C
  localparam logic [4:0] ALU_TST = 5'd19;  // B (no wb)        : NZ, V=0
  localparam logic [4:0] ALU_CLR = 5'd20;  // 0                : N=0 Z=1 V=0 C=0

endpackage
