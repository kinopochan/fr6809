// =============================================================================
// core6809.sv -- MC6809 compatible CPU core
//
//   All documented MC6809 instructions, addressing modes and interrupts.
//   Same results as the MC6809, NOT the same cycle counts.
//   Two additions: MMRW ($14) and CAS ($15), both undefined on the MC6809.
//   Undefined opcodes and postbytes assert `trap` and stop the CPU.
//
//   Bus rules: hold `ready` at 1 while neither `oe` nor `we` is active.
//   sim/tb_run.sv is the smallest working example.
// =============================================================================
import cpu6809_pkg::*;

module core6809 (
    input  logic        clk,
    input  logic        rst,        // synchronous, active high

    output logic [15:0] addr,
    output logic        we,
    output logic        oe,          // data-port read strobe (for sync mem stalls)
    output logic [7:0]  dout,
    input  logic [7:0]  din,
    input  logic        ready,

    // wide (32-bit) instruction-prefetch port to memory (Phase 2 FIFO)
    output logic [15:0] iaddr,
    input  logic [31:0] idata,
    output logic        ireq,        // instruction fetch request
    input  logic        ivalid,      // idata valid for iaddr (tie 1 for async mem)

    // interrupt request lines (active high; NMI is edge-detected internally)
    input  logic        irq,
    input  logic        firq,
    input  logic        nmi,

    // debug / verification taps
    output logic [7:0]  dbg_a,
    output logic [7:0]  dbg_b,
    output logic [15:0] dbg_x,
    output logic [15:0] dbg_y,
    output logic [15:0] dbg_u,
    output logic [15:0] dbg_s,
    output logic [15:0] dbg_pc,
    output logic [7:0]  dbg_dp,
    output logic [7:0]  dbg_cc,
    output logic        trap,

    // MMR side-channel: write-only escape hatch (undefined-opcode MMRW instr).
    // Writes one logical->physical page map entry directly, bypassing the
    // address bus, so MMR stays reachable even if the I/O page is mapped out.
    output logic        mmr_cmd_we,    // 1-cycle write strobe
    output logic [3:0]  mmr_cmd_idx,   // logical page 0..15
    output logic [15:0] mmr_cmd_data,  // physical page number (= D)

    // CAS ($15, SMP 用): read-modify-write の間 1。共有メモリのアービタが見て、
    // その間ほかの CPU にバスを渡さない。
    output logic        lock
);

  // ---- architectural registers --------------------------------------------
  logic [7:0]  A, B, DP, CC;
  logic [15:0] X, Y, U, S, PC;

  // ---- working registers ---------------------------------------------------
  logic [7:0]  ir;            // opcode
  logic [7:0]  pb;            // postbyte (indexed)
  logic [15:0] ea;            // effective address
  logic [15:0] opnd;          // fetched operand value / offset bytes
  logic [15:0] wr_data;       // value to store to memory

  // ---- DIP: decoded-instruction packet -----------------------
  // The execute (back) stage reads these LATCHED decode controls instead of the
  // live `d_*` (which decode the front's current opcode). Latched at handoff in
  // FUSED_FETCH, so the back is decoupled from the front's in-flight opcode.
  logic [4:0]  dip_alu_op;
  logic [3:0]  dip_acc;
  logic        dip_w16, dip_from_acc, dip_is_load, dip_is_store;
  logic        dip_is_alu16, dip_alu16_sub, dip_alu16_cmp;
  logic        dip_is_mul, dip_is_sex, dip_is_abx, dip_is_tfr, dip_is_exg;
  logic        dip_is_cc, dip_cc_and, dip_is_cwai;
  logic        dip_is_mmrw;
  logic        dip_is_cas;
  logic        dip_is_daa, dip_is_nop;
  logic        dip_writes_reg, dip_writes_mem, dip_no_wb;
  logic [7:0]  ptr_hi;        // high byte during indirect / pull
  logic [7:0]  stkmask;       // PSH/PUL register bitmask
  logic [3:0]  stkidx;        // current bit index during PSH/PUL
  logic        stk_u;         // active stack for PSH/PUL sequence (1=U,0=S)
  // ---- interrupt state ----
  logic        nmi_prev;      // for NMI edge detect
  logic        nmi_pending;   // latched NMI edge
  logic        svc;           // servicing an interrupt (push -> vector)
  logic        cwai;          // CWAI: state pushed, waiting for interrupt
  logic [15:0] vec_addr;      // interrupt vector address
  logic        set_i, set_f;  // masks to set after stacking

  assign dbg_a=A; assign dbg_b=B; assign dbg_x=X; assign dbg_y=Y;
  assign dbg_u=U; assign dbg_s=S; assign dbg_pc=PC; assign dbg_dp=DP;
  assign dbg_cc=CC;

  // ---- register selector codes --------------------------------------------
  localparam logic [3:0] R_A=0, R_B=1, R_D=2, R_X=3, R_Y=4, R_U=5, R_S=6;

  // ---- addressing-mode codes ----------------------------------------------
  localparam logic [2:0] AM_INH=0, AM_IMM=1, AM_DIR=2, AM_EXT=3,
                         AM_IDX=4, AM_REL=5, AM_BAD=6;

  // ---- FSM states ----------------------------------------------------------
  localparam logic [5:0]
     S_RST_HI = 0,  S_RST_LO = 1,  S_FETCH  = 2,  S_DECODE = 3,
     S_IMM_A  = 4,  S_IMM_B  = 5,
     S_DIR    = 6,  S_EXT_A  = 7,  S_EXT_B  = 8,
     S_IDX_PB = 9,  S_IDX_O8 = 10, S_IDX_O16A=11, S_IDX_O16B=12,
     S_IDX_EA = 13, S_IDX_PA = 14, S_IDX_PB2 =15,
     S_DISP   = 16,
     S_RD8    = 17, S_RD16_A = 18, S_RD16_B = 19,
     S_EXEC   = 20,
     S_WR8    = 21, S_WR16_A = 22, S_WR16_B = 23,
     S_REL    = 24, S_TRAP   = 25,
     // stack + subroutine
     S_PSH_PB = 26, S_PSH_T  = 27, S_PSH_LO = 28, S_PSH_HI = 29, S_PSH_8 = 30,
     S_PUL_PB = 31, S_PUL_T  = 32, S_PUL_8  = 33, S_PUL_HI = 34, S_PUL_LO = 35,
     S_JSR_LO = 36, S_JSR_HI = 37, S_BSR    = 38, S_RTS_HI = 39, S_RTS_LO = 40,
     // page2/3 prefixes + long branches
     S_FETCH2 = 41, S_LREL_A = 42, S_LREL_B = 43, S_LBR = 44,
     // interrupts
     S_VEC_HI = 45, S_VEC_LO = 46, S_RTI_CC = 47, S_SYNC = 48, S_CWAIT = 49;
  logic [5:0] state;

  // page select: 1 = page1, 2 = page2 ($10 prefix), 3 = page3 ($11 prefix)
  logic [1:0] page;

  // =========================================================================
  // Decode (combinational from `ir`)
  // =========================================================================
  logic [2:0] d_am;
  logic [4:0] d_alu_op;
  logic [3:0] d_acc;
  logic       d_w16;
  logic       d_is_load;
  logic       d_is_store;
  logic       d_is_jmp;
  logic       d_is_lea;
  logic       d_lea_z;       // LEAX/LEAY affect Z; LEAS/LEAU don't
  logic       d_is_alu16;    // ADDD/SUBD/CMPX (16-bit ALU)
  logic       d_alu16_sub;   // 1=SUB/CMP, 0=ADD
  logic       d_alu16_cmp;   // CMPX: flags only
  logic       d_is_mul;
  logic       d_is_sex;
  logic       d_is_abx;
  logic       d_is_tfr;
  logic       d_is_exg;
  logic       d_is_mmrw;     // MMRW: write an MMR map entry via the side channel
  logic       d_is_daa, d_is_nop;
  logic       d_is_cas;      // CAS: 16-bit compare-and-swap (SMP)
  logic       d_is_psh;      // PSHS/PSHU
  logic       d_is_pul;      // PULS/PULU
  logic       d_stack_u;     // 1=U stack (PSHU/PULU), 0=S stack
  logic       d_is_jsr;
  logic       d_is_bsr;
  logic       d_is_rts;
  logic       d_is_lbr;      // long (16-bit) conditional/unconditional branch
  logic       d_is_lbsr;     // long BSR
  logic       d_is_swi;      // SWI / SWI2 / SWI3 (level from `page`)
  logic       d_is_rti;      // RTI
  logic       d_is_sync;     // SYNC
  logic       d_is_cwai;     // CWAI
  logic       d_is_branch;
  logic [3:0] d_brcond;
  logic       d_writes_reg;
  logic       d_writes_mem;
  logic       d_no_wb;
  logic       d_from_acc;
  logic       d_is_cc;
  logic       d_cc_and;
  logic       d_valid;

  function automatic logic [4:0] accop(input logic [3:0] ln);
    case (ln)
      4'h0: accop = ALU_SUB;  4'h1: accop = ALU_CMP;  4'h2: accop = ALU_SBC;
      4'h4: accop = ALU_AND;  4'h5: accop = ALU_BIT;  4'h6: accop = ALU_LD;
      4'h8: accop = ALU_EOR;  4'h9: accop = ALU_ADC;  4'hA: accop = ALU_OR;
      4'hB: accop = ALU_ADD;  default: accop = ALU_LD;
    endcase
  endfunction

  function automatic logic [4:0] unop(input logic [3:0] ln);
    case (ln)
      4'h0: unop = ALU_NEG;  4'h3: unop = ALU_COM;  4'h4: unop = ALU_LSR;
      4'h6: unop = ALU_ROR;  4'h7: unop = ALU_ASR;  4'h8: unop = ALU_ASL;
      4'h9: unop = ALU_ROL;  4'hA: unop = ALU_DEC;  4'hC: unop = ALU_INC;
      4'hD: unop = ALU_TST;  4'hF: unop = ALU_CLR;  default: unop = ALU_TST;
    endcase
  endfunction

  // high-nibble -> addressing mode for the accumulator/RMW grid
  function automatic logic [2:0] grid_am(input logic [3:0] hn);
    case (hn)
      4'h8, 4'hC: grid_am = AM_IMM;
      4'h9, 4'hD: grid_am = AM_DIR;
      4'hA, 4'hE: grid_am = AM_IDX;
      4'hB, 4'hF: grid_am = AM_EXT;
      default:    grid_am = AM_BAD;
    endcase
  endfunction

  // Decode is driven from `dec_op`/`dec_page` rather than the registered
  // `ir`/`page` so the opcode can be decoded *during* the fetch cycle (B1:
  // S_DECODE folded into S_FETCH). In every non-fetch state these equal
  // ir/page, so all execute-stage consumers are unchanged.
  logic [7:0] dec_op;
  logic [1:0] dec_page;
  always_comb begin
    case (state)
      S_FETCH:  begin dec_op = fb0; dec_page = 2'd1;  end // fresh page-1 opcode
      S_FETCH2: begin dec_op = fb0; dec_page = page;  end // opcode after a prefix
      default:  begin dec_op = ir;  dec_page = page;  end
    endcase
  end

  always_comb begin
    logic [3:0] hn, ln;
    hn = dec_op[7:4];
    ln = dec_op[3:0];

    d_am = AM_INH; d_alu_op = ALU_LD; d_acc = R_A; d_w16 = 1'b0;
    d_is_load = 1'b0; d_is_store = 1'b0; d_is_jmp = 1'b0;
    d_is_lea = 1'b0; d_lea_z = 1'b0;
    d_is_alu16 = 1'b0; d_alu16_sub = 1'b0; d_alu16_cmp = 1'b0;
    d_is_mul = 1'b0; d_is_sex = 1'b0; d_is_abx = 1'b0; d_is_daa = 1'b0; d_is_nop = 1'b0;
    d_is_tfr = 1'b0; d_is_exg = 1'b0; d_is_mmrw = 1'b0; d_is_cas = 1'b0;
    d_is_psh = 1'b0; d_is_pul = 1'b0; d_stack_u = 1'b0;
    d_is_jsr = 1'b0; d_is_bsr = 1'b0; d_is_rts = 1'b0;
    d_is_lbr = 1'b0; d_is_lbsr = 1'b0;
    d_is_swi = 1'b0; d_is_rti = 1'b0;
    d_is_sync = 1'b0; d_is_cwai = 1'b0;
    d_is_branch = 1'b0; d_brcond = 4'h0;
    d_writes_reg = 1'b0; d_writes_mem = 1'b0; d_no_wb = 1'b0;
    d_from_acc = 1'b0; d_is_cc = 1'b0; d_cc_and = 1'b0; d_valid = 1'b1;

    if (dec_page == 2'd1) begin
    casez (dec_op)
      // ---- misc inherent / immediate ----------------------------------
      8'h12: begin d_am = AM_INH; d_is_nop = 1'b1; end                   // NOP
      8'h19: begin d_am = AM_INH; d_is_daa = 1'b1; end                   // DAA
      8'h1A: begin d_am = AM_IMM; d_is_cc = 1'b1; d_cc_and = 1'b0; end   // ORCC
      8'h1C: begin d_am = AM_IMM; d_is_cc = 1'b1; d_cc_and = 1'b1; end   // ANDCC
      8'h1D: begin d_am = AM_INH; d_is_sex = 1'b1; end                   // SEX
      8'h3A: begin d_am = AM_INH; d_is_abx = 1'b1; end                   // ABX
      8'h3D: begin d_am = AM_INH; d_is_mul = 1'b1; end                   // MUL
      8'h1E: begin d_am = AM_IMM; d_is_exg = 1'b1; end                   // EXG (reg postbyte)
      8'h1F: begin d_am = AM_IMM; d_is_tfr = 1'b1; end                   // TFR (reg postbyte)
      8'h14: begin d_am = AM_IMM; d_is_mmrw = 1'b1; end                  // MMRW (page-idx postbyte; value=D)
      // CAS <idx>: 16-bit compare-and-swap (FR6809 extension, SMP).
      //   [ea]==D なら [ea]<-Y (Z=1)、違えば D<-[ea] (Z=0)。N/Z/V/C は CMPD [ea] と同じ。
      //   2 バイト読み -> 比較 -> (一致なら) 2 バイト書き。その間 lock=1。
      8'h15: begin d_am = AM_IDX; d_w16 = 1'b1; d_is_cas = 1'b1; d_acc = R_D; end

      // ---- stack + subroutine -----------------------------------
      8'h34: begin d_is_psh = 1'b1; d_stack_u = 1'b0; end                // PSHS
      8'h35: begin d_is_pul = 1'b1; d_stack_u = 1'b0; end                // PULS
      8'h36: begin d_is_psh = 1'b1; d_stack_u = 1'b1; end                // PSHU
      8'h37: begin d_is_pul = 1'b1; d_stack_u = 1'b1; end                // PULU
      8'h39: begin d_is_rts = 1'b1; end                                  // RTS
      8'h3B: begin d_is_rti = 1'b1; end                                  // RTI
      8'h3F: begin d_is_swi = 1'b1; end                                  // SWI
      8'h13: begin d_is_sync = 1'b1; end                                 // SYNC
      8'h3C: begin d_am = AM_IMM; d_is_cwai = 1'b1; end                  // CWAI #imm
      8'h8D: begin d_is_bsr = 1'b1; end                                  // BSR (8-bit rel)
      8'h9D,8'hAD,8'hBD: begin d_is_jsr = 1'b1; d_am = grid_am(hn); end   // JSR dir/idx/ext

      // ---- LEA (indexed) ----------------------------------------------
      8'h30: begin d_am=AM_IDX; d_is_lea=1; d_acc=R_X; d_lea_z=1; end    // LEAX
      8'h31: begin d_am=AM_IDX; d_is_lea=1; d_acc=R_Y; d_lea_z=1; end    // LEAY
      8'h32: begin d_am=AM_IDX; d_is_lea=1; d_acc=R_S; d_lea_z=0; end    // LEAS
      8'h33: begin d_am=AM_IDX; d_is_lea=1; d_acc=R_U; d_lea_z=0; end    // LEAU

      // ---- short branches 0x20-0x2F -----------------------------------
      8'h2?: begin d_am = AM_REL; d_is_branch = 1'b1; d_brcond = ln; end

      // ---- long branches (page1): LBRA / LBSR -------------------------
      8'h16: begin d_is_lbr = 1'b1; d_brcond = 4'h0; end                 // LBRA (always)
      8'h17: begin d_is_lbsr = 1'b1; end                                 // LBSR

      // ---- inherent unary on A / B ------------------------------------
      8'h40, 8'h43, 8'h44, 8'h46, 8'h47, 8'h48, 8'h49,
      8'h4A, 8'h4C, 8'h4D, 8'h4F: begin
        d_am=AM_INH; d_acc=R_A; d_alu_op=unop(ln); d_from_acc=1'b1;
        d_no_wb=(ln==4'hD); d_writes_reg=~d_no_wb;
      end
      8'h50, 8'h53, 8'h54, 8'h56, 8'h57, 8'h58, 8'h59,
      8'h5A, 8'h5C, 8'h5D, 8'h5F: begin
        d_am=AM_INH; d_acc=R_B; d_alu_op=unop(ln); d_from_acc=1'b1;
        d_no_wb=(ln==4'hD); d_writes_reg=~d_no_wb;
      end

      // ---- memory RMW group: direct 0x00-0x0F / indexed 0x60-0x6F /
      //      extended 0x70-0x7F ; with JMP at x'E -----------------------
      8'h00,8'h03,8'h04,8'h06,8'h07,8'h08,8'h09,8'h0A,8'h0C,8'h0D,8'h0F: begin
        d_am=AM_DIR; d_alu_op=unop(ln); d_no_wb=(ln==4'hD); d_writes_mem=~d_no_wb;
      end
      8'h0E: begin d_am=AM_DIR; d_is_jmp=1'b1; end
      8'h60,8'h63,8'h64,8'h66,8'h67,8'h68,8'h69,8'h6A,8'h6C,8'h6D,8'h6F: begin
        d_am=AM_IDX; d_alu_op=unop(ln); d_no_wb=(ln==4'hD); d_writes_mem=~d_no_wb;
      end
      8'h6E: begin d_am=AM_IDX; d_is_jmp=1'b1; end
      8'h70,8'h73,8'h74,8'h76,8'h77,8'h78,8'h79,8'h7A,8'h7C,8'h7D,8'h7F: begin
        d_am=AM_EXT; d_alu_op=unop(ln); d_no_wb=(ln==4'hD); d_writes_mem=~d_no_wb;
      end
      8'h7E: begin d_am=AM_EXT; d_is_jmp=1'b1; end

      // ---- 16-bit load/store (imm/dir/idx/ext) ------------------------
      8'h8E,8'h9E,8'hAE,8'hBE: begin d_w16=1; d_is_load=1;  d_acc=R_X; d_am=grid_am(hn); end // LDX
      8'h9F,8'hAF,8'hBF:       begin d_w16=1; d_is_store=1; d_acc=R_X; d_am=grid_am(hn); d_writes_mem=1; end // STX
      8'hCC,8'hDC,8'hEC,8'hFC: begin d_w16=1; d_is_load=1;  d_acc=R_D; d_am=grid_am(hn); end // LDD
      8'hDD,8'hED,8'hFD:       begin d_w16=1; d_is_store=1; d_acc=R_D; d_am=grid_am(hn); d_writes_mem=1; end // STD
      8'hCE,8'hDE,8'hEE,8'hFE: begin d_w16=1; d_is_load=1;  d_acc=R_U; d_am=grid_am(hn); end // LDU
      8'hDF,8'hEF,8'hFF:       begin d_w16=1; d_is_store=1; d_acc=R_U; d_am=grid_am(hn); d_writes_mem=1; end // STU

      // ---- 16-bit ALU: SUBD / ADDD / CMPX (imm/dir/idx/ext) -----------
      8'h83,8'h93,8'hA3,8'hB3: begin d_w16=1; d_is_alu16=1; d_alu16_sub=1; d_acc=R_D; d_am=grid_am(hn); end // SUBD
      8'hC3,8'hD3,8'hE3,8'hF3: begin d_w16=1; d_is_alu16=1; d_alu16_sub=0; d_acc=R_D; d_am=grid_am(hn); end // ADDD
      8'h8C,8'h9C,8'hAC,8'hBC: begin d_w16=1; d_is_alu16=1; d_alu16_sub=1; d_alu16_cmp=1; d_acc=R_X; d_am=grid_am(hn); end // CMPX

      // ---- regular 8-bit accumulator grid -----------------------------
      default: begin
        if ((hn==4'h8)||(hn==4'h9)||(hn==4'hA)||(hn==4'hB)||
            (hn==4'hC)||(hn==4'hD)||(hn==4'hE)||(hn==4'hF)) begin
          d_acc = (hn>=4'hC) ? R_B : R_A;
          d_am  = grid_am(hn);
          if (ln==4'h6) begin
            d_alu_op=ALU_LD; d_is_load=1'b1; d_writes_reg=1'b1;
          end else if (ln==4'h7) begin
            if (d_am==AM_IMM) begin d_valid=1'b0; d_am=AM_BAD; end
            else begin d_is_store=1'b1; d_writes_mem=1'b1; end
          end else if (ln==4'h0||ln==4'h1||ln==4'h2||ln==4'h4||ln==4'h5||
                       ln==4'h8||ln==4'h9||ln==4'hA||ln==4'hB) begin
            d_alu_op=accop(ln); d_no_wb=(ln==4'h1)||(ln==4'h5); d_writes_reg=~d_no_wb;
          end else begin
            d_valid=1'b0; d_am=AM_BAD;
          end
        end else begin
          d_valid=1'b0; d_am=AM_BAD;
        end
      end
    endcase
    end else if (dec_page == 2'd2) begin
      // ================= page 2 ($10 prefix) =========================
      casez (dec_op)
        8'h8E,8'h9E,8'hAE,8'hBE: begin d_w16=1; d_is_load=1;  d_acc=R_Y; d_am=grid_am(hn); end          // LDY
        8'h9F,8'hAF,8'hBF:       begin d_w16=1; d_is_store=1; d_acc=R_Y; d_am=grid_am(hn); d_writes_mem=1; end // STY
        8'hCE,8'hDE,8'hEE,8'hFE: begin d_w16=1; d_is_load=1;  d_acc=R_S; d_am=grid_am(hn); end          // LDS
        8'hDF,8'hEF,8'hFF:       begin d_w16=1; d_is_store=1; d_acc=R_S; d_am=grid_am(hn); d_writes_mem=1; end // STS
        8'h83,8'h93,8'hA3,8'hB3: begin d_w16=1; d_is_alu16=1; d_alu16_sub=1; d_alu16_cmp=1; d_acc=R_D; d_am=grid_am(hn); end // CMPD
        8'h8C,8'h9C,8'hAC,8'hBC: begin d_w16=1; d_is_alu16=1; d_alu16_sub=1; d_alu16_cmp=1; d_acc=R_Y; d_am=grid_am(hn); end // CMPY
        8'h3F: begin d_is_swi = 1'b1; end                             // SWI2
        8'h20: begin d_valid=0; d_am=AM_BAD; end                       // $1020 undefined
        8'h2?: begin d_is_lbr=1; d_brcond=ln; end                     // LBcc ($1021-$102F)
        default: begin d_valid=0; d_am=AM_BAD; end
      endcase
    end else begin
      // ================= page 3 ($11 prefix) =========================
      casez (dec_op)
        8'h83,8'h93,8'hA3,8'hB3: begin d_w16=1; d_is_alu16=1; d_alu16_sub=1; d_alu16_cmp=1; d_acc=R_U; d_am=grid_am(hn); end // CMPU
        8'h8C,8'h9C,8'hAC,8'hBC: begin d_w16=1; d_is_alu16=1; d_alu16_sub=1; d_alu16_cmp=1; d_acc=R_S; d_am=grid_am(hn); end // CMPS
        8'h3F: begin d_is_swi = 1'b1; end                             // SWI3
        default: begin d_valid=0; d_am=AM_BAD; end
      endcase
    end

    if (d_am==AM_BAD) d_valid = 1'b0;
  end

  // =========================================================================
  // ALU
  // =========================================================================
  // Back-stage operand selects read the LATCHED dip_* (decoupled from the
  // front's live decode), so execute uses the in-flight instruction's controls.
  logic [7:0] acc8;
  always_comb begin
    case (dip_acc)
      R_B:     acc8 = B;
      default: acc8 = A;
    endcase
  end

  logic [7:0] alu_a, alu_b, alu_res;
  logic       alu_N, alu_Z, alu_V, alu_C, alu_H;
  // P3.1 (Stage A) "execute-at-fetch": a simple inherent/8-bit-immediate op is
  // completed in the S_FETCH cycle itself (skips S_EXEC, 2 cyc -> 1). When `eaf`
  // is asserted (fetch cycle, eligible op) the ALU runs on the LIVE decode (d_*)
  // and the in-window operand (fb1) instead of the latched dip_*/opnd.
  logic       eaf;
  logic [7:0] eaf_acc8;
  always_comb eaf_acc8 = (d_acc == R_B) ? B : A;
  wire [4:0]  alu_op_eff = eaf ? d_alu_op : dip_alu_op;
  assign alu_a = eaf ? eaf_acc8 : acc8;
  assign alu_b = eaf ? (d_from_acc ? eaf_acc8 : fb1)
                     : (dip_from_acc ? acc8 : opnd[7:0]);

  alu6809 u_alu (
    .op(alu_op_eff), .a(alu_a), .b(alu_b), .cin(CC[CC_C]),
    .result(alu_res), .fN(alu_N), .fZ(alu_Z), .fV(alu_V), .fC(alu_C), .fH(alu_H)
  );

  function automatic logic [4:0] flagmask(input logic [4:0] op);
    case (op)
      ALU_LD, ALU_AND, ALU_OR, ALU_EOR, ALU_BIT, ALU_TST:
                              flagmask = 5'b0_0_1_1_1;
      ALU_ADD, ALU_ADC:       flagmask = 5'b1_1_1_1_1;
      ALU_SUB, ALU_SBC, ALU_CMP, ALU_NEG, ALU_COM, ALU_CLR,
      ALU_ASL, ALU_ROL:       flagmask = 5'b0_1_1_1_1;
      ALU_INC, ALU_DEC:       flagmask = 5'b0_0_1_1_1;
      ALU_LSR, ALU_ASR, ALU_ROR:
                              flagmask = 5'b0_1_0_1_1;
      default:                flagmask = 5'b0_0_0_0_0;
    endcase
  endfunction

  // 16-bit reg read for stores
  logic [15:0] reg16;
  always_comb begin
    case (dip_acc)
      R_X:     reg16 = X;
      R_Y:     reg16 = Y;
      R_U:     reg16 = U;
      R_S:     reg16 = S;
      default: reg16 = {A, B};
    endcase
  end

  function automatic logic brtaken(input logic [3:0] c, input logic [7:0] cc);
    logic n,z,v,cf;
    n=cc[CC_N]; z=cc[CC_Z]; v=cc[CC_V]; cf=cc[CC_C];
    case (c)
      4'h0: brtaken=1'b1;            4'h1: brtaken=1'b0;
      4'h2: brtaken=~(cf|z);         4'h3: brtaken=(cf|z);
      4'h4: brtaken=~cf;             4'h5: brtaken=cf;
      4'h6: brtaken=~z;              4'h7: brtaken=z;
      4'h8: brtaken=~v;              4'h9: brtaken=v;
      4'hA: brtaken=~n;              4'hB: brtaken=n;
      4'hC: brtaken=~(n^v);          4'hD: brtaken=(n^v);
      4'hE: brtaken=~(z|(n^v));      4'hF: brtaken=(z|(n^v));
    endcase
  endfunction

  // TFR/EXG register read by nibble code (8-bit regs return $FF in the high byte)
  function automatic logic [15:0] rd_reg16(input logic [3:0] code);
    case (code)
      4'h0: rd_reg16 = {A, B};
      4'h1: rd_reg16 = X;
      4'h2: rd_reg16 = Y;
      4'h3: rd_reg16 = U;
      4'h4: rd_reg16 = S;
      4'h5: rd_reg16 = PC;
      4'h8: rd_reg16 = {8'hFF, A};
      4'h9: rd_reg16 = {8'hFF, B};
      4'hA: rd_reg16 = {8'hFF, CC};
      4'hB: rd_reg16 = {8'hFF, DP};
      default: rd_reg16 = 16'hFFFF;
    endcase
  endfunction

  // =========================================================================
  // ea_unit + index_writeback
  // =========================================================================
  logic [15:0] eu_ea;
  logic [1:0]  eu_extra;
  logic        eu_indirect, eu_invalid;

  ea_unit u_ea (
    .postbyte(pb), .X(X), .Y(Y), .U(U), .S(S), .PC(PC),
    .A(A), .B(B), .off8(opnd[7:0]), .off16(opnd),
    .ea(eu_ea), .extra_bytes(eu_extra),
    .is_indirect(eu_indirect), .invalid(eu_invalid)
  );

  logic        iwb_en;
  logic [1:0]  iwb_sel;
  logic [15:0] iwb_value;

  index_writeback u_iwb (
    .postbyte(pb), .X(X), .Y(Y), .U(U), .S(S),
    .wb_en(iwb_en), .wb_sel(iwb_sel), .wb_value(iwb_value)
  );

  // ---- B2 stage-2: window-fed EA, to FUSE non-indirect indexed in the fetch
  //   cycle (postbyte = fb1, instead of the registered pb). First increment
  //   handles the pb_extra==0 modes (5-bit / ,R / inc-dec / A,B,D,R).
  logic [15:0] euf_ea;
  logic [1:0]  euf_extra;
  logic        euf_indirect, euf_invalid;
  ea_unit u_ea_f (
    .postbyte(fb1), .X(X), .Y(Y), .U(U), .S(S), .PC(PC),
    .A(A), .B(B), .off8(fb2), .off16({fb2, fb3}),
    .ea(euf_ea), .extra_bytes(euf_extra),
    .is_indirect(euf_indirect), .invalid(euf_invalid)
  );
  logic        iwbf_en;
  logic [1:0]  iwbf_sel;
  logic [15:0] iwbf_value;
  index_writeback u_iwb_f (
    .postbyte(fb1), .X(X), .Y(Y), .U(U), .S(S),
    .wb_en(iwbf_en), .wb_sel(iwbf_sel), .wb_value(iwbf_value)
  );

  // ---- stack pointer select + push-value mux -----------------------
  logic [15:0] sp;
  assign sp = stk_u ? U : S;         // active stack for the current PSH/PUL/IRQ seq

  // a hardware interrupt is serviceable this cycle?
  logic hw_irq;
  assign hw_irq = nmi_pending | (firq & ~CC[CC_F]) | (irq & ~CC[CC_I]);

  // value pushed for the current PSH bit index (16-bit; 8-bit regs in low byte).
  // bit6 pushes the *other* stack pointer (PSHS->U, PSHU->S).
  logic [15:0] psh_val;
  always_comb begin
    case (stkidx)
      4'd7: psh_val = PC;
      4'd6: psh_val = stk_u ? S : U;
      4'd5: psh_val = Y;
      4'd4: psh_val = X;
      4'd3: psh_val = {8'h00, DP};
      4'd2: psh_val = {8'h00, B};
      4'd1: psh_val = {8'h00, A};
      default: psh_val = {8'h00, CC};   // bit0
    endcase
  end

  // postbyte -> extra offset bytes, decoded directly from the byte on `din`
  // (used in S_IDX_PB before `pb` is registered)
  function automatic logic [1:0] pb_extra(input logic [7:0] p);
    if (~p[7]) pb_extra = 2'd0;
    else case (p[3:0])
      4'h8, 4'hC:        pb_extra = 2'd1;
      4'h9, 4'hD, 4'hF:  pb_extra = 2'd2;
      default:           pb_extra = 2'd0;
    endcase
  endfunction

  // =========================================================================
  // Bus output mux
  // =========================================================================
  always_comb begin
    addr = PC; we = 1'b0; dout = wr_data[7:0];
    case (state)
      S_RST_HI:           addr = 16'hFFFE;
      S_RST_LO:           addr = 16'hFFFF;
      S_FETCH, S_FETCH2, S_DECODE, S_DISP,
      S_IMM_A, S_IMM_B,
      S_DIR, S_EXT_A, S_EXT_B, S_REL,
      S_IDX_PB, S_IDX_O8, S_IDX_O16A, S_IDX_O16B, S_IDX_EA,
      S_PSH_PB, S_PSH_T, S_PUL_PB, S_PUL_T, S_BSR,
      S_LREL_A, S_LREL_B, S_LBR, S_SYNC, S_CWAIT:
                          addr = PC;
      S_RD8, S_RD16_A, S_IDX_PA:  addr = ea;
      S_RD16_B, S_IDX_PB2:        addr = ea + 16'd1;
      S_WR8:    begin addr = ea;          we = 1'b1; dout = wr_data[7:0];  end
      S_WR16_A: begin addr = ea;          we = 1'b1; dout = wr_data[15:8]; end
      S_WR16_B: begin addr = ea + 16'd1;  we = 1'b1; dout = wr_data[7:0];  end
      // ---- stack pushes / pulls ----
      S_PSH_LO: begin addr = sp - 16'd1; we = 1'b1; dout = psh_val[7:0];  end
      S_PSH_HI: begin addr = sp - 16'd1; we = 1'b1; dout = psh_val[15:8]; end
      S_PSH_8:  begin addr = sp - 16'd1; we = 1'b1; dout = psh_val[7:0];  end
      S_PUL_8, S_PUL_HI, S_PUL_LO: addr = sp;
      S_JSR_LO: begin addr = S - 16'd1; we = 1'b1; dout = PC[7:0];  end
      S_JSR_HI: begin addr = S - 16'd1; we = 1'b1; dout = PC[15:8]; end
      S_RTS_HI, S_RTS_LO, S_RTI_CC: addr = S;
      S_VEC_HI:                    addr = vec_addr;
      S_VEC_LO:                    addr = vec_addr + 16'd1;
      default: ;
    endcase
  end

  assign trap = (state == S_TRAP);

  // MMR side-channel outputs: a 1-cycle pulse while MMRW sits in S_EXEC.
  // idx = postbyte[3:0] (opnd holds {8'h00, postbyte}); data = D = {A,B} (16-bit page number).
  assign mmr_cmd_we   = (state == S_EXEC) && dip_is_mmrw;
  assign mmr_cmd_idx  = opnd[3:0];
  assign mmr_cmd_data = {A, B};

  // CAS の lock: 1 バイト目の読みから最後の書きまで (失敗なら比較の S_EXEC まで)
  assign lock = dip_is_cas && ((state == S_RD16_A) || (state == S_RD16_B) || (state == S_EXEC) ||
                               (state == S_WR16_A) || (state == S_WR16_B));

  // data-port read strobe: high in every state that reads `din` from the data
  // bus (operand / indirect-pointer / pull / return / vector / reset-vector).
  // Lets a sync memory apply its read-latency stall only on real reads, not on
  // fetch/execute cycles (where addr=PC is don't-care). Unused by async sim mem.
  assign oe = (state == S_RST_HI)  || (state == S_RST_LO)  ||
              (state == S_RD8)     || (state == S_RD16_A)  || (state == S_RD16_B) ||
              (state == S_IDX_PA)  || (state == S_IDX_PB2) ||
              (state == S_PUL_8)   || (state == S_PUL_HI)  || (state == S_PUL_LO) ||
              (state == S_RTS_HI)  || (state == S_RTS_LO)  || (state == S_RTI_CC) ||
              (state == S_VEC_HI)  || (state == S_VEC_LO);

  // =========================================================================
  // Phase 2: instruction prefetch FIFO front-end
  //   The instruction stream is now read from the FIFO byte window (b0..)
  //   instead of the data bus. PC stays the architectural master; the FIFO's
  //   consume point is kept in lock-step by popping exactly as many bytes as
  //   the FSM consumes, and by flushing to the new PC on every redirect.
  // =========================================================================
  logic [7:0] fb0, fb1, fb2, fb3;
  logic [3:0] favail;
  logic [2:0] fpop;
  logic       fflush;
  logic [15:0] fflush_pc;
  logic        fdwr;
  logic [15:0] fdwr_addr;

  fetch_frontend u_ff (
    .clk(clk), .rst(rst),
    .iaddr(iaddr), .idata(idata), .ireq(ireq), .ivalid(ivalid),
    .b0(fb0), .b1(fb1), .b2(fb2), .b3(fb3), .avail(favail),
    .pop(fpop), .flush(fflush), .flush_pc(fflush_pc),
    .dwr(fdwr), .dwr_addr(fdwr_addr)
  );

  // a data store invalidates the FIFO if it lands in the prefetched window
  assign fdwr      = we;
  assign fdwr_addr = addr;

  // ---- B2 fetch plan -------------------------------------------------------
  // At fetch time (decode reflects fb0), decide how many instruction-stream
  // bytes to consume THIS cycle and which fused path to take, so opcode +
  // operand/EA bytes are grabbed together (the FIFO multi-byte win).
  //   f_len: total instruction-stream bytes consumed this fetch (1 if not fused).
  //   linear modes (imm/dir/ext/rel) are fused here; indexed stays multi-cycle.
  logic        d_special;     // ops with their own operand-fetch sequence
  logic        f_isprefix;
  logic [2:0]  f_len;
  logic        f_fused_imm, f_fused_dir, f_fused_ext, f_fused_rel;
  logic        f_idx;         // this fetch is an indexed op (need postbyte to plan)
  logic        f_fused_idx;   // B2 stage-2: fuse this indexed op in the fetch cycle
  always_comb begin
    d_special  = d_is_psh | d_is_pul | d_is_rts | d_is_bsr | d_is_swi |
                 d_is_sync | d_is_rti | d_is_lbr | d_is_lbsr;
    f_isprefix = (fb0 == 8'h10) || (fb0 == 8'h11);
    f_fused_imm = 1'b0; f_fused_dir = 1'b0; f_fused_ext = 1'b0; f_fused_rel = 1'b0;
    f_idx = 1'b0; f_fused_idx = 1'b0;
    f_len = 3'd1;
    if (!f_isprefix && d_valid && !d_special) begin
      case (d_am)
        AM_IMM: begin f_fused_imm = 1'b1; f_len = d_w16 ? 3'd3 : 3'd2; end
        AM_DIR: begin f_fused_dir = 1'b1; f_len = 3'd2; end
        AM_EXT: begin f_fused_ext = 1'b1; f_len = 3'd3; end
        AM_REL: begin f_fused_rel = 1'b1; f_len = 3'd2; end
        AM_IDX: begin
          f_idx = 1'b1;
          // First increment: fuse only the pb_extra==0 (no offset byte),
          // non-indirect, non-JMP modes. EA from the window-fed u_ea_f (fb1).
          // (offset / PCR / indirect modes still take the S_IDX_* path.)
          if (euf_extra == 2'd0 && !euf_indirect && !euf_invalid && !d_is_jmp) begin
            f_fused_idx = 1'b1; f_len = 3'd2;   // opcode + postbyte
          end
        end
        default: ; // AM_INH -> opcode only (f_len=1)
      endcase
    end
  end

  // ---- P3.1 Stage A: execute-at-fetch eligibility -------------------------
  // True in a fresh-opcode fetch cycle when the op completes with at most an
  // accumulator/CC writeback and NO memory access, NO redirect, NO special
  // sequence -> we run the ALU live and write back here, skipping S_EXEC.
  //   covered: inherent unary on A/B (NEG..CLR,TST), NOP, and 8-bit immediate
  //            ALU / load / compare (LDA#, ADDA#, CMPA#, ...).
  //   excluded: 16-bit, alu16, mul/sex/abx, tfr/exg, cc, cwai, branches, jmp,
  //             jsr, lea, stores, prefixes, anything d_special.
  always_comb begin
    eaf = 1'b0;
    if ((state == S_FETCH && !hw_irq) || state == S_FETCH2) begin
      if (d_valid && !f_isprefix && !d_special
          && !d_is_jmp && !d_is_jsr && !d_is_lea && !d_is_branch
          && !d_is_mul && !d_is_sex && !d_is_abx && !d_is_daa && !d_is_nop && !d_is_tfr && !d_is_exg && !d_is_mmrw
          && !d_is_cc && !d_is_cwai && !d_is_alu16 && !d_w16
          && !d_writes_mem && !d_is_store
          && (d_am == AM_INH || d_am == AM_IMM))
        eaf = 1'b1;
    end
  end

  // ---- front-end consume / stall ------------------------------------------
  // is_ifetch: this state consumes instruction-stream bytes from the FIFO.
  // ineed: how many bytes it needs this cycle.
  logic       is_ifetch;
  logic [2:0] ineed;          // bytes needed to PROCEED (stall threshold)
  logic [2:0] iconsume;       // bytes actually popped this cycle (= PC advance)
  logic       istall;
  always_comb begin
    is_ifetch = 1'b0;
    ineed     = 3'd0;
    iconsume  = 3'd0;
    case (state)
      // fetch: an indexed op must see the postbyte (>=2) to plan, but then
      // consumes f_len (2 if fused, 1 if it falls to the S_IDX_* path).
      S_FETCH:  begin is_ifetch = ~hw_irq; ineed = f_idx ? 3'd2 : f_len; iconsume = f_len; end
      S_FETCH2: begin is_ifetch = 1'b1;    ineed = f_idx ? 3'd2 : f_len; iconsume = f_len; end
      S_IMM_A, S_IMM_B,
      S_DIR, S_EXT_A, S_EXT_B,
      S_IDX_PB, S_IDX_O8, S_IDX_O16A, S_IDX_O16B,
      S_REL, S_LREL_A, S_LREL_B, S_BSR,
      S_PSH_PB, S_PUL_PB:
                begin is_ifetch = 1'b1; ineed = 3'd1; iconsume = 3'd1; end
      default: ;
    endcase
  end
  // stall an instruction-fetch state until the FIFO has the bytes
  assign istall = is_ifetch && (favail < {1'b0, ineed});
  // pop exactly what we consume this cycle (0 while stalled / non-fetch)
  assign fpop   = istall ? 3'd0 : (is_ifetch ? iconsume : 3'd0);

  // ---- redirect / flush ----------------------------------------------------
  // Assert flush (with the new PC) in every cycle the FSM loads PC with a
  // discontinuous value, so the FIFO refills from there (zero-bubble).
  logic [15:0] rb;     // relative-branch base = PC+1
  always_comb begin
    fflush    = 1'b0;
    fflush_pc = 16'h0000;
    rb        = PC + 16'd1;
    case (state)
      S_RST_LO: begin fflush = 1'b1; fflush_pc = {PC[15:8], din}; end
      // B2: fused linear-mode redirects taken in the fetch cycle itself
      S_FETCH, S_FETCH2: if (!(state == S_FETCH && hw_irq)) begin
        if      (f_fused_rel && brtaken(d_brcond, CC))
          begin fflush = 1'b1; fflush_pc = PC + {13'b0, f_len} + {{8{fb1[7]}}, fb1}; end
        else if (f_fused_dir && d_is_jmp)
          begin fflush = 1'b1; fflush_pc = {DP, fb1}; end
        else if (f_fused_ext && d_is_jmp)
          begin fflush = 1'b1; fflush_pc = {fb1, fb2}; end
      end
      S_DIR:    if (d_is_jmp) begin fflush = 1'b1; fflush_pc = {DP, fb0}; end
      S_EXT_B:  if (d_is_jmp) begin fflush = 1'b1; fflush_pc = {ea[15:8], fb0}; end
      S_IDX_EA: if (d_is_jmp && !eu_indirect && !eu_invalid)
                  begin fflush = 1'b1; fflush_pc = eu_ea; end
      S_IDX_PB2:if (d_is_jmp) begin fflush = 1'b1; fflush_pc = {ptr_hi, din}; end
      S_REL:    if (brtaken(d_brcond, CC))
                  begin fflush = 1'b1; fflush_pc = rb + {{8{fb0[7]}}, fb0}; end
      S_LBR:    if (d_is_lbr && brtaken(d_brcond, CC))
                  begin fflush = 1'b1; fflush_pc = PC + opnd; end
      S_JSR_HI: begin fflush = 1'b1; fflush_pc = ea; end
      S_RTS_LO: begin fflush = 1'b1; fflush_pc = {ptr_hi, din}; end
      S_VEC_LO: begin fflush = 1'b1; fflush_pc = {ptr_hi, din}; end
      S_PUL_LO: if (stkidx == 4'd7) begin fflush = 1'b1; fflush_pc = {ptr_hi, din}; end
      S_EXEC:   if (d_is_tfr || d_is_exg) begin
                  if (opnd[3:0] == 4'h5)                  // dst = PC
                    begin fflush = 1'b1; fflush_pc = rd_reg16(opnd[7:4]); end
                  else if (d_is_exg && opnd[7:4] == 4'h5) // EXG src = PC
                    begin fflush = 1'b1; fflush_pc = rd_reg16(opnd[3:0]); end
                end
      default: ;
    endcase
    // never flush off a byte we haven't actually consumed yet
    if (istall) fflush = 1'b0;
  end

  // =========================================================================
  // Sequential FSM
  // =========================================================================
  // Fused post-EA dispatch: runs in the same cycle the EA is resolved.
  // d_is_lea only fires for indexed ops, so this is safe for all addressing modes.
  task automatic DISPATCH(input logic [15:0] e);
    if (d_is_lea) begin
      case (d_acc)
        R_X: X <= e;  R_Y: Y <= e;  R_U: U <= e;  R_S: S <= e;
        default: ;
      endcase
      if (d_lea_z) CC[CC_Z] <= (e == 16'h0000);
      state <= S_FETCH;
    end else if (d_is_jmp) begin
      PC <= e; state <= S_FETCH;
    end else if (d_is_jsr) begin
      ea <= e; state <= S_JSR_LO;
    end else if (d_is_store) begin
      ea <= e; state <= S_EXEC;
    end else if (d_w16) begin
      ea <= e; state <= S_RD16_A;
    end else begin
      ea <= e; state <= S_RD8;
    end
  endtask

  // Decode the just-fetched opcode and consume its operand bytes in the SAME
  // cycle (B1: no separate S_DECODE; B2: linear modes imm/dir/ext/rel grab their
  // operand bytes from the FIFO window fb1..fb2 here, advancing PC by f_len).
  // Decode signals reflect the opcode on `fb0` via the dec_op/dec_page mux.
  // latch this instruction's decode controls into the DIP for the back stage
  task automatic LATCH_DIP;
    dip_alu_op    <= d_alu_op;   dip_acc       <= d_acc;
    dip_w16       <= d_w16;      dip_from_acc  <= d_from_acc;
    dip_is_load   <= d_is_load;  dip_is_store  <= d_is_store;
    dip_is_alu16  <= d_is_alu16; dip_alu16_sub <= d_alu16_sub; dip_alu16_cmp <= d_alu16_cmp;
    dip_is_mul    <= d_is_mul;   dip_is_sex    <= d_is_sex;    dip_is_abx    <= d_is_abx;
    dip_is_tfr    <= d_is_tfr;   dip_is_exg    <= d_is_exg;
    dip_is_mmrw   <= d_is_mmrw;
    dip_is_cas    <= d_is_cas;   dip_is_daa    <= d_is_daa;    dip_is_nop    <= d_is_nop;
    dip_is_cc     <= d_is_cc;    dip_cc_and    <= d_cc_and;    dip_is_cwai   <= d_is_cwai;
    dip_writes_reg<= d_writes_reg; dip_writes_mem<= d_writes_mem; dip_no_wb   <= d_no_wb;
  endtask

  // P3.1 Stage A: complete a simple op in the fetch cycle (eaf path).
  // Mirrors the S_EXEC final-else (ALU writeback + flags) but on live decode.
  task automatic EXEC_AT_FETCH;
    page <= 2'd1;
    PC   <= PC + {13'b0, f_len};
    fm = flagmask(d_alu_op);
    if (fm[0]) CC[CC_N] <= alu_N;
    if (fm[1]) CC[CC_Z] <= alu_Z;
    if (fm[2]) CC[CC_V] <= alu_V;
    if (fm[3]) CC[CC_C] <= alu_C;
    if (fm[4]) CC[CC_H] <= alu_H;
    if (d_writes_reg) begin
      if (d_acc == R_B) B <= alu_res; else A <= alu_res;
    end
    state <= S_FETCH;
  endtask

  task automatic FUSED_FETCH;
    ir <= fb0;
    LATCH_DIP();                            // capture decode for the back stage
    PC <= PC + {13'b0, f_len};              // default: opcode (+fused operand)
    if (!d_valid)      state <= S_TRAP;
    else if (d_is_psh) state <= S_PSH_PB;
    else if (d_is_pul) state <= S_PUL_PB;
    else if (d_is_rts) state <= S_RTS_HI;
    else if (d_is_bsr) state <= S_BSR;
    else if (d_is_lbr || d_is_lbsr) state <= S_LREL_A;
    else if (d_is_sync) state <= S_SYNC;
    else if (d_is_rti)  state <= S_RTI_CC;
    else if (d_is_swi) begin
      // software interrupt: stack entire state, fetch vector (PC = return)
      svc <= 1'b1; stk_u <= 1'b0; stkidx <= 4'd7;
      stkmask <= 8'hFF; CC[CC_E] <= 1'b1;
      case (dec_page)
        2'd2:    begin vec_addr <= 16'hFFF4; set_i <= 1'b0; set_f <= 1'b0; end // SWI2
        2'd3:    begin vec_addr <= 16'hFFF2; set_i <= 1'b0; set_f <= 1'b0; end // SWI3
        default: begin vec_addr <= 16'hFFFA; set_i <= 1'b1; set_f <= 1'b1; end // SWI
      endcase
      state <= S_PSH_T;
    end
    else case (d_am)
      AM_INH: state <= S_EXEC;
      // B2 stage-2: fuse non-indirect, pb_extra==0 indexed in this cycle.
      //   EA from the window-fed u_ea_f; apply the auto inc/dec writeback (same
      //   order as S_IDX_EA: iwb first, DISPATCH may override for LEA), then
      //   DISPATCH. PC already advanced by f_len(=2). Else take the S_IDX_* path.
      AM_IDX: if (f_fused_idx) begin
        if (iwbf_en) case (iwbf_sel)
          2'b00: X <= iwbf_value;  2'b01: Y <= iwbf_value;
          2'b10: U <= iwbf_value;  default: S <= iwbf_value;
        endcase
        DISPATCH(euf_ea);
      end else state <= S_IDX_PB;                       // offset/PCR/indirect/JMP
      // ---- B2 fused linear modes (operand grabbed from fb1..fb2) ----
      AM_IMM: begin
        opnd <= d_w16 ? {fb1, fb2} : {8'h00, fb1};
        state <= S_EXEC;
      end
      AM_DIR: DISPATCH({DP, fb1});                       // ea = DP:dd
      AM_EXT: DISPATCH({fb1, fb2});                      // ea = hi:lo
      AM_REL: PC <= brtaken(d_brcond, CC)               // override default PC
                      ? (PC + {13'b0, f_len} + {{8{fb1[7]}}, fb1})
                      : (PC + {13'b0, f_len});
      default: state <= S_TRAP;
    endcase
  endtask

  logic [15:0] rel_base;
  logic [4:0]  fm;
  // temporaries (combinational temps used inside the clocked block)
  logic [15:0] a16, b16, res16, mulp;
  logic [16:0] sum17;
  logic [7:0]  daa_cf;         // DAA correction factor
  logic        daa_c;          // DAA carry out
  logic [8:0]  daa_res;        // DAA result (9 bits)
  logic        v16;
  logic [3:0]  sc, dc;
  logic [15:0] sval, dval;
  logic [15:0] eac;            // combinational EA for fused dispatch

  always_ff @(posedge clk) begin
    if (rst) begin
      state <= S_RST_HI;
      A<=0; B<=0; X<=0; Y<=0; U<=0; S<=0; PC<=0;
      DP<=0; CC<=8'h50;
      ir<=0; pb<=0; ea<=0; opnd<=0; wr_data<=0; ptr_hi<=0;
      stkmask<=0; stkidx<=0; page<=2'd1; stk_u<=0;
      dip_alu_op<=0; dip_acc<=0; dip_w16<=0; dip_from_acc<=0;
      dip_is_load<=0; dip_is_store<=0; dip_is_alu16<=0; dip_alu16_sub<=0; dip_alu16_cmp<=0;
      dip_is_mul<=0; dip_is_sex<=0; dip_is_abx<=0; dip_is_tfr<=0; dip_is_exg<=0;
      dip_is_cc<=0; dip_cc_and<=0; dip_is_cwai<=0; dip_is_mmrw<=0; dip_is_cas<=0; dip_is_daa<=0; dip_is_nop<=0;
      dip_writes_reg<=0; dip_writes_mem<=0; dip_no_wb<=0;
      nmi_prev<=0; nmi_pending<=0; svc<=0; cwai<=0; vec_addr<=0; set_i<=0; set_f<=0;
    end else if (ready) begin
      // NMI edge detect (every active cycle, even while fetch-stalled)
      nmi_prev <= nmi;
      if (nmi & ~nmi_prev) nmi_pending <= 1'b1;

      // hold the FSM while an instruction-fetch state waits on the FIFO
      if (!istall)
      case (state)
        S_RST_HI: begin PC[15:8] <= din; state <= S_RST_LO; end
        S_RST_LO: begin PC[7:0]  <= din; state <= S_FETCH;  end

        // fresh opcode fetch: service pending interrupt, else reset page +
        // detect $10/$11 prefixes
        S_FETCH: begin
          if (hw_irq) begin
            // start interrupt entry (PC untouched = return address)
            svc <= 1'b1; stk_u <= 1'b0; stkidx <= 4'd7;
            if (nmi_pending) begin
              vec_addr <= 16'hFFFC; stkmask <= 8'hFF; CC[CC_E] <= 1'b1;
              set_i <= 1'b1; set_f <= 1'b1; nmi_pending <= 1'b0;
            end else if (firq & ~CC[CC_F]) begin
              vec_addr <= 16'hFFF6; stkmask <= 8'h81; CC[CC_E] <= 1'b0;  // fast: PC+CC only
              set_i <= 1'b1; set_f <= 1'b1;
            end else begin                                               // IRQ
              vec_addr <= 16'hFFF8; stkmask <= 8'hFF; CC[CC_E] <= 1'b1;
              set_i <= 1'b1; set_f <= 1'b0;
            end
            state <= S_PSH_T;
          end else if (fb0 == 8'h10) begin
            page <= 2'd2; PC <= PC + 16'd1; state <= S_FETCH2;
          end else if (fb0 == 8'h11) begin
            page <= 2'd3; PC <= PC + 16'd1; state <= S_FETCH2;
          end else if (eaf) begin
            EXEC_AT_FETCH();                     // P3.1: 1-cycle simple op
          end else begin
            page <= 2'd1; FUSED_FETCH();        // B1+B2: decode+operand now
          end
        end
        // opcode byte after a prefix (page already set; do not reset)
        S_FETCH2: begin
          if      (fb0 == 8'h10) begin page <= 2'd2; PC <= PC + 16'd1; state <= S_FETCH2; end
          else if (fb0 == 8'h11) begin page <= 2'd3; PC <= PC + 16'd1; state <= S_FETCH2; end
          else if (eaf) EXEC_AT_FETCH();         // P3.1: 1-cycle simple op
          else    FUSED_FETCH();                 // B1+B2: decode+operand now
        end

        // -------- immediate ----------------------------------------------
        S_IMM_A: begin
          PC <= PC + 16'd1;
          if (d_w16) begin opnd[15:8] <= fb0; state <= S_IMM_B; end
          else       begin opnd[7:0]  <= fb0; opnd[15:8] <= 8'h00; state <= S_EXEC; end
        end
        S_IMM_B: begin opnd[7:0] <= fb0; PC <= PC + 16'd1; state <= S_EXEC; end

        // -------- direct / extended --------------------------------------
        // EA resolved -> dispatch in the same cycle (no separate S_DISP).
        // `eac` is the just-computed effective address.
        S_DIR: begin
          PC <= PC + 16'd1; eac = {DP, fb0};
          DISPATCH(eac);
        end
        S_EXT_A: begin ea[15:8] <= fb0; PC <= PC + 16'd1; state <= S_EXT_B; end
        S_EXT_B: begin
          PC <= PC + 16'd1; eac = {ea[15:8], fb0};
          DISPATCH(eac);
        end

        // -------- indexed (postbyte) -------------------------------------
        S_IDX_PB: begin
          pb <= fb0; PC <= PC + 16'd1;
          case (pb_extra(fb0))
            2'd1:    state <= S_IDX_O8;
            2'd2:    state <= S_IDX_O16A;
            default: state <= S_IDX_EA;
          endcase
        end
        S_IDX_O8:   begin opnd[7:0]  <= fb0; PC <= PC + 16'd1; state <= S_IDX_EA;  end
        S_IDX_O16A: begin opnd[15:8] <= fb0; PC <= PC + 16'd1; state <= S_IDX_O16B; end
        S_IDX_O16B: begin opnd[7:0]  <= fb0; PC <= PC + 16'd1; state <= S_IDX_EA;  end
        S_IDX_EA: begin
          if (eu_invalid) state <= S_TRAP;
          else begin
            if (iwb_en) begin                       // auto inc/dec write-back
              case (iwb_sel)
                2'b00: X <= iwb_value;
                2'b01: Y <= iwb_value;
                2'b10: U <= iwb_value;
                default: S <= iwb_value;
              endcase
            end
            if (eu_indirect) begin ea <= eu_ea; state <= S_IDX_PA; end
            else begin eac = eu_ea; DISPATCH(eac); end
          end
        end
        S_IDX_PA:  begin ptr_hi <= din; state <= S_IDX_PB2; end
        S_IDX_PB2: begin eac = {ptr_hi, din}; DISPATCH(eac); end

        // -------- memory operand reads -----------------------------------
        // P3.1 Stage B "execute-at-read": a pure LOAD's execute is just
        // din->register + N/Z/V (no ALU), so do it in the read cycle and skip
        // S_EXEC. ALU-mem ops / RMW / compares / 16-bit-ALU still go to S_EXEC.
        S_RD8: begin
          if (dip_is_load && !dip_w16) begin            // LDA/LDB <mem>
            if (dip_acc == R_B) B <= din; else A <= din;
            CC[CC_N] <= din[7];
            CC[CC_Z] <= (din == 8'h00);
            CC[CC_V] <= 1'b0;
            state <= S_FETCH;
          end else begin
            opnd[7:0] <= din; opnd[15:8] <= 8'h00; state <= S_EXEC;
          end
        end
        S_RD16_A: begin opnd[15:8] <= din; state <= S_RD16_B; end
        S_RD16_B: begin
          if (dip_is_load) begin                        // LDX/LDD/LDU/LDY/LDS <mem>
            case (dip_acc)
              R_X: X <= {opnd[15:8], din};
              R_Y: Y <= {opnd[15:8], din};
              R_U: U <= {opnd[15:8], din};
              R_S: S <= {opnd[15:8], din};
              default: {A,B} <= {opnd[15:8], din};
            endcase
            CC[CC_N] <= opnd[15];
            CC[CC_Z] <= ({opnd[15:8], din} == 16'h0000);
            CC[CC_V] <= 1'b0;
            state <= S_FETCH;
          end else begin
            opnd[7:0] <= din; state <= S_EXEC;
          end
        end

        // -------- execute ------------------------------------------------
        S_EXEC: begin
          // ---- CWAI #imm -----------------------------------------
          if (dip_is_cwai) begin
            CC <= (CC & opnd[7:0]) | (8'h01 << CC_E);   // clear masks per imm, set E
            stkmask <= 8'hFF; stkidx <= 4'd7; stk_u <= 1'b0;
            svc <= 1'b0; cwai <= 1'b1;
            state <= S_PSH_T;                           // push entire frame, then wait
          end
          // ---- 16-bit ALU (ADDD/SUBD/CMPX) -----------------------
          else if (dip_is_alu16) begin
            case (dip_acc)
              R_X: a16 = X;  R_Y: a16 = Y;  R_U: a16 = U;  R_S: a16 = S;
              default: a16 = {A,B};   // R_D
            endcase
            b16 = opnd;
            if (dip_alu16_sub) begin
              sum17 = {1'b0,a16} - {1'b0,b16};
              v16   = (a16[15]^b16[15]) & (sum17[15]^a16[15]);
            end else begin
              sum17 = {1'b0,a16} + {1'b0,b16};
              v16   = (~(a16[15]^b16[15])) & (sum17[15]^a16[15]);
            end
            res16 = sum17[15:0];
            CC[CC_N] <= res16[15];
            CC[CC_Z] <= (res16 == 16'h0000);
            CC[CC_V] <= v16;
            CC[CC_C] <= sum17[16];
            if (!dip_alu16_cmp) begin
              if (dip_acc==R_X) X <= res16; else {A,B} <= res16;
            end
            state <= S_FETCH;
          end
          // ---- MUL / SEX / ABX -----------------------------------
          else if (dip_is_mul) begin
            mulp = {8'h00,A} * {8'h00,B};
            {A,B}  <= mulp;
            CC[CC_Z] <= (mulp == 16'h0000);
            CC[CC_C] <= mulp[7];
            state <= S_FETCH;
          end
          else if (dip_is_sex) begin
            A <= {8{B[7]}};
            CC[CC_N] <= B[7];
            CC[CC_Z] <= (B == 8'h00);
            state <= S_FETCH;
          end
          else if (dip_is_abx) begin
            X <= X + {8'h00, B};
            state <= S_FETCH;
          end
          // ---- TFR / EXG -----------------------------------------
          else if (dip_is_tfr || dip_is_exg) begin
            sc = opnd[7:4]; dc = opnd[3:0];
            sval = rd_reg16(sc); dval = rd_reg16(dc);
            case (dc)                                   // dst <= src
              4'h0: {A,B}<=sval; 4'h1: X<=sval; 4'h2: Y<=sval; 4'h3: U<=sval;
              4'h4: S<=sval; 4'h5: PC<=sval; 4'h8: A<=sval[7:0]; 4'h9: B<=sval[7:0];
              4'hA: CC<=sval[7:0]; 4'hB: DP<=sval[7:0]; default: ;
            endcase
            if (dip_is_exg) begin
              case (sc)                                 // src <= dst (exchange)
                4'h0: {A,B}<=dval; 4'h1: X<=dval; 4'h2: Y<=dval; 4'h3: U<=dval;
                4'h4: S<=dval; 4'h5: PC<=dval; 4'h8: A<=dval[7:0]; 4'h9: B<=dval[7:0];
                4'hA: CC<=dval[7:0]; 4'hB: DP<=dval[7:0]; default: ;
              endcase
            end
            state <= S_FETCH;
          end
          else if (dip_is_cc) begin
            CC <= dip_cc_and ? (CC & opnd[7:0]) : (CC | opnd[7:0]);
            state <= S_FETCH;
          end
          // ---- MMRW: write MMR map entry via side channel (driven comb. below)
          else if (dip_is_mmrw) begin
            state <= S_FETCH;
          end
          else if (dip_is_nop) state <= S_FETCH;
          else if (dip_is_daa) begin
            daa_cf = 8'h00;
            daa_c  = CC[CC_C];
            if (CC[CC_H] || (A[3:0] > 4'h9))
              daa_cf[3:0] = 4'h6;
            if (CC[CC_C] || (A[7:4] > 4'h9) || ((A[7:4] > 4'h8) && (A[3:0] > 4'h9))) begin
              daa_cf[7:4] = 4'h6;
              daa_c = 1'b1;
            end
            daa_res = {1'b0, A} + {1'b0, daa_cf};
            A <= daa_res[7:0];
            CC[CC_N] <= daa_res[7];
            CC[CC_Z] <= (daa_res[7:0] == 8'h00);
            CC[CC_V] <= 1'b0;
            CC[CC_C] <= daa_c;
            state <= S_FETCH;
          end
          // ---- CAS: [ea] (opnd) と D を比べる。一致なら Y を書く、違えば D に今の値
          else if (dip_is_cas) begin
            a16   = {A,B};
            b16   = opnd;
            sum17 = {1'b0,a16} - {1'b0,b16};
            v16   = (a16[15]^b16[15]) & (sum17[15]^a16[15]);
            CC[CC_N] <= sum17[15];
            CC[CC_Z] <= (sum17[15:0] == 16'h0000);
            CC[CC_V] <= v16;
            CC[CC_C] <= sum17[16];
            if (sum17[15:0] == 16'h0000) begin
              wr_data <= Y;
              state   <= S_WR16_A;
            end else begin
              {A,B} <= opnd;
              state <= S_FETCH;
            end
          end
          else if (dip_w16 && dip_is_load) begin
            case (dip_acc)
              R_X: X <= opnd;
              R_Y: Y <= opnd;
              R_U: U <= opnd;
              R_S: S <= opnd;
              default: {A,B} <= opnd;
            endcase
            CC[CC_N] <= opnd[15];
            CC[CC_Z] <= (opnd == 16'h0000);
            CC[CC_V] <= 1'b0;
            state <= S_FETCH;
          end
          else if (dip_w16 && dip_is_store) begin
            wr_data <= reg16;
            CC[CC_N] <= reg16[15];
            CC[CC_Z] <= (reg16 == 16'h0000);
            CC[CC_V] <= 1'b0;
            state <= S_WR16_A;
          end
          else if (dip_is_store) begin
            wr_data[7:0] <= acc8;
            CC[CC_N] <= acc8[7];
            CC[CC_Z] <= (acc8 == 8'h00);
            CC[CC_V] <= 1'b0;
            state <= S_WR8;
          end
          else begin
            fm = flagmask(dip_alu_op);
            if (fm[0]) CC[CC_N] <= alu_N;
            if (fm[1]) CC[CC_Z] <= alu_Z;
            if (fm[2]) CC[CC_V] <= alu_V;
            if (fm[3]) CC[CC_C] <= alu_C;
            if (fm[4]) CC[CC_H] <= alu_H;
            if (dip_writes_reg) begin
              if (dip_acc==R_B) B <= alu_res; else A <= alu_res;
            end
            if (dip_writes_mem) begin
              wr_data[7:0] <= alu_res; state <= S_WR8;
            end else begin
              state <= S_FETCH;
            end
          end
        end

        // -------- memory writes ------------------------------------------
        S_WR8:    state <= S_FETCH;
        S_WR16_A: state <= S_WR16_B;
        S_WR16_B: state <= S_FETCH;

        // -------- relative branch ----------------------------------------
        S_REL: begin
          rel_base = PC + 16'd1;
          PC <= brtaken(d_brcond, CC) ? (rel_base + {{8{fb0[7]}}, fb0}) : rel_base;
          state <= S_FETCH;
        end

        // -------- PUSH (PSHS/PSHU) ---------------------------------
        S_PSH_PB: begin stkmask <= fb0; PC <= PC + 16'd1; stkidx <= 4'd7; stk_u <= d_stack_u; state <= S_PSH_T; end
        S_PSH_T: begin
          if (stkidx[3]) begin                                  // wrapped past bit 0
            if (svc) begin                                      // interrupt: set masks, fetch vector
              if (set_i) CC[CC_I] <= 1'b1;
              if (set_f) CC[CC_F] <= 1'b1;
              state <= S_VEC_HI;
            end else if (cwai) state <= S_CWAIT;                 // CWAI: wait for interrupt
            else state <= S_FETCH;
          end
          else if (!stkmask[stkidx[2:0]])   stkidx <= stkidx - 4'd1;
          else if (stkidx >= 4'd4)          state <= S_PSH_LO;  // 16-bit reg
          else                              state <= S_PSH_8;   // 8-bit reg
        end
        S_PSH_LO: begin
          if (stk_u) U <= U - 16'd1; else S <= S - 16'd1;
          state <= S_PSH_HI;
        end
        S_PSH_HI: begin
          if (stk_u) U <= U - 16'd1; else S <= S - 16'd1;
          stkidx <= stkidx - 4'd1; state <= S_PSH_T;
        end
        S_PSH_8: begin
          if (stk_u) U <= U - 16'd1; else S <= S - 16'd1;
          stkidx <= stkidx - 4'd1; state <= S_PSH_T;
        end

        // -------- PULL (PULS/PULU) ---------------------------------
        S_PUL_PB: begin stkmask <= fb0; PC <= PC + 16'd1; stkidx <= 4'd0; stk_u <= d_stack_u; state <= S_PUL_T; end
        S_PUL_T: begin
          if (stkidx == 4'd8)               state <= S_FETCH;
          else if (!stkmask[stkidx[2:0]])   stkidx <= stkidx + 4'd1;
          else if (stkidx >= 4'd4)          state <= S_PUL_HI;  // 16-bit reg
          else                              state <= S_PUL_8;   // 8-bit reg
        end
        S_PUL_8: begin
          case (stkidx)
            4'd0: CC <= din;
            4'd1: A  <= din;
            4'd2: B  <= din;
            default: DP <= din;   // 3
          endcase
          if (stk_u) U <= U + 16'd1; else S <= S + 16'd1;
          stkidx <= stkidx + 4'd1; state <= S_PUL_T;
        end
        S_PUL_HI: begin
          ptr_hi <= din;
          if (stk_u) U <= U + 16'd1; else S <= S + 16'd1;
          state <= S_PUL_LO;
        end
        S_PUL_LO: begin
          case (stkidx)
            4'd4: X <= {ptr_hi, din};
            4'd5: Y <= {ptr_hi, din};
            4'd6: if (stk_u) S <= {ptr_hi, din}; else U <= {ptr_hi, din};
            default: PC <= {ptr_hi, din};   // 7
          endcase
          if (stk_u) U <= U + 16'd1; else S <= S + 16'd1;
          stkidx <= stkidx + 4'd1; state <= S_PUL_T;
        end

        // -------- JSR / BSR / RTS ----------------------------------
        S_BSR: begin
          ea <= (PC + 16'd1) + {{8{fb0[7]}}, fb0};   // branch target
          PC <= PC + 16'd1;                          // return address
          state <= S_JSR_LO;
        end
        S_JSR_LO: begin S <= S - 16'd1; state <= S_JSR_HI; end
        S_JSR_HI: begin S <= S - 16'd1; PC <= ea; state <= S_FETCH; end
        S_RTS_HI: begin ptr_hi <= din; S <= S + 16'd1; state <= S_RTS_LO; end
        S_RTS_LO: begin PC <= {ptr_hi, din}; S <= S + 16'd1; state <= S_FETCH; end

        // -------- long (16-bit) relative branches ------------------
        S_LREL_A: begin opnd[15:8] <= fb0; PC <= PC + 16'd1; state <= S_LREL_B; end
        S_LREL_B: begin opnd[7:0]  <= fb0; PC <= PC + 16'd1; state <= S_LBR;    end
        S_LBR: begin
          // PC now points just past the 16-bit offset (= return / branch base)
          if (d_is_lbsr) begin
            ea <= PC + opnd; state <= S_JSR_LO;        // push PC, then PC<=ea
          end else begin
            if (brtaken(d_brcond, CC)) PC <= PC + opnd;
            state <= S_FETCH;
          end
        end

        // -------- interrupt vector fetch ---------------------------
        S_VEC_HI: begin ptr_hi <= din; state <= S_VEC_LO; end
        S_VEC_LO: begin PC <= {ptr_hi, din}; svc <= 1'b0; state <= S_FETCH; end

        // -------- SYNC — wait for any interrupt line ----------------
        // then resume; S_FETCH services it if unmasked, else runs next insn
        S_SYNC: if (irq | firq | nmi | nmi_pending) state <= S_FETCH;

        // -------- CWAI wait (frame already stacked) ----------------
        S_CWAIT: begin
          if (hw_irq) begin
            cwai <= 1'b0;
            if (nmi_pending) begin
              vec_addr <= 16'hFFFC; CC[CC_I] <= 1'b1; CC[CC_F] <= 1'b1; nmi_pending <= 1'b0;
            end else if (firq & ~CC[CC_F]) begin
              vec_addr <= 16'hFFF6; CC[CC_I] <= 1'b1; CC[CC_F] <= 1'b1;
            end else begin
              vec_addr <= 16'hFFF8; CC[CC_I] <= 1'b1;            // IRQ: set I only
            end
            state <= S_VEC_HI;
          end
        end

        // -------- RTI ----------------------------------------------
        // pull CC, then pull the rest (entire frame if CC.E, else just PC)
        S_RTI_CC: begin
          CC      <= din;
          S       <= S + 16'd1;
          stk_u   <= 1'b0;
          stkmask <= din[CC_E] ? 8'hFE : 8'h80;
          stkidx  <= 4'd1;          // bit0 (CC) already pulled
          state   <= S_PUL_T;
        end

        S_TRAP:  state <= S_TRAP;
        default: state <= S_TRAP;
      endcase
    end
  end

endmodule
