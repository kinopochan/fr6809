; hello.asm -- the smallest machine (sim/tb_run.sv, emu/emu.c): $FF00 prints a character, $FF01 ends the run
PUTC    EQU  $FF00
EXIT    EQU  $FF01
        ORG  $1000
start   LDS  #$F000
        LEAX hello,PCR
        BSR  puts
        LDD  #0              ; print the squares of 0 to 9
loop    PSHS B
        TFR  B,A
        MUL
        BSR  putdec
        LDA  #$20
        STA  PUTC
        PULS B
        INCB
        CMPB #10
        BNE  loop
        LDA  #10
        STA  PUTC
        CLR  EXIT

puts    LDA  ,X+
        BEQ  done
        STA  PUTC
        BRA  puts
done    RTS

putdec  CLRA                 ; B in decimal, up to 99
tens    CMPB #10
        BLO  units
        SUBB #10
        INCA
        BRA  tens
units   TSTA
        BEQ  one
        ADDA #'0
        STA  PUTC
one     ADDB #'0
        STB  PUTC
        RTS

hello   FCC  "Hello from FR6809"
        FCB  10,0
