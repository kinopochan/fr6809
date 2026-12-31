; wait.asm - CWAI and SYNC (sim/tb_wait.sv)
        ORG $0100
        LDX  #$2000
        TFR  X,S
; --- CWAI #$EF: enable IRQ, stack, wait; TB asserts irq -> serviced ---
        CWAI #$EF
        LDA  #$5A
        STA  $E1          ; proves CWAI resumed after the IRQ
; --- SYNC while IRQ is masked: must fall through (no service) on the line ---
        ORCC #$10         ; set I (mask IRQ)
        LDA  #$01
        STA  $E4          ; flag: masked & ready for SYNC test
        SYNC              ; TB asserts irq; masked -> just continue
        LDA  #$77
        STA  $E2          ; proves SYNC fell through
; --- done ---
        LDA  #$01
        STA  $FF00
spin    BRA  spin

irqh    LDA  #$A5
        STA  $E0
        INC  $E3          ; count IRQ servicings (must be exactly 1)
        RTI

        ORG $FFF8
        FDB  irqh         ; IRQ vector
        ORG $FFFE
        FDB  $0100
