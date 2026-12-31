/* emu.c -- FR6809 のエミュレータ。データシートから独立に書いたもの (rtl/ は見ずに。突き合わせの相手にするため)
 *   emu prog.bin          小さな機械で走らせる: RAM 16MB、4KB ページの MMR、文字の口。番地は README の "The small machine"
 *   emu -l log prog.bin   書き込みを全部 log に残す (1 行 = 番地 4 桁 + 値 2 桁)
 *   emu -T -l log img     試験の形: img = 64KB そのまま。MMR なし、$8000 から上は書けない、$FF01 に $A5 を書くと終わり
 *   -n N 命令の上限 (既定 20 億、-T では 200 万)   -t 1 命令ごとにレジスタを出す   -c 終わりに命令の数を出す */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
typedef uint8_t u8; typedef uint16_t u16; typedef uint32_t u32;
enum { C = 1, V = 2, Z = 4, N = 8, I = 16, H = 32, F = 64, E = 128 };
#define RAMSZ (1u << 24)
static u8 *ram, A, B, DP, CC; static u16 X, Y, U, S, PC;
static int flat, trace, done, rc; static FILE *lg;
#define D ((u16)(A << 8 | B))
static void setD(u16 v) { A = v >> 8; B = v; }

/* ---- メモリと I/O ---- */
#define IOPG 0xFFF1                                         /* I/O の物理ページ */
static u16 mmr[16]; static u8 ma[4], psel;
static u8 io_r(u16 o)
{
    if (o >= 0x20 && o < 0x40) return o & 1 ? mmr[(o - 0x20) >> 1] : mmr[(o - 0x20) >> 1] >> 8;
    if (o >= 0x80 && o < 0x84) return ma[o & 3];
    if (o == 0x84) return psel << 4 | (ma[2] & 15);
    if (o == 0x85) return ma[3];
    if (o == 0x87) return psel;
    return 0xFF;
}
static void io_w(u16 o, u8 v)
{
    if (o == 0) putchar(v);
    else if (o == 1) { done = 1; rc = v; }
    else if (o >= 0x20 && o < 0x40) { u16 *m = &mmr[(o - 0x20) >> 1]; *m = o & 1 ? (*m & 0xFF00) | v : (*m & 0xFF) | v << 8; }
    else if (o >= 0x80 && o < 0x84) {
        ma[o & 3] = v;
        if (o == 0x83) {                                    /* 28bit の番地の最後のバイト: ページ psel に張る */
            u16 b = (ma[0] & 15) << 12 | ma[1] << 4 | ma[2] >> 4;
            mmr[psel & 15] = b; if (psel & 16) mmr[(psel + 1) & 15] = b + 1;
        }
    } else if (o == 0x87) psel = v & 31;
}
static u8 vec[16];
static u8 rd(u16 a)
{
    if (flat) return ram[a];
    if (a >= 0xFFF0) return vec[a & 15];
    u16 p = mmr[a >> 12];
    if (p == IOPG) return (a & 0xF00) == 0xF00 ? io_r(a & 0xFF) : 0xFF;
    u32 q = (u32)p << 12 | (a & 0xFFF); return q < RAMSZ ? ram[q] : 0xFF;
}
static void wr(u16 a, u8 v)
{
    if (lg) fprintf(lg, "%04x%02x\n", a, v);
    if (flat) { if (a < 0x8000) ram[a] = v; else if (a == 0xFF01 && v == 0xA5) done = 1; return; }
    u16 p = mmr[a >> 12];
    if (p == IOPG) { if ((a & 0xF00) == 0xF00 && a < 0xFFF0) io_w(a & 0xFF, v); return; }
    u32 q = (u32)p << 12 | (a & 0xFFF); if (q < RAMSZ) ram[q] = v;
}
static u16 rd16(u16 a) { u8 h = rd(a); return h << 8 | rd(a + 1); }
static void wr16(u16 a, u16 v) { wr(a, v >> 8); wr(a + 1, v); }
static u8 f8(void) { return rd(PC++); }
static u16 f16(void) { u8 h = f8(); return h << 8 | f8(); }

/* ---- フラグと演算 ---- */
static void fl(u8 mask, int v) { CC = (CC & ~mask) | (v & mask); }
#define NZ8(r)  (((r) & 0x80 ? N : 0) | ((u8)(r) ? 0 : Z))
#define NZ16(r) (((r) & 0x8000 ? N : 0) | ((u16)(r) ? 0 : Z))
static u8 lg8(u8 r) { fl(N | Z | V, NZ8(r)); return r; }
static u16 lg16(u16 r) { fl(N | Z | V, NZ16(r)); return r; }
static u8 add8(u8 a, u8 b, int c)
{
    int r = a + b + c;
    fl(H | N | Z | V | C, NZ8(r) | (((a & 15) + (b & 15) + c) > 15 ? H : 0) | ((a ^ r) & (b ^ r) & 0x80 ? V : 0) | (r > 255 ? C : 0)); return r;
}
static u8 sub8(u8 a, u8 b, int c)
{
    int r = a - b - c; fl(N | Z | V | C, NZ8(r) | ((a ^ b) & (a ^ r) & 0x80 ? V : 0) | (r < 0 ? C : 0)); return r;
}
static u16 add16(u16 a, u16 b) { u32 r = a + b; fl(N | Z | V | C, NZ16(r) | ((a ^ r) & (b ^ r) & 0x8000 ? V : 0) | (r > 65535 ? C : 0)); return r; }
static u16 sub16(u16 a, u16 b) { int r = a - b; fl(N | Z | V | C, NZ16(r) | ((a ^ b) & (a ^ r) & 0x8000 ? V : 0) | (r < 0 ? C : 0)); return r; }
static u8 un(int op, u8 v)                                  /* $x0-$xF の 1 つの値の命令 (TST は書かない) */
{
    u8 r; int c = CC & C;
    switch (op) {
    case 0x0: return sub8(0, v, 0);
    case 0x3: r = ~v; fl(N | Z | V | C, NZ8(r) | C); return r;
    case 0x4: r = v >> 1; fl(N | Z | C, NZ8(r) | (v & 1)); return r;
    case 0x6: r = v >> 1 | c << 7; fl(N | Z | C, NZ8(r) | (v & 1)); return r;
    case 0x7: r = v >> 1 | (v & 0x80); fl(N | Z | C, NZ8(r) | (v & 1)); return r;
    case 0x8: case 0x9: r = v << 1 | (op == 9 ? c : 0); fl(N | Z | V | C, NZ8(r) | ((v ^ v << 1) & 0x80 ? V : 0) | v >> 7); return r;
    case 0xA: r = v - 1; fl(N | Z | V, NZ8(r) | (v == 0x80 ? V : 0)); return r;
    case 0xC: r = v + 1; fl(N | Z | V, NZ8(r) | (v == 0x7F ? V : 0)); return r;
    case 0xD: fl(N | Z | V, NZ8(v)); return v;
    case 0xF: fl(N | Z | V | C, Z); return 0;
    }
    return v;
}
static u8 alu(int op, u8 a, u8 m)
{
    switch (op) {
    case 0: return sub8(a, m, 0);
    case 1: sub8(a, m, 0); return a;
    case 2: return sub8(a, m, CC & C);
    case 4: return lg8(a & m);
    case 5: lg8(a & m); return a;
    case 6: return lg8(m);
    case 8: return lg8(a ^ m);
    case 9: return add8(a, m, CC & C);
    case 10: return lg8(a | m);
    case 11: return add8(a, m, 0);
    }
    return a;
}

/* ---- 番地の作りかた ---- */
static void trap(const char *w, int op) { fflush(stdout); fprintf(stderr, "TRAP: %s %02x, PC=%04x\n", w, op, PC); done = 1; rc = 255; }
static u16 ea_idx(void)
{
    u8 p = f8(); u16 *r = (u16 *[]){ &X, &Y, &U, &S }[p >> 5 & 3], a = 0;
    if (!(p & 0x80)) return *r + ((p & 15) - (p & 16));
    switch (p & 15) {
    case 0: a = *r; *r += 1; break;
    case 1: a = *r; *r += 2; break;
    case 2: a = *r -= 1; break;
    case 3: a = *r -= 2; break;
    case 4: a = *r; break;
    case 5: a = *r + (int8_t)B; break;
    case 6: a = *r + (int8_t)A; break;
    case 8: a = (int8_t)f8(); a += *r; break;
    case 9: a = f16(); a += *r; break;
    case 11: a = *r + D; break;
    case 12: a = (int8_t)f8(); a += PC; break;
    case 13: a = f16(); a += PC; break;
    case 15: a = f16(); break;
    default: trap("postbyte", p);
    }
    return p & 16 ? rd16(a) : a;
}
static u16 ea_of(int m) { return m == 1 ? DP << 8 | f8() : m == 2 ? ea_idx() : f16(); }     /* 1 直接 2 インデックス 3 拡張 */

/* ---- スタック、割り込み ---- */
static void push8(u16 *s, u8 v) { wr(--*s, v); }
static void push16(u16 *s, u16 v) { push8(s, v); push8(s, v >> 8); }
static u8 pull8(u16 *s) { return rd((*s)++); }
static u16 pull16(u16 *s) { u8 h = pull8(s); return h << 8 | pull8(s); }
static void psh(u16 *s, u16 o, u8 m)
{
    if (m & 128) push16(s, PC);
    if (m & 64) push16(s, o);
    if (m & 32) push16(s, Y);
    if (m & 16) push16(s, X);
    if (m & 8) push8(s, DP);
    if (m & 4) push8(s, B);
    if (m & 2) push8(s, A);
    if (m & 1) push8(s, CC);
}
static void pul(u16 *s, u16 *o, u8 m)
{
    if (m & 1) CC = pull8(s);
    if (m & 2) A = pull8(s);
    if (m & 4) B = pull8(s);
    if (m & 8) DP = pull8(s);
    if (m & 16) X = pull16(s);
    if (m & 32) Y = pull16(s);
    if (m & 64) *o = pull16(s);
    if (m & 128) PC = pull16(s);
}
static void swi(u16 v, u8 mask) { CC |= E; psh(&S, U, 255); CC |= mask; PC = rd16(v); }

static int cond(int c)
{
    int n = !!(CC & N), z = !!(CC & Z), v = !!(CC & V), k = CC & C, r;
    switch (c >> 1) { case 0: r = 1; break; case 1: r = !(k | z); break; case 2: r = !k; break; case 3: r = !z; break; case 4: r = !v; break;
    case 5: r = !n; break; case 6: r = n == v; break; default: r = !z && n == v; }
    return r ^ (c & 1);
}
static u16 gr(int n) { switch (n) { case 0: return D; case 1: return X; case 2: return Y; case 3: return U; case 4: return S; case 5: return PC;
    case 8: return A; case 9: return B; case 10: return CC; case 11: return DP; } trap("register", n); return 0; }
static void sr(int n, u16 v) { switch (n) { case 0: setD(v); break; case 1: X = v; break; case 2: Y = v; break; case 3: U = v; break; case 4: S = v; break; case 5: PC = v; break;
    case 8: A = v; break; case 9: B = v; break; case 10: CC = v; break; case 11: DP = v; break; } }

static void page23(int pg)
{
    u8 op = f8(); int m = op >> 4 & 3; u16 a, v;
    if (pg == 2 && op > 0x20 && op < 0x30) { a = f16(); if (cond(op & 15)) PC += a; return; }
    if (op == 0x3F) { swi(pg == 2 ? 0xFFF4 : 0xFFF2, 0); return; }
    if (op < 0x80) { trap("opcode", pg << 12 | op); return; }
    if (pg == 2 && (op & 15) == 15 && m) { a = ea_of(m); wr16(a, lg16(op & 0x40 ? S : Y)); return; }
    v = m ? rd16(ea_of(m)) : f16();
    switch (pg << 8 | (op & 0xCF)) {
    case 0x283: sub16(D, v); break;
    case 0x28C: sub16(Y, v); break;
    case 0x28E: Y = lg16(v); break;
    case 0x2CE: S = lg16(v); break;
    case 0x383: sub16(U, v); break;
    case 0x38C: sub16(S, v); break;
    default: trap("opcode", pg << 12 | op);
    }
}

static void step(void)
{
    u8 op = f8(), b; int m = op >> 4 & 3; u16 a, v;
    if (op >= 0x80) {
        int lo = op & 15; u8 *r = op & 0x40 ? &B : &A;
        if (lo == 7 && m) { a = ea_of(m); wr(a, lg8(*r)); return; }
        if (lo == 15 && m) { a = ea_of(m); wr16(a, lg16(op & 0x40 ? U : X)); return; }
        if (op >= 0xC0 && lo == 13 && m) { a = ea_of(m); wr16(a, lg16(D)); return; }
        if (op == 0x8D) { a = (int8_t)f8(); push16(&S, PC); PC += a; return; }
        if (op < 0xC0 && lo == 13) { a = ea_of(m); push16(&S, PC); PC = a; return; }
        if (lo == 3 || lo >= 12) {
            if (lo == 13 && op < 0xC0) { trap("opcode", op); return; }
            if (lo == 15) { trap("opcode", op); return; }
            v = m ? rd16(ea_of(m)) : f16();
            if (lo == 3) setD(op & 0x40 ? add16(D, v) : sub16(D, v));
            else if (lo == 12) { if (op & 0x40) setD(lg16(v)); else sub16(X, v); }
            else if (lo == 14) { if (op & 0x40) U = lg16(v); else X = lg16(v); }
            else trap("opcode", op);
            return;
        }
        if (lo == 7) { trap("opcode", op); return; }
        b = m ? rd(ea_of(m)) : f8(); *r = alu(lo, *r, b); return;
    }
    if (op < 0x10 || op >= 0x40) {
        int k = op & 15;
        if (k == 1 || k == 2 || k == 5 || k == 11 || (k == 14 && (op == 0x4E || op == 0x5E))) { trap("opcode", op); return; }
        if (op >= 0x40 && op < 0x60) { u8 *r = op & 0x10 ? &B : &A; *r = un(k, *r); return; }
        a = ea_of(op < 0x10 ? 1 : m);
        if (k == 14) { PC = a; return; }
        if (k == 15) { un(k, 0); wr(a, 0); return; }
        b = un(k, rd(a)); if (k != 13) wr(a, b); return;
    }
    if (op >= 0x20 && op < 0x30) { a = (int8_t)f8(); if (cond(op & 15)) PC += a; return; }
    switch (op) {
    case 0x10: page23(2); return;
    case 0x11: page23(3); return;
    case 0x12: return;
    case 0x14: b = f8(); if (!flat) mmr[b & 15] = D; return;                                /* MMRW (FR6809) */
    case 0x15:                                                                              /* CAS  (FR6809) */
        a = ea_idx(); v = rd16(a); sub16(D, v); if (CC & Z) wr16(a, Y); else setD(v); return;
    case 0x16: a = f16(); PC += a; return;
    case 0x17: a = f16(); push16(&S, PC); PC += a; return;
    case 0x19: {
        int c = 0; if ((A & 15) > 9 || CC & H) c = 6;
        if ((A >> 4) > 9 || CC & C || ((A >> 4) > 8 && (A & 15) > 9)) c |= 0x60;
        int r = A + c; A = r; fl(N | Z | C, NZ8(A) | (r > 255 || CC & C ? C : 0)); return; }
    case 0x1A: CC |= f8(); return;
    case 0x1C: CC &= f8(); return;
    case 0x1D: A = B & 0x80 ? 255 : 0; fl(N | Z, NZ16(D)); return;
    case 0x1E: b = f8(); a = gr(b >> 4); v = gr(b & 15); sr(b >> 4, v); sr(b & 15, a); return;
    case 0x1F: b = f8(); sr(b & 15, gr(b >> 4)); return;
    case 0x30: X = ea_idx(); fl(Z, X ? 0 : Z); return;
    case 0x31: Y = ea_idx(); fl(Z, Y ? 0 : Z); return;
    case 0x32: S = ea_idx(); return;
    case 0x33: U = ea_idx(); return;
    case 0x34: psh(&S, U, f8()); return;
    case 0x35: pul(&S, &U, f8()); return;
    case 0x36: psh(&U, S, f8()); return;
    case 0x37: pul(&U, &S, f8()); return;
    case 0x39: PC = pull16(&S); return;
    case 0x3A: X += B; return;
    case 0x3B: CC = pull8(&S); if (CC & E) pul(&S, &U, 0xFE); else PC = pull16(&S); return;
    case 0x3D: v = A * B; setD(v); fl(Z | C, (v ? 0 : Z) | (v & 0x80 ? C : 0)); return;
    case 0x3F: swi(0xFFFA, I | F); return;
    case 0x13: case 0x3C: trap("no interrupts here: opcode", op); return;                   /* SYNC / CWAI: 割り込みの元が無い */
    }
    trap("opcode", op);
}

int main(int c, char **v)
{
    int i, cnt = 0; long n = 0, lim = 0; const char *fn = 0;
    for (i = 1; i < c; i++) {
        if (!strcmp(v[i], "-T")) flat = 1; else if (!strcmp(v[i], "-t")) trace = 1; else if (!strcmp(v[i], "-c")) cnt = 1;
        else if (!strcmp(v[i], "-n") && i + 1 < c) lim = atol(v[++i]);
        else if (!strcmp(v[i], "-l") && i + 1 < c) { if (!(lg = fopen(v[++i], "w"))) { perror(v[i]); return 2; } }
        else fn = v[i];
    }
    FILE *f = fn ? fopen(fn, "rb") : 0; if (!f) { fprintf(stderr, "usage: emu [-t] [-c] [-n count] [-l log] [-T] prog.bin\n"); return 2; }
    ram = calloc(1, RAMSZ); if (!lim) lim = flat ? 2000000 : 2000000000L;
    size_t g = fread(ram + (flat ? 0 : 0x1000), 1, RAMSZ - 0x1000, f); (void)g; fclose(f);
    for (i = 0; i < 15; i++) mmr[i] = i;
    mmr[15] = IOPG; vec[14] = 0x10;                         /* リセットの行き先 = $1000 */
    CC = I | F; PC = rd16(0xFFFE);
    for (; !done && n < lim; n++) {
        if (trace) fprintf(stderr, "%04x: A=%02x B=%02x X=%04x Y=%04x U=%04x S=%04x DP=%02x CC=%02x\n", PC, A, B, X, Y, U, S, DP, CC);
        step();
    }
    fflush(stdout); if (cnt) fprintf(stderr, "%ld instructions\n", n);
    if (!done) { fprintf(stderr, "stopped after %ld instructions, PC=%04x\n", n, PC); rc = 254; }
    if (lg) fclose(lg);
    return rc;
}
