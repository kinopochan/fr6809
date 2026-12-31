#!/usr/bin/env python3
"""asm6809.py - a small two-pass assembler for the 6809 (plus MMRW and CAS)

  python3 asm6809.py prog.asm -o prog.bin     raw bytes, from the lowest address used
  python3 asm6809.py prog.asm -o prog.hex     for $readmemh, with @address lines

A label starts in column 1 (a colon is optional); ';' starts a comment.
Directives: ORG, EQU, FCB, FDB, FCC "text", RMB. Numbers: 10, $0A, %1010, 'A. Expressions: + and - only.
'<expr' forces direct addressing, '>expr' extended. Labels are extended, small plain numbers direct.
MMRW n     page n <- D        CAS <indexed>     compare and swap
"""
import sys, re, argparse

# per-mnemonic opcode by mode: INH, IMM, DIR, EXT, REL
OPC = {
    'NOP':  {'INH':0x12},
    'JMP':  {'DIR':0x0E,'EXT':0x7E},
    'ANDCC':{'IMM':0x1C},  'ORCC':{'IMM':0x1A},
    # 8-bit accumulator ops (A then B)
    'SUBA':{'IMM':0x80,'DIR':0x90,'EXT':0xB0}, 'SUBB':{'IMM':0xC0,'DIR':0xD0,'EXT':0xF0},
    'CMPA':{'IMM':0x81,'DIR':0x91,'EXT':0xB1}, 'CMPB':{'IMM':0xC1,'DIR':0xD1,'EXT':0xF1},
    'SBCA':{'IMM':0x82,'DIR':0x92,'EXT':0xB2}, 'SBCB':{'IMM':0xC2,'DIR':0xD2,'EXT':0xF2},
    'ANDA':{'IMM':0x84,'DIR':0x94,'EXT':0xB4}, 'ANDB':{'IMM':0xC4,'DIR':0xD4,'EXT':0xF4},
    'BITA':{'IMM':0x85,'DIR':0x95,'EXT':0xB5}, 'BITB':{'IMM':0xC5,'DIR':0xD5,'EXT':0xF5},
    'LDA': {'IMM':0x86,'DIR':0x96,'EXT':0xB6}, 'LDB': {'IMM':0xC6,'DIR':0xD6,'EXT':0xF6},
    'STA': {'DIR':0x97,'EXT':0xB7},            'STB': {'DIR':0xD7,'EXT':0xF7},
    'EORA':{'IMM':0x88,'DIR':0x98,'EXT':0xB8}, 'EORB':{'IMM':0xC8,'DIR':0xD8,'EXT':0xF8},
    'ADCA':{'IMM':0x89,'DIR':0x99,'EXT':0xB9}, 'ADCB':{'IMM':0xC9,'DIR':0xD9,'EXT':0xF9},
    'ORA': {'IMM':0x8A,'DIR':0x9A,'EXT':0xBA}, 'ORB': {'IMM':0xCA,'DIR':0xDA,'EXT':0xFA},
    'ADDA':{'IMM':0x8B,'DIR':0x9B,'EXT':0xBB}, 'ADDB':{'IMM':0xCB,'DIR':0xDB,'EXT':0xFB},
    # 16-bit loads/stores
    'LDX':{'IMM':0x8E,'DIR':0x9E,'EXT':0xBE}, 'STX':{'DIR':0x9F,'EXT':0xBF},
    'LDD':{'IMM':0xCC,'DIR':0xDC,'EXT':0xFC}, 'STD':{'DIR':0xDD,'EXT':0xFD},
    'LDU':{'IMM':0xCE,'DIR':0xDE,'EXT':0xFE}, 'STU':{'DIR':0xDF,'EXT':0xFF},
    # inherent unary on A / B
    'NEGA':{'INH':0x40},'COMA':{'INH':0x43},'LSRA':{'INH':0x44},'RORA':{'INH':0x46},
    'ASRA':{'INH':0x47},'ASLA':{'INH':0x48},'LSLA':{'INH':0x48},'ROLA':{'INH':0x49},
    'DECA':{'INH':0x4A},'INCA':{'INH':0x4C},'TSTA':{'INH':0x4D},'CLRA':{'INH':0x4F},
    'NEGB':{'INH':0x50},'COMB':{'INH':0x53},'LSRB':{'INH':0x54},'RORB':{'INH':0x56},
    'ASRB':{'INH':0x57},'ASLB':{'INH':0x58},'LSLB':{'INH':0x58},'ROLB':{'INH':0x59},
    'DECB':{'INH':0x5A},'INCB':{'INH':0x5C},'TSTB':{'INH':0x5D},'CLRB':{'INH':0x5F},
    # memory RMW group
    'NEG':{'DIR':0x00,'EXT':0x70},'COM':{'DIR':0x03,'EXT':0x73},'LSR':{'DIR':0x04,'EXT':0x74},
    'ROR':{'DIR':0x06,'EXT':0x76},'ASR':{'DIR':0x07,'EXT':0x77},'ASL':{'DIR':0x08,'EXT':0x78},
    'LSL':{'DIR':0x08,'EXT':0x78},'ROL':{'DIR':0x09,'EXT':0x79},'DEC':{'DIR':0x0A,'EXT':0x7A},
    'INC':{'DIR':0x0C,'EXT':0x7C},'TST':{'DIR':0x0D,'EXT':0x7D},'CLR':{'DIR':0x0F,'EXT':0x7F},
}
# 16-bit ALU
OPC['ADDD'] = {'IMM':0xC3,'DIR':0xD3,'EXT':0xF3}
OPC['SUBD'] = {'IMM':0x83,'DIR':0x93,'EXT':0xB3}
OPC['CMPX'] = {'IMM':0x8C,'DIR':0x9C,'EXT':0xBC}
# inherent misc
OPC['MUL'] = {'INH':0x3D}; OPC['DAA'] = {'INH':0x19}; OPC['CAS'] = {'IDX':0x15}; OPC['SEX'] = {'INH':0x1D}; OPC['ABX'] = {'INH':0x3A}
# register-pair postbyte
OPC['TFR'] = {'REG':0x1F}; OPC['EXG'] = {'REG':0x1E}
# MMRW logical-page : opcode $14 + postbyte (logical page idx 0..15); value=D at runtime
OPC['MMRW'] = {'MMR':0x14}
# stack + subroutine
OPC['PSHS'] = {'STK':0x34}; OPC['PULS'] = {'STK':0x35}
OPC['PSHU'] = {'STK':0x36}; OPC['PULU'] = {'STK':0x37}
OPC['JSR']  = {'DIR':0x9D,'EXT':0xBD}        # IDX (0xAD) auto-derived
OPC['RTS']  = {'INH':0x39}
# page2/3 prefixed loads/stores/compares; prefix added at emit time
OPC['LDY']  = {'IMM':0x8E,'DIR':0x9E,'EXT':0xBE}
OPC['STY']  = {'DIR':0x9F,'EXT':0xBF}
OPC['LDS']  = {'IMM':0xCE,'DIR':0xDE,'EXT':0xFE}
OPC['STS']  = {'DIR':0xDF,'EXT':0xFF}
OPC['CMPD'] = {'IMM':0x83,'DIR':0x93,'EXT':0xB3}
OPC['CMPY'] = {'IMM':0x8C,'DIR':0x9C,'EXT':0xBC}
OPC['CMPU'] = {'IMM':0x83,'DIR':0x93,'EXT':0xB3}
OPC['CMPS'] = {'IMM':0x8C,'DIR':0x9C,'EXT':0xBC}
# interrupts
OPC['SWI']  = {'INH':0x3F}; OPC['RTI'] = {'INH':0x3B}
OPC['SWI2'] = {'INH':0x3F}; OPC['SWI3'] = {'INH':0x3F}
OPC['SYNC'] = {'INH':0x13}; OPC['CWAI'] = {'IMM':0x3C}
PAGEPFX = {'LDY':0x10,'STY':0x10,'LDS':0x10,'STS':0x10,'CMPD':0x10,'CMPY':0x10,
           'CMPU':0x11,'CMPS':0x11,'SWI2':0x10,'SWI3':0x11}

# LEA (always indexed)
OPC['LEAX'] = {'IDX':0x30}; OPC['LEAY'] = {'IDX':0x31}
OPC['LEAS'] = {'IDX':0x32}; OPC['LEAU'] = {'IDX':0x33}

# TFR/EXG register nibble codes
REGNAME = {'D':0,'X':1,'Y':2,'U':3,'S':4,'PC':5,'A':8,'B':9,'CC':10,'DP':11}

# derive the indexed opcode for grid mnemonics:
#   memory RMW + JMP : IDX = DIR + 0x60   (0x0x -> 0x6x)
#   accumulator/16-bit: IDX = DIR + 0x10  (0x9x -> 0xAx, 0xDx -> 0xEx)
_RMW = {'NEG','COM','LSR','ROR','ASR','ASL','LSL','ROL','DEC','INC','TST','CLR','JMP'}
for _mn, _forms in list(OPC.items()):
    if 'DIR' in _forms and 'IDX' not in _forms:
        _forms['IDX'] = _forms['DIR'] + (0x60 if _mn in _RMW else 0x10)

# mnemonics whose immediate / register operand is 16-bit
W16 = {'LDX','STX','LDD','STD','LDU','STU','ADDD','SUBD','CMPX',
       'LDY','STY','LDS','STS','CMPD','CMPY','CMPU','CMPS'}

# long (16-bit relative) branches: mnemonic -> (prefix_or_None, opcode)
LREL = {'LBRA':(None,0x16),'LBSR':(None,0x17),
        'LBRN':(0x10,0x21),'LBHI':(0x10,0x22),'LBLS':(0x10,0x23),
        'LBCC':(0x10,0x24),'LBHS':(0x10,0x24),'LBCS':(0x10,0x25),'LBLO':(0x10,0x25),
        'LBNE':(0x10,0x26),'LBEQ':(0x10,0x27),'LBVC':(0x10,0x28),'LBVS':(0x10,0x29),
        'LBPL':(0x10,0x2A),'LBMI':(0x10,0x2B),'LBGE':(0x10,0x2C),'LBLT':(0x10,0x2D),
        'LBGT':(0x10,0x2E),'LBLE':(0x10,0x2F)}
# short branches: mnemonic -> opcode
BR = {'BRA':0x20,'BRN':0x21,'BHI':0x22,'BLS':0x23,'BCC':0x24,'BHS':0x24,'BCS':0x25,
      'BLO':0x25,'BNE':0x26,'BEQ':0x27,'BVC':0x28,'BVS':0x29,'BPL':0x2A,'BMI':0x2B,
      'BGE':0x2C,'BLT':0x2D,'BGT':0x2E,'BLE':0x2F,'BSR':0x8D}

PSHPUL = {'PSHS','PULS','PSHU','PULU'}

def stk_postbyte(mn, op, ln):
    bits = {'CC':0x01,'A':0x02,'B':0x04,'D':0x06,'DP':0x08,'X':0x10,'Y':0x20,'PC':0x80}
    bits['U' if mn in ('PSHS','PULS') else 'S'] = 0x40
    pb = 0
    for t in op.split(','):
        r = t.strip().upper()
        if r not in bits: err(ln, f"bad register '{r}' in {mn}")
        pb |= bits[r]
    return pb

def err(ln, msg): sys.exit(f"asm6809: line {ln}: {msg}")

def evalexpr(s, labels, ln):
    s = s.strip()
    m = re.fullmatch(r"(.*[\w'])\s*([+-])\s*([$%]?\w+)", s)
    if m:
        a, b = evalexpr(m[1], labels, ln), evalexpr(m[3], labels, ln)
        return a + b if m[2] == '+' else a - b
    if re.fullmatch(r"'.'?", s): return ord(s[1])
    if labels is not None and s in labels: return labels[s]
    if s.startswith('$'): return int(s[1:], 16)
    if s.startswith('%'): return int(s[1:], 2)
    if re.fullmatch(r'-?\d+', s): return int(s)
    if re.fullmatch(r'[A-Za-z_.][A-Za-z0-9_.]*', s):
        if labels is None: return 0           # pass 1 forward ref
        err(ln, f"undefined symbol '{s}'")
    err(ln, f"bad expression '{s}'")

def is_num(s):
    s = s.strip()
    return (bool(re.fullmatch(r'[\$%]?-?[0-9A-Fa-f]+', s))
            and not re.fullmatch(r'[A-Za-z_.][A-Za-z0-9_.]*', s))

def idx_info(op, labels, ln, end=0):
    """Encode a 6809 indexed operand -> (postbyte, [offset_bytes]).
    labels=None during pass 1: symbolic offsets are assumed 16-bit."""
    op = op.strip()
    indirect = False
    if op.startswith('['):
        if not op.endswith(']'): err(ln, "unbalanced [ ]")
        indirect = True; op = op[1:-1].strip()
    RR = {'X':0,'Y':1,'U':2,'S':3}
    I = 0x10 if indirect else 0

    # extended indirect [n] : no comma
    if ',' not in op:
        if not indirect: err(ln, f"bad indexed operand '{op}'")
        v = evalexpr(op, labels, ln) & 0xFFFF
        return 0x9F, [(v >> 8) & 0xFF, v & 0xFF]

    # auto inc/dec / zero offset:  ,R  ,R+  ,R++  ,-R  ,--R
    m = re.fullmatch(r',(--|-)?([XYUS])(\+\+|\+)?', op.upper())
    if m:
        pre, reg, post = m.groups()
        if   post == '+':  M = 0
        elif post == '++': M = 1
        elif pre == '-':   M = 2
        elif pre == '--':  M = 3
        else:              M = 4
        if indirect and M in (0, 2): err(ln, "single inc/dec cannot be indirect")
        return 0x80 | (RR[reg] << 5) | M | I, []

    # accumulator offset:  A,R  B,R  D,R
    m = re.fullmatch(r'([ABD]),([XYUS])', op.upper())
    if m:
        acc, reg = m.groups()
        M = {'A':0b0110, 'B':0b0101, 'D':0b1011}[acc]
        return 0x80 | (RR[reg] << 5) | M | I, []

    # program-counter relative:  n,PCR
    m = re.fullmatch(r'(.+),PCR?', op, re.I)
    if m:
        expr = m.group(1)
        if is_num(expr): v = evalexpr(expr, {}, ln) & 0xFFFF             # a number is the offset itself
        else: v = (evalexpr(expr, labels, ln) - end if labels is not None else 0) & 0xFFFF
        return 0x8D | I, [(v >> 8) & 0xFF, v & 0xFF]

    # constant offset:  n,R   (5-, 8- or 16-bit)
    m = re.fullmatch(r'(.+),([XYUS])', op, re.I)
    if m:
        expr, reg = m[1], m[2].upper()
        if is_num(expr):
            v = evalexpr(expr, {}, ln)
            if (not indirect) and -16 <= v <= 15:
                return (RR[reg] << 5) | (v & 0x1F), []                # 5-bit, bit7=0
            if -128 <= v <= 127:
                return 0x80 | (RR[reg] << 5) | 0b1000 | I, [v & 0xFF]
            return 0x80 | (RR[reg] << 5) | 0b1001 | I, [(v >> 8) & 0xFF, v & 0xFF]
        v = (evalexpr(expr, labels, ln) if labels is not None else 0) & 0xFFFF    # symbol -> 16-bit
        return 0x80 | (RR[reg] << 5) | 0b1001 | I, [(v >> 8) & 0xFF, v & 0xFF]

    err(ln, f"bad indexed operand '{op}'")

def parse(line):
    line = re.sub(r'''("[^"]*"|'.)|;.*''', lambda m: m[1] or '', line).rstrip()
    if not line.strip(): return (None, None, None)
    label = None
    m = re.match(r'^([A-Za-z_.][A-Za-z0-9_.]*):', line)
    if m:
        label = m.group(1); line = line[m.end():]
    elif line[0] not in ' \t':                 # label without colon in col 1
        m = re.match(r'^(\S+)\s*(.*)$', line)
        label, line = m.group(1), m.group(2)
    line = line.strip()
    if not line: return (label, None, None)
    parts = line.split(None, 1)
    mn = parts[0].upper()
    operand = parts[1].strip() if len(parts) > 1 else None
    return (label, mn, operand)

def mode_of(mn, operand, ln):
    """Return (mode, operand_core, force) without resolving label values."""
    if mn in ('TFR','EXG'): return ('REG', operand, None)
    if mn == 'MMRW': return ('MMR', operand, None)
    if mn in PSHPUL: return ('STK', operand, None)
    if mn in LREL: return ('LREL', operand, None)
    if mn in BR: return ('REL', operand, None)
    forms = OPC.get(mn)
    if forms is None: err(ln, f"unknown mnemonic '{mn}'")
    if operand is None:
        if 'INH' in forms: return ('INH', None, None)
        err(ln, f"'{mn}' needs an operand")
    if operand.startswith('#'):
        if 'IMM' not in forms: err(ln, f"'{mn}' has no immediate form")
        return ('IMM', operand[1:], None)
    if (',' in operand) or operand.startswith('['):
        if 'IDX' not in forms: err(ln, f"'{mn}' has no indexed form")
        return ('IDX', operand, None)
    force = None; core = operand
    if operand[0] == '<': force, core = 'DIR', operand[1:]
    elif operand[0] == '>': force, core = 'EXT', operand[1:]
    return ('MEM', core, force)

def insn_size(mn, mode, operand, ln):
    if mode == 'INH': return 1
    if mode == 'REL': return 2
    if mode == 'IMM': return 3 if mn in W16 else 2
    # MEM resolved later to DIR(2)/EXT(3); decide tentative size now
    core = operand
    force = None
    return None  # handled specially in pass using resolved mode

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('input'); ap.add_argument('-o', '--output', required=True)
    args = ap.parse_args()
    src = open(args.input).read().splitlines()

    # ---- pass 1: addresses + labels --------------------------------------
    labels = {}
    lc = 0
    prog = []   # (lineno, label, mn, operand)
    for i, raw in enumerate(src, 1):
        label, mn, operand = parse(raw)
        prog.append((i, label, mn, operand))
        if label and mn != 'EQU':
            pass  # label value assigned below at current lc

    def memsize(mn, core, force, labels_or_none, ln):
        if force == 'DIR': return 2
        if force == 'EXT': return 3
        forms = OPC[mn]
        if 'DIR' not in forms: return 3
        if 'EXT' not in forms: return 2
        # auto: direct if a numeric value fits in a byte; labels -> extended
        if labels_or_none is not None:
            v = evalexpr(core, labels_or_none, ln)
        else:
            if re.match(r'^[\$%]?-?\w+$', core) and not re.fullmatch(r'[A-Za-z_.][A-Za-z0-9_.]*', core):
                v = evalexpr(core, {}, ln)
            else:
                return 3   # symbol -> extended
        return 2 if 0 <= v <= 0xFF else 3

    lc = 0
    for (ln, label, mn, operand) in prog:
        if label:
            labels[label] = lc
        if mn is None: continue
        u = mn.upper()
        if u == 'ORG':
            lc = evalexpr(operand, labels, ln);
            # ORG may retro-set the label on same line
            if label: labels[label] = lc
            continue
        if u == 'FCB':
            lc += len(operand.split(',')); continue
        if u == 'FCC':
            lc += len(operand) - 2; continue
        if u == 'FDB':
            lc += 2*len(operand.split(',')); continue
        if u == 'RMB':
            lc += evalexpr(operand, labels, ln); continue
        if u == 'EQU':
            labels[label] = evalexpr(operand, labels, ln); continue
        mode, core, force = mode_of(u, operand, ln)
        if mode == 'LREL':
            lc += 3 + (1 if LREL[u][0] is not None else 0)
            continue
        if u in PAGEPFX:
            lc += 1                       # $10/$11 prefix byte
        if mode == 'MEM':
            lc += memsize(u, core, force, None, ln)
        elif mode == 'IDX':
            lc += 2 + len(idx_info(core, None, ln)[1])
        elif mode == 'REG' or mode == 'STK' or mode == 'MMR':
            lc += 2
        else:
            lc += {'INH':1,'REL':2,'IMM':3 if u in W16 else 2}[mode]

    # ---- pass 2: emit -----------------------------------------------------
    mem = {}
    lc = 0
    def emit(b):
        nonlocal lc
        mem[lc] = b & 0xFF; lc += 1
    for (ln, label, mn, operand) in prog:
        if mn is None: continue
        u = mn.upper()
        if u == 'ORG': lc = evalexpr(operand, labels, ln); continue
        if u == 'EQU': continue
        if u == 'RMB': lc += evalexpr(operand, labels, ln); continue
        if u == 'FCB':
            for e in operand.split(','): emit(evalexpr(e, labels, ln))
            continue
        if u == 'FCC':
            for ch in operand[1:-1]: emit(ord(ch))
            continue
        if u == 'FDB':
            for e in operand.split(','):
                v = evalexpr(e, labels, ln) & 0xFFFF; emit(v >> 8); emit(v)
            continue
        mode, core, force = mode_of(u, operand, ln)
        if mode == 'LREL':
            pfx, op = LREL[u]
            if pfx is not None: emit(pfx)
            emit(op)
            tgt = evalexpr(core, labels, ln)
            rel = (tgt - (lc + 2)) & 0xFFFF      # offset is after the 2 bytes
            emit((rel >> 8) & 0xFF); emit(rel & 0xFF)
            continue
        if u in PAGEPFX:
            emit(PAGEPFX[u])                     # $10 / $11 prefix
        if mode == 'INH':
            emit(OPC[u]['INH'])
        elif mode == 'IMM':
            emit(OPC[u]['IMM']); v = evalexpr(core, labels, ln)
            if u in W16: emit((v >> 8) & 0xFF); emit(v & 0xFF)
            else: emit(v & 0xFF)
        elif mode == 'REL':
            emit(BR[u]); tgt = evalexpr(core, labels, ln)
            rel = tgt - (lc + 1)
            if rel < -128 or rel > 127: err(ln, f"branch out of range ({rel})")
            emit(rel & 0xFF)
        elif mode == 'IDX':
            pbyte, offs = idx_info(core, labels, ln, lc + 4)    # n,PCR is always 4 bytes from here
            emit(OPC[u]['IDX']); emit(pbyte)
            for bb in offs: emit(bb)
        elif mode == 'REG':
            rs = [t.strip().upper() for t in core.split(',')]
            if len(rs) != 2 or rs[0] not in REGNAME or rs[1] not in REGNAME:
                err(ln, f"bad TFR/EXG operand '{core}'")
            emit(OPC[u]['REG']); emit((REGNAME[rs[0]] << 4) | REGNAME[rs[1]])
        elif mode == 'STK':
            emit(OPC[u]['STK']); emit(stk_postbyte(u, core, ln))
        elif mode == 'MMR':
            emit(OPC[u]['MMR']); emit(evalexpr(core, labels, ln) & 0x0F)
        elif mode == 'MEM':
            sz = memsize(u, core, force, labels, ln)
            v = evalexpr(core, labels, ln)
            if sz == 2: emit(OPC[u]['DIR']); emit(v & 0xFF)
            else:       emit(OPC[u]['EXT']); emit((v >> 8) & 0xFF); emit(v & 0xFF)

    if args.output.endswith('.bin'):
        lo = min(mem); open(args.output, 'wb').write(bytes(mem.get(a, 0) for a in range(lo, max(mem) + 1))); return
    # ---- write $readmemh ---------------------------------------------------
    with open(args.output, 'w') as f:
        f.write(f"// generated by asm6809.py from {args.input}\n")
        for a in sorted(mem):
            if a == 0 or (a-1) not in mem:
                f.write(f"@{a:04X}\n")
            f.write(f"{mem[a]:02X}\n")
    print(f"asm6809: {len(mem)} bytes -> {args.output}")

if __name__ == '__main__':
    main()
