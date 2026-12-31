# FR6809

A CPU that runs the MC6809 instruction set, written from scratch in SystemVerilog for FPGAs.
Same instructions, same results, different insides: a 32-bit instruction port, a small prefetch queue, and fewer cycles.

MC6809 の命令がそのまま動く CPU です。FPGA 向けに SystemVerilog でゼロから書きました。([日本語の説明](#日本語))

- **All of the documented MC6809**: every instruction, every addressing mode, IRQ / FIRQ / NMI, SWI / SWI2 / SWI3, SYNC and CWAI
- **Not cycle-exact.** It is meant for new machines, not for replacing the chip in an old one
- **Instructions and data have separate ports.** Four instruction bytes arrive at a time; data stays 8 bits wide, as it should be
- **Two additions, and no more**: `MMRW` for paging, `CAS` for machines with several CPUs. Both use opcodes that the MC6809 leaves undefined

## At a glance

| | |
|---|---|
| Size | about 3,000 LUTs, 370 FFs, no DSP, no block RAM on Kintex-7 (the core alone, placed and routed by Vivado 2026.1) |
| Clock | meets 100MHz on a Kintex-7 325T, speed grade -1, in the same build. Eight of them run at 51.25MHz in our own computer |
| Address space | 64KB, or 256MB in 4KB pages with the optional `rtl/mmr.sv` |

## Contents

| Directory | |
|---|---|
| `rtl/` | The CPU. The top module is `core6809`. `mmr.sv` is optional |
| `emu/` | Emulator, one C file, written from the data sheet and not from the RTL |
| `sim/` | Tests, and `tb_run.sv`, the smallest machine that runs a program |
| `tools/asm6809.py` | A small assembler |
| `examples/` | A sample program |

Comments in the source are partly in Japanese.

## Try it

You need Verilator 5, gcc and Python 3. Tested with Verilator 5.020 on Linux.

    sim/run.sh hello      # run the sample on both the emulator and the RTL
    sim/run.sh            # all tests

To run only the emulator:

    emu/build.sh
    python3 tools/asm6809.py examples/hello.asm -o hello.bin
    emu/emu hello.bin     # -t prints the registers at every instruction

The main test runs random programs, with and without memory wait states, and stores all registers after every
instruction. Every write must match the emulator. What the data sheet leaves undefined is not compared.

## Using the core

`sim/tb_run.sv` shows the minimum wiring.

| Signal | | |
|---|---|---|
| `clk`, `rst` | in | clock, synchronous reset (active high) |
| `addr[15:0]`, `oe`, `we`, `dout[7:0]` | out | data port: address, read, write, write data |
| `din[7:0]`, `ready` | in | read data; `ready` = 0 makes the CPU wait. **Keep it at 1 while neither `oe` nor `we` is active** |
| `iaddr[15:0]`, `ireq` | out | instruction port. The address is always a multiple of 4 |
| `idata[31:0]`, `ivalid` | in | four bytes, the lowest address in `[7:0]`; valid for the `iaddr` of the same cycle |
| `irq`, `firq`, `nmi` | in | interrupts, active high. NMI is edge triggered |
| `mmr_cmd_we`, `mmr_cmd_idx[3:0]`, `mmr_cmd_data[15:0]` | out | `MMRW`. Leave open if unused |
| `lock` | out | high during `CAS` |
| `trap` | out | an undefined opcode or postbyte was met. The CPU stops |
| `dbg_*` | out | the registers, for looking at |

A store into the bytes already fetched is noticed, so self-modifying code works.
An instruction cache outside the core has to take care of itself.

## The two additions

`MMRW n` (`$14`, postbyte = page 0-15) sends D to page n of the page table through its own port, without using an address.
Even when the I/O page has been mapped away, a program can get it back.

`CAS <indexed>` (`$15`, any indexed postbyte) compares and swaps 16 bits:

    if [ea] == D:  [ea] <- Y, Z = 1
    otherwise:     D <- [ea], Z = 0        (N, Z, V, C as CMPD [ea])

`lock` is high from the first read to the last write. The arbiter must not let another CPU in meanwhile.

            LDD  ,X
    again   TFR  D,Y
            LEAY 1,Y
            CAS  ,X
            BNE  again          ; D already holds the new value

## The small machine

`emu/emu` and `sim/tb_run.sv` are the same machine: 16MB of RAM in 4KB pages, and I/O in page 15.
A program is loaded at `$1000` and starts there.

| Address | |
|---|---|
| `$FF00` | write: print a character |
| `$FF01` | write: end the run; the value is the exit code |
| `$FF20`-`$FF3F`, `$FF80`-`$FF87` | page table, see `rtl/mmr.sv` |

## Not here

- The C compiler (an LLVM backend) is a separate repository: [fr6809-llvm](https://github.com/kinopochan/fr6809-llvm)
- The computer around it (screen, sound, SD card, BASIC) is not part of this repository

## License

[0BSD](LICENSE). Use it for anything, no attribution needed. No warranty.

MC6809 is a product of Motorola. This project is not related to them, and contains nothing of theirs.

---

## 日本語

自作のコンピュータ「どれみ」の心臓として書いた CPU です。どれみの中では、8 個が 51.25MHz で動いています。

- MC6809 の命令は、データシートに載っているものが全部あります。答えは同じですが、かかるサイクル数は違います。古い機械のチップの代わりにではなく、新しく作る機械のための CPU です
- 命令は 32bit ずつ、データは 8bit で、別々の口から出入りします
- 足した命令は 2 つだけです。64KB の外へ手を伸ばす `MMRW` と、CPU を何個も並べるための `CAS`。これ以上は足しません。6809 の味が変わってしまうので

Verilator 5、gcc、Python 3 があれば、`sim/run.sh hello` で見本が動きます。全部の試験は `sim/run.sh` です。
エミュレータは回路を見ずにデータシートから書いてあり、でたらめなプログラムを両方で走らせて、1 バイトの書き込みまで同じかを比べます。

C コンパイラは別のリポジトリ [fr6809-llvm](https://github.com/kinopochan/fr6809-llvm) にあります。64KB を超えるプログラムや配列も、ふつうの C のまま動きます。

ライセンスは [0BSD](LICENSE) です。好きに使ってください。表記も要りません。

RTL、ツール、文書は、きのぽと Claude (Anthropic の AI) が一緒に作りました。
The RTL, tools and documents were made by kinopochan together with Claude, an AI by Anthropic.
