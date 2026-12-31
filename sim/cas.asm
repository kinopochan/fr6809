; cas.asm -- CAS ($15) の試験プログラム (sim/tb_cas.sv が読む)。org $0000、リセットで $0000 から
; 結果は $2000- に書き、最後に $20FF に $5A を書く。

        org     $0000
start   lds     #$8000
; T1: 成功。[$1000]=$1234、D=$1234、Y=$ABCD → [$1000]=$ABCD、Z=1
        ldx     #$1000
        ldd     #$1234
        std     ,x
        ldy     #$ABCD
        cas     ,x
        tfr     cc,a
        sta     $2000           ; T1 の CC
        ldd     ,x
        std     $2002           ; → $ABCD
; T2: 失敗。[$1000]=$ABCD、D=$1111 → D=$ABCD、Z=0、メモリはそのまま
        ldd     #$1111
        ldy     #$5555
        cas     ,x
        pshs    cc
        std     $2004           ; → $ABCD (D に今の値)
        puls    a
        sta     $2006           ; T2 の CC (C=1: $1111 < $ABCD)
        ldd     $1000
        std     $2008           ; → $ABCD (書いていない)
; T3: 5bit オフセット。U=$1100、[$1104]=$0007 → $0008
        ldu     #$1100
        ldd     #$0007
        std     4,u
        ldy     #$0008
        cas     4,u
        ldd     4,u
        std     $200A           ; → $0008
; T4: やり直しのループで [$1200] に 1 を 10 回足す
        ldx     #$1200
        ldd     #0
        std     ,x
        lda     #10
        sta     $2010           ; 回数 (LEAU は Z を変えないので U では数えない)
cnt     ldd     ,x
loop    tfr     d,y
        leay    1,y
        cas     ,x
        bne     loop
        dec     $2010
        bne     cnt
        ldd     ,x
        std     $200C           ; → $000A
; T5: 拡張間接 [$1302] (ポインタ → $1300)
        ldd     #$4321
        std     $1300
        ldd     #$1300
        std     $1302
        ldd     #$4321
        ldy     #$0BEE
        cas     [$1302]
        ldd     $1300
        std     $200E           ; → $0BEE
        lda     #$5A
        sta     $20FF           ; 終わり
done    bra     done
