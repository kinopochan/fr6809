#!/usr/bin/env python3
"""rand.py SEED OUT -- 乱数の命令列 (OUT.bin = 64KB、OUT.hex)。命令の後ごとに PSHS で全部のレジスタを書き出す
データシートが「不定」とするもの (引き算の後の H、DAA の後の V、未定義の命令やポストバイト、大きさの違う TFR / EXG) は出さないか、見る前に 0 にする"""
import random, sys
R = random.Random(int(sys.argv[1])); m = bytearray(R.randbytes(65536)); pc = 0x8000
def b(*x):
    global pc
    for v in x: m[pc] = v & 255; pc += 1
def w(v): b(v >> 8, v)
def imm8(): return R.choice([0, 1, 9, 0x0F, 0x10, 0x7F, 0x80, 0x99, 0xFF, R.randrange(256), R.randrange(256), R.randrange(256)])
def imm16(): return R.choice([0, 1, 0x7FFF, 0x8000, 0xFFFF, 0xFF, 0x100, *(R.randrange(65536) for _ in range(6))])
def idx():
    r = R.randrange(4) << 5; k = R.randrange(20)
    if k < 6: b(r | R.randrange(32)); return
    i = R.choice([0, 0x10]); c = R.choice([0, 1, 2, 3, 4, 5, 6, 8, 9, 11, 12, 13, 15])
    if c == 15: b(0x9F); w(imm16()); return
    if c in (0, 2): i = 0
    b(0x80 | r | i | c)
    if c in (8, 12): b(imm8())
    if c in (9, 13): w(imm16())
def operand(mode, wide=False):
    if mode == 0: w(imm16()) if wide else b(imm8())
    elif mode == 1: b(imm8())
    elif mode == 2: idx()
    else: w(imm16())
def dump(): b(0x34, 0xFF)
H = 0; seen = {}
def one():
    k = R.randrange(100); fixH = fixV = False
    if k < 34:                                              # 8bit の演算と LD / ST
        md = R.randrange(4); lo = R.choice([0, 1, 2, 4, 5, 6, 7, 8, 9, 10, 11])
        if lo == 7 and md == 0: md = 1
        b(0x80 | R.choice([0, 0x40]) | md << 4 | lo); operand(md); fixH = lo in (0, 1, 2)
    elif k < 48:                                            # 16bit
        p, o = R.choice([(0, 0x83), (0, 0xC3), (0, 0x8C), (0, 0xCC), (0, 0x8E), (0, 0xCE), (0x10, 0x83), (0x10, 0x8C), (0x10, 0x8E), (0x10, 0xCE), (0x11, 0x83), (0x11, 0x8C),
                         (0, 0x8F), (0, 0xCF), (0, 0xCD), (0x10, 0x8F), (0x10, 0xCF)]); md = R.randrange(4)
        if o in (0x8F, 0xCF, 0xCD) and md == 0: md = R.randrange(1, 4)
        if p: b(p)
        b(o | md << 4); operand(md, True)
    elif k < 62:                                            # 1 つの値の命令
        o = R.choice([0, 3, 4, 6, 7, 8, 9, 10, 12, 13, 15]); hi = R.choice([0, 0x40, 0x50, 0x60, 0x70]); b(hi | o)
        if hi not in (0x40, 0x50): operand({0: 1, 0x60: 2, 0x70: 3}[hi])
        fixH = o in (0, 7, 8)
    elif k < 68: b(R.choice([0x30, 0x31, 0x32, 0x33])); idx()
    elif k < 74:
        g = R.choice([[0, 1, 2, 3, 4], [8, 9, 10, 11]]); b(R.choice([0x1E, 0x1F]), R.choice(g) << 4 | R.choice(g))
    elif k < 80: b(R.choice([0x34, 0x36]), R.randrange(256))
    elif k < 84: b(R.choice([0x35, 0x37]), R.randrange(128))
    elif k < 90:
        o = R.choice([0x12, 0x19, 0x1D, 0x3A, 0x3D, 0x1A, 0x1C]); b(o); fixV = o == 0x19
        if o in (0x1A, 0x1C): b(R.randrange(256))
    elif k < 92: b(0x15); idx()                             # CAS (当たりは少ないので、半分は D を合わせてから)
    elif k < 93: b(0xEC); q = R.randrange(4) << 5 | R.randrange(32); b(q); b(0x15, q)
    elif k < 97:                                            # 分岐。飛んでも飛ばなくても次の命令へ (間の 1 バイトは INCA)
        c = R.randrange(16)
        if R.randrange(2): b(0x20 | c, 1)
        elif c == 0: b(0x16); w(1)
        else: b(0x10, 0x20 | c); w(1)
        b(0x4C)
    else:                                                   # JMP / JSR / RTS / RTI / SWI / PULS PC
        c = R.randrange(11)
        if c == 0: b(0x7E); w(pc + 3); b(0x4C)
        elif c == 1: b(0x6E, 0x8C, 1, 0x4C)
        elif c == 2: b(0xBD); w(pc + 3); b(0x4C)
        elif c == 3: b(0xAD, 0x8D, 0, 1, 0x4C)
        elif c == 4: b(0x8D, 1, 0x4C)
        elif c == 5: b(0x17); w(1); b(0x4C)
        else:
            b(0x10, 0xCE); w(R.randrange(0x1000, 0x7000))
            if c == 6: b(*[[0x3F], [0x10, 0x3F], [0x11, 0x3F]][R.randrange(3)])
            elif c in (7, 8): b(0xCC); w(pc + 6); b(0x34, 6); b(*([0x39, 0x4C] if c == 7 else [0x35, 0x80]))
            elif c == 9: b(0xCC); w(pc + 9); b(0x34, 6, 0x86, R.randrange(128), 0x34, 2, 0x3B)
            else: b(0x1A, 0x80, 0x34, 0xFF, 0xAE, 0x6A, 0x30, 7, 0xAF, 0x6A, 0x3B)
    if fixH: b(0x1C, 0xDF)
    if fixV: b(0x1C, 0xFD)
b(0x10, 0xCE); w(0x6000); b(0xCC); w(imm16()); b(0x8E); w(imm16()); b(0x10, 0x8E); w(imm16()); b(0xCE); w(imm16())
starts = []
while pc < 0xFE80:
    starts.append(pc); one(); dump()
b(0x86, 0xA5, 0xB7, 0xFF, 0x01)
m[0xFF10] = 0x3B
for v in (0xFFF2, 0xFFF4, 0xFFFA): m[v:v + 2] = b'\xFF\x10'
m[0xFFFE:0x10000] = b'\x80\x00'
open(sys.argv[2] + '.bin', 'wb').write(m); open(sys.argv[2] + '.hex', 'w').write('\n'.join(m.hex(' ', 32).split()) + '\n' if 0 else '\n'.join(f'{x:02x}' for x in m) + '\n')
