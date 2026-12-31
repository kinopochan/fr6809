// =============================================================================
// index_writeback.sv
//   Auto inc/dec base-register write-back for 6809 indexed addressing,
//   kept on an independent path so it can serve as a
//   forwarding source once the core is pipelined (the main data hazard:
//   the next instruction reading the just-updated X/Y/U/S).
//
//   Active only for postbyte modes 0000/0001/0010/0011 (bit7=1):
//     inc is POST  -> wb_value = base + delta   (,R+  ,R++)
//     dec is PRE   -> wb_value = base - delta   (,R-  ,R--)
//     delta = 2 for the by-2 forms (M[0]=1), else 1.
// =============================================================================
module index_writeback (
    input  logic [7:0]  postbyte,
    input  logic [15:0] X, Y, U, S,

    output logic        wb_en,
    output logic [1:0]  wb_sel,     // 00=X 01=Y 10=U 11=S
    output logic [15:0] wb_value
);

  logic [1:0]  RR;
  logic [3:0]  M;
  logic [15:0] base;
  logic [15:0] delta;

  assign RR = postbyte[6:5];
  assign M  = postbyte[3:0];

  always_comb begin
    case (RR)
      2'b00: base = X;
      2'b01: base = Y;
      2'b10: base = U;
      default: base = S;
    endcase
  end

  assign wb_sel = RR;

  always_comb begin
    wb_en    = postbyte[7] && (M[3:2] == 2'b00);   // M in 0000..0011
    delta    = M[0] ? 16'd2 : 16'd1;
    wb_value = M[1] ? (base - delta)               // dec (pre)
                    : (base + delta);              // inc (post)
  end

endmodule
