#!/bin/bash
# run.sh -- Verilator の試験
#   run.sh                 全部
#   run.sh hello           見本を、エミュレータと回路の両方で走らせて比べる
#   run.sh prog X.bin      好きなプログラムを回路で走らせる (後ろに +stall=1 や +n=サイクル も書ける)
#   run.sh rand [本数] [最初の種]   乱数の命令列 (既定 40 本、1 本 1.5 万命令。メモリの待ちなし / ありの 2 回ずつ)
#   run.sh irq | wait | cas          割り込み、CWAI / SYNC、CAS
set -e; cd "$(dirname "$0")/.."; mkdir -p sim/obj; O=sim/obj; ng=0
R="rtl/cpu6809_pkg.sv rtl/alu6809.sv rtl/ea_unit.sv rtl/index_writeback.sv rtl/fetch_frontend.sv rtl/core6809.sv"
build() { verilator --binary --timing -j 0 -Wno-fatal -Wno-lint -Wno-style --top-module "tb_$1" -Mdir "$O/$1" -o "tb_$1" $R "${@:2}" "sim/tb_$1.sv" > "$O/$1.log" 2>&1 || { grep %Error "$O/$1.log" | head; exit 1; }; }
hello() {
  [ -x emu/emu ] && [ emu/emu -nt emu/emu.c ] || emu/build.sh; build run rtl/mmr.sv; python3 tools/asm6809.py examples/hello.asm -o $O/hello.bin
  emu/emu $O/hello.bin | tee $O/hello.emu; $O/run/tb_run +bin=$O/hello.bin | grep -v '^- ' > $O/hello.rtl
  if [ "$(grep -v '^\[exit' $O/hello.rtl)" = "$(cat $O/hello.emu)" ]; then echo "OK hello: $(grep '^\[exit' $O/hello.rtl)"; else echo "NG hello"; cat $O/hello.rtl; ng=1; fi
}
direct() { build "$1" sim/memory.sv; python3 tools/asm6809.py sim/$1.asm -o $O/$1.hex > /dev/null; $O/$1/tb_$1 > $O/$1.out; if grep -q PASS $O/$1.out; then echo "OK $1"; else echo "NG $1"; cat $O/$1.out; ng=1; fi; }
one() { python3 sim/rand.py $1 sim/obj/r$1; emu/emu -T -l sim/obj/r$1.log sim/obj/r$1.bin || echo "NG emu"; n=$(wc -l < sim/obj/r$1.log)
  for st in 0 $1; do echo "seed $1 stall $st: $(sim/obj/rand/tb_rand +img=sim/obj/r$1.hex +log=sim/obj/r$1.log +n=$n +stall=$st | grep -E 'OK|NG')"; done; rm -f sim/obj/r$1.*; }; export -f one
rand() {
  [ -x emu/emu ] && [ emu/emu -nt emu/emu.c ] || emu/build.sh; build rand; local c=${1:-40} s=${2:-1}; seq $s $((s + c - 1)) | xargs -P "$(nproc)" -I{} bash -c 'one {}' > $O/rand.out
  grep NG $O/rand.out | head || true; k=$(grep -c ': OK' $O/rand.out || true); if [ "$k" = $((c * 2)) ]; then echo "OK rand: $k runs"; else echo "NG rand: $k / $((c * 2))"; ng=1; fi
}
case "$1" in
  '') emu/build.sh; for t in hello irq wait cas rand; do sim/run.sh $t > $O/$t.all 2>&1 & done; wait      # 並べて走らせる
      for t in hello irq wait cas rand; do grep -v === $O/$t.all; grep -q 'ALL OK' $O/$t.all || ng=1; done;;
  hello) hello;; rand) rand "$2" "$3";; irq|wait|cas) direct "$1";;
  prog) build run rtl/mmr.sv; $O/run/tb_run +bin="$2" "${@:3}" | grep -v '^- ';;
  *) sed -n '2,7p' sim/run.sh; exit 2;;
esac
[ $ng = 0 ] && echo "=== ALL OK ===" || { echo "=== NG ==="; exit 1; }
