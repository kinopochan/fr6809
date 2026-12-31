; irq.asm - interrupts (sim/tb_irq.sv)
        ORG $0100
        LDX  #$2000
        TFR  X,S          ; S = $2000
        LDX  #$1234       ; sentinel to prove regs survive interrupts
        ANDCC #$EF        ; clear I -> enable IRQ
        ANDCC #$BF        ; clear F -> enable FIRQ
; wait for hardware interrupts (TB drives the lines); each ISR sets a flag
w1      TST  $E0
        BEQ  w1           ; IRQ
w2      TST  $E1
        BEQ  w2           ; FIRQ
w3      TST  $E2
        BEQ  w3           ; NMI
; software interrupts (self-contained)
        SWI               ; -> $E3
        SWI2              ; -> $E4
        SWI3              ; -> $E5
        STX  $E7          ; prove X == $1234 survived everything
; done
        LDA  #$01
        STA  $FF00
spin    BRA  spin

; --- handlers ---
irqh    LDA  #$AA
        STA  $E0
        RTI
firqh   LDA  #$BB
        STA  $E1
        RTI
nmih    LDA  #$CC
        STA  $E2
        RTI
swih    LDA  #$D1
        STA  $E3
        RTI
swi2h   LDA  #$D2
        STA  $E4
        RTI
swi3h   LDA  #$D3
        STA  $E5
        RTI

; --- vectors ---
        ORG $FFF2
        FDB swi3h         ; $FFF2 SWI3
        FDB swi2h         ; $FFF4 SWI2
        FDB firqh         ; $FFF6 FIRQ
        FDB irqh          ; $FFF8 IRQ
        FDB swih          ; $FFFA SWI
        FDB nmih          ; $FFFC NMI
        FDB $0100         ; $FFFE RESET
