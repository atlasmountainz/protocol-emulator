; SPI EEPROM: the chip pretends to be a 16 KB serial EEPROM (like a 25LC128: 14-bit addresses), with its contents in
; the shared data memory. The host can load the contents together with the program, then read and write them over SPI.
; Build the image (CONTENTS is a file of up to 16384 bytes; the thread schedule 0,1,0,1 runs thread 0 every 2 clocks):
;     python3 tools/load_image.py --sched 0,1,0,1 --data CONTENTS build/spi_eeprom firmware/examples/spi_eeprom.asm
; Documentation: docs/examples-spi-eeprom.md. Test: test/test_spi_eeprom.py.
;
; Input pins : 0 = ui[0] SCK, 1 = ui[1] MOSI, 2 = ui[2] CS_N (active low).
; Output pins: 0 = uo[0] MISO (push-pull; low whenever it has nothing to say).
; SPI mode 0 (SCK idles low; both sides sample on the rising edge and change on the falling edge), MSB first.
;
; Commands (the first byte after CS_N falls):
;     0x03 ah al   READ: the bytes at address {ah, al} (ah & 0x3F), {ah, al} + 1, ... for as long as CS_N stays low
;                  (the address wraps from 0x3FFF to 0)
;     0x02 ah al d0 d1 ...   WRITE d0 to {ah, al}, d1 to the next address, ... (only after WREN; every byte that was
;                  received completely is written). Raising CS_N after a WRITE clears the write-enable latch.
;     0x06         WREN: set the write-enable latch
;     0x04         WRDI: clear it
;     0x05         RDSR: the status register, again and again: bit 1 = the write-enable latch, bit 0 (busy) = 0
;     anything else is ignored until CS_N goes high
; A real 25LC128 writes within a 64-byte page and is busy for a few ms afterwards; this one writes every byte at once
; anywhere in the 16 KB and is never busy.
;
; Private data memory (LDM / STM): 0 = status (2 = write enabled, 0 = not), 1 = 1 while a WRITE is in progress,
; 2 and 3 = WRITE's address bytes.
;
; Timing, with thread 0 every 2 clocks (40 ns per instruction): a wait for an SCK edge is a two-instruction loop
; that also watches CS_N, so an edge is seen within 80 ns (+ 40 ns of input synchroniser). The tight spots are the
; first data bit of READ and of RDSR, which must be on MISO before the next rising edge: 8 instructions after the
; last falling edge of the address (READ) or the command (RDSR). For that, READ takes the address low byte in a loop
; of its own that keeps the high byte in X[5:0] (it counts pairs of bits in X[7:6]), so XPTR can load DP the moment the
; last bit is in, and the command is decoded by XOR-ing A with the differences between the command codes.
; test/test_spi_eeprom.py runs SCK at 1 MHz and 500 kHz.

start:
        LDA 0
        STM 0                 ; write latch off
        STM 1                 ; no WRITE in progress
deselect:                     ; CS_N went high (or start-up)
        PIN 0 0               ; MISO low while not selected
        LDM 1
        JZ idle
        LDA 0                 ; the end of a WRITE clears the write-enable latch
        STM 0
        STM 1
idle:
        JPIN 2 1 idle         ; wait for CS_N low
        CALL rx               ; command byte -> A
        XOR 0x05
        JZ c_rdsr             ; RDSR first: its answer starts at once
        XOR 0x06              ; A = cmd ^ 0x03
        JZ c_read
        XOR 0x01              ; A = cmd ^ 0x02
        JZ c_write
        XOR 0x04              ; A = cmd ^ 0x06
        JZ c_wren
        XOR 0x02              ; A = cmd ^ 0x04
        JZ c_wrdi
ignore:                       ; nothing to do until CS_N goes high
        JPIN 2 1 deselect
        JMP ignore

c_wren:
        LDA 2
        STM 0
        JMP ignore
c_wrdi:
        LDA 0
        STM 0
        JMP ignore

c_rdsr:                       ; the status byte, again and again
        LDM 0
        CALL tx
        JMP c_rdsr

c_read:
        CALL rx               ; address high byte
        AND 0x3F
        TAX                   ; X[5:0] = it; X[7:6] counts the 4 pairs of bits of the low byte
ra_hi:                        ; two bits per pass
        JPIN 2 1 deselect
        JPIN 0 0 ra_hi        ; wait for SCK high
        SHL
        INB 1                 ; A[0] = MOSI
ra_lo:
        JPIN 2 1 deselect
        JPIN 0 1 ra_lo        ; wait for SCK low
ra_hi2:
        JPIN 2 1 deselect
        JPIN 0 0 ra_hi2       ; wait for SCK high
        SHL
        INB 1                 ; A[0] = MOSI
        XADD 64               ; one more pair (X[5:0] stays)
ra_lo2:
        JPIN 2 1 deselect
        JPIN 0 1 ra_lo2       ; wait for SCK low
        XCMP 64               ; C = 1 once X[7:6] has wrapped to 0: 8 bits
        JNC ra_hi
        XPTR                  ; DP = {X[5:0], A}
r_loop:
        XLDI                  ; A = the byte at DP, DP + 1
        CALL tx
        JMP r_loop

c_write:
        LDM 0
        JZ ignore             ; write latch off: ignore the rest
        LDA 1
        STM 1                 ; CS_N high will clear the latch
        CALL rx               ; address high byte
        AND 0x3F
        STM 2
        CALL rx               ; address low byte
        STM 3
        LDM 2
        TAX
        LDM 3
        XPTR                  ; DP = {X[5:0], A}
w_loop:
        CALL rx
        XSTI                  ; store the byte at DP, DP + 1
        JMP w_loop

; ---- rx: receive a byte (MSB first) into A; returns after its last falling SCK edge ---------------
; Leaving a CALL by a jump (to deselect) is safe: the return stack is a ring.
rx:
        LDX 8
rx_hi:
        JPIN 2 1 deselect
        JPIN 0 0 rx_hi        ; wait for SCK high
        SHL
        INB 1                 ; A[0] = MOSI
rx_lo:
        JPIN 2 1 deselect
        JPIN 0 1 rx_lo        ; wait for SCK low
        DJNZ rx_hi
        RET

; ---- tx: send A (MSB first) on MISO; called with SCK low, returns after the byte's last falling edge -
tx:
        LDX 8
tx_bit:
        SHL                   ; C = the next bit
        OUTC 0                ; MISO = C (SCK is low)
tx_hi:
        JPIN 2 1 deselect
        JPIN 0 0 tx_hi        ; wait for SCK high (the host samples MISO)
tx_lo:
        JPIN 2 1 deselect
        JPIN 0 1 tx_lo        ; wait for SCK low
        DJNZ tx_bit
        RET
