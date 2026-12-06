; Three protocols at once from one program image that does not fit in one page (both pages: 256 + 128 words):
;   threads 0 + 1 : SPI target, modes 0 and 3 (firmware/examples/spi_target.asm, unchanged, 252 words): SCK = ui[0],
;                   MOSI = ui[1], CS_N = ui[2], MISO = uo[0]                                            (page 0)
;   thread 2      : I2C target at address 0x2A with 16 read/write registers (the same code as in multi.asm):
;                   SDA = uio[0], SCL = uio[1]                                                           (page 1)
;   thread 3      : UART transmitter, 115200 baud 8N1, a status line "UP xx" about every 2 ms, on uo[1]  (page 1)
; An example of firmware loaded into the program memory after fabrication; it is NOT in the ROM.
; Build the image with:  python3 tools/load_image.py build/big firmware/examples/big.asm
; (default schedule: every thread runs one instruction every 4 clocks = 80 ns). Documentation:
; docs/examples-multi.md. Test: test/test_big.py (RTL).
;
; The SPI target alone fills page 0, so the other two protocols go in page 1. Thread 0 starts in page 0 (as after
; every load), jumps to page 1 with JMPF to SPAWN threads 2 and 3 there (a thread starts in the page of the thread
; that spawns it), and jumps back with JMPF to the SPI target. From then on each thread stays in its own page:
; every jump, branch, CALL and SPAWN inside the three programs is to a label in the same page, which the assembler
; checks. Nothing else had to change: the programs are the stand-alone ones with their labels renamed.
;
; Pins: uo[0] = MISO, uo[1] = UART TX (push-pull); uio[0] = SDA, uio[1] = SCL (open drain, pull-ups on the board).
; Nothing else is driven. uio[5], uio[4] are the loader's.

; ================================================================ page 0
big_start:
        LDA  big_p1
        JMPF big_p1           ; start threads 2 and 3 in page 1, then come back to "start"

; ================================================================ threads 0 + 1: SPI target (spi_target.asm)
; ---- start-up and idle ---------------------------------------------------------------------
start:
        SPAWN 1 ring          ; thread 1 = command counter
idle:
        PIN  0 0              ; MISO low while not selected
idle_w:
        JPIN 2 1 idle_w       ; spin while CS_N is high

; ---- command byte: 8 bits, one JPIN on MOSI per bit, matched against 0x9F, 0x03, 0x05 ---------
        CALL gb
        JPIN 1 0 c0           ; b7 = 0: candidates 0x03 / 0x05
        CALL gb
        JPIN 1 1 u6           ; 0x9F = 1001 1111: b6 must be 0
        CALL gb
        JPIN 1 1 u5           ; b5 = 0
        CALL gb
        JPIN 1 0 u4           ; b4 = 1
        CALL gb
        JPIN 1 0 u3           ; b3 = 1
        CALL gb
        JPIN 1 0 u2           ; b2 = 1
        CALL gb
        JPIN 1 0 u1           ; b1 = 1
        CALL gb
        JPIN 1 0 u0           ; b0 = 1 (the sample is taken a few slots after the 8th rising edge)
; ---- 0x9F: JEDEC ID = C2 20 16, then 0xFF
        RECV                  ; command complete: step the counter (A discarded)
id_l:
        JPIN 2 1 idle
        JPIN 0 1 id_l       ; SCK high: wait for the falling edge
        PIN  0 1              ; launch bit 7
        LDA  0x84             ; 0xC2 << 1: bit 7 is already on the pin
        LDX  7
        CALL sb
; bytes 2 and 3 are started the way table entries are: wait for the last rising edge, launch bit 7
; at once, then hand the other seven to sb (a LDA / LDX / CALL between two bytes would be too slow)
id2:
        JPIN 2 1 idle
        JPIN 0 0 id2
id2_l:
        JPIN 2 1 idle
        JPIN 0 1 id2_l       ; SCK high: wait for the falling edge
        PIN  0 0              ; launch bit 7
        LDA  0x40             ; 0x20 << 1
        LDX  7
        CALL sb
id3:
        JPIN 2 1 idle
        JPIN 0 0 id3
id3_l:
        JPIN 2 1 idle
        JPIN 0 1 id3_l       ; SCK high: wait for the falling edge
        PIN  0 0              ; launch bit 7
        LDA  0x2C             ; 0x16 << 1
        LDX  7
        CALL sb
        JMP  ffl_h
c0:                           ; 0x03 = 0000 0011, 0x05 = 0000 0101: b6..b3 must be 0
        CALL gb
        JPIN 1 1 u6
        CALL gb
        JPIN 1 1 u5
        CALL gb
        JPIN 1 1 u4
        CALL gb
        JPIN 1 1 u3
        CALL gb
        JPIN 1 1 c5           ; b2 = 1: 0x05 candidate
        CALL gb               ; 0x03: b1 = 1
        JPIN 1 0 u1
        CALL gb               ; b0 = 1
        JPIN 1 0 u0
; ---- 0x03: READ. Address byte follows; the low address bits pick the table entry.
        RECV                  ; command complete: step the counter
        LDX  5
a_skip:
        CALL gb
        DJNZ a_skip
        JMP  t_root
c5:                           ; 0x05: b1 = 0, b0 = 1
        CALL gb
        JPIN 1 1 u1
        CALL gb
        JPIN 1 0 u0
; ---- 0x05: status = number of commands seen (this one included), modulo the ring size
        RECV                  ; A = the counter's value (< 64, so bit 7 is 0)
st_l:
        JPIN 2 1 idle
        JPIN 0 1 st_l       ; SCK high: wait for the falling edge
        PIN  0 0              ; launch bit 7
        SHL                   ; drop the bit just launched
        LDX  7
        CALL sb
        JMP  ffl_h

; ---- anything else: consume the remaining command bits (entry u<r> = r more bits), answer 0xFF
u6:
        CALL gb
u5:
        CALL gb
u4:
        CALL gb
u3:
        CALL gb
u2:
        CALL gb
u1:
        CALL gb
u0:
        RECV                  ; command complete: step the counter
un_l:
        JPIN 2 1 idle
        JPIN 0 1 un_l       ; SCK high: wait for the falling edge
        PIN  0 1              ; launch bit 7
        JMP  ffl_h
; 0xFF forever (until CS_N rises). Entered right after a launch, waiting for that bit's rising edge.
ffl_h:
        JPIN 2 1 idle
        JPIN 0 0 ffl_h
ffl_l:
        JPIN 2 1 idle
        JPIN 0 1 ffl_l
        PIN  0 1
        JMP  ffl_h

; ---- gb: wait for the next SCK rising edge (a falling edge first, so mode 3 works too).
; ---- Every wait polls CS_N as well: if it is high the frame is abandoned.
gb:
        JPIN 2 1 idle
        JPIN 0 1 gb           ; SCK high: wait for it to fall
gb_h:
        JPIN 2 1 idle
        JPIN 0 0 gb_h         ; SCK low: wait for it to rise
        RET

; ---- sb: shift the rest of a response byte out on MISO, MSB first, one bit per SCK falling edge.
; ---- In: A = byte (already shifted left once if its bit 7 is on the pin), X = bits left to send.
; ---- The previous bit's rising edge is still pending, so the loop starts by waiting for it: the
; ---- caller's bookkeeping between two bytes runs while the clock is busy, not on the critical path.
sb:
sb_h:
        JPIN 2 1 idle
        JPIN 0 0 sb_h         ; wait for SCK to rise (the master samples MISO now)
        SHL                   ; C = next bit
sb_l:
        JPIN 2 1 idle
        JPIN 0 1 sb_l         ; wait for SCK to fall
        OUTC 0                ; MISO = C: launched on the falling edge
        DJNZ sb_h
        RET                   ; the last bit's rising edge is pending
; ---- READ address decode: the low 3 address bits steer the PC through a tree, one JPIN on
; ---- MOSI per bit, so the address never has to be held in a register.
t_root:
        CALL gb
        JPIN 1 1 t_1
t_0:
        CALL gb
        JPIN 1 1 t_01
t_00:
        CALL gb
        JPIN 1 1 e1_l
        JMP  e0_l
t_01:
        CALL gb
        JPIN 1 1 e3_l
        JMP  e2_l
t_1:
        CALL gb
        JPIN 1 1 t_11
t_10:
        CALL gb
        JPIN 1 1 e5_l
        JMP  e4_l
t_11:
        CALL gb
        JPIN 1 1 e7_l
        JMP  e6_l

; ---- the 8-entry table: entry i = (i*7+3) & 0xFF. Each entry waits for the previous byte's last
; ---- rising edge (e<i>), then launches bit 7 (e<i>_l, where the tree jumps in) and shifts the rest.
; ---- Falling through from entry i to i+1 is the auto-increment.
e0:
        JPIN 2 1 idle
        JPIN 0 0 e0
e0_l:
        JPIN 2 1 idle
        JPIN 0 1 e0_l
        PIN  0 0
        LDA  0x06
        LDX  7
        CALL sb
e1:
        JPIN 2 1 idle
        JPIN 0 0 e1
e1_l:
        JPIN 2 1 idle
        JPIN 0 1 e1_l
        PIN  0 0
        LDA  0x14
        LDX  7
        CALL sb
e2:
        JPIN 2 1 idle
        JPIN 0 0 e2
e2_l:
        JPIN 2 1 idle
        JPIN 0 1 e2_l
        PIN  0 0
        LDA  0x22
        LDX  7
        CALL sb
e3:
        JPIN 2 1 idle
        JPIN 0 0 e3
e3_l:
        JPIN 2 1 idle
        JPIN 0 1 e3_l
        PIN  0 0
        LDA  0x30
        LDX  7
        CALL sb
e4:
        JPIN 2 1 idle
        JPIN 0 0 e4
e4_l:
        JPIN 2 1 idle
        JPIN 0 1 e4_l
        PIN  0 0
        LDA  0x3e
        LDX  7
        CALL sb
e5:
        JPIN 2 1 idle
        JPIN 0 0 e5
e5_l:
        JPIN 2 1 idle
        JPIN 0 1 e5_l
        PIN  0 0
        LDA  0x4c
        LDX  7
        CALL sb
e6:
        JPIN 2 1 idle
        JPIN 0 0 e6
e6_l:
        JPIN 2 1 idle
        JPIN 0 1 e6_l
        PIN  0 0
        LDA  0x5a
        LDX  7
        CALL sb
e7:
        JPIN 2 1 idle
        JPIN 0 0 e7
e7_l:
        JPIN 2 1 idle
        JPIN 0 1 e7_l
        PIN  0 0
        LDA  0x68
        LDX  7
        CALL sb
        JMP  e0

; ---- Thread 1: the command counter. Its program counter IS the count: it walks a ring of
; ---- 'LDA n / SEND' pairs, and the one-byte channel always holds the NEXT count value.
; ---- The worker RECVs once per completed command, which lets the ring advance by one.
ring:
        LDA  1
        SEND
        LDA  2
        SEND
        LDA  3
        SEND
        LDA  4
        SEND
        LDA  5
        SEND
        LDA  6
        SEND
        LDA  7
        SEND
        LDA  8
        SEND
        LDA  9
        SEND
        LDA  10
        SEND
        LDA  11
        SEND
        LDA  12
        SEND
        LDA  13
        SEND
        LDA  14
        SEND
        LDA  15
        SEND
        LDA  16
        SEND
        LDA  17
        SEND
        LDA  18
        SEND
        LDA  19
        SEND
        LDA  20
        SEND
        LDA  21
        SEND
        LDA  22
        SEND
        LDA  23
        SEND
        LDA  24
        SEND
        LDA  25
        SEND
        LDA  26
        SEND
        LDA  27
        SEND
        LDA  28
        SEND
        LDA  29
        SEND
        LDA  30
        SEND
        LDA  31
        SEND
        LDA  0
        SEND
        JMP  ring

; ================================================================ page 1
.page 1
big_p1:
        SPAWN 2 i2c_start     ; started from page 1, so they run in page 1
        SPAWN 3 u_start
        LDA  start
        JMPF start            ; thread 0 goes back to page 0: the SPI target

; ================================================================ thread 2: I2C target, 16 registers
i2c_start:
        LDX  0                ; pointer = 0
; ---- i2c_idle: wait for a START (SDA falls while SCL is high). Also the place to go after a STOP or a NACK.
i2c_idle:
        JPIN 9 0 i2c_idle         ; SCL low: nothing can happen
        JPIN 8 0 i2c_i_lo         ; SCL high and SDA low
i2c_i_hi:
        JPIN 9 0 i2c_idle         ; SCL high and SDA high: wait for SDA to fall
        JPIN 8 1 i2c_i_hi
        JPIN 9 0 i2c_idle         ; re-check: SCL fell as well, so SDA only started the next data bit

; ---- address phase, after a START: eight bits into A, then compare
i2c_a_phase:
        LDA  1                ; sentinel in bit 0: shifted out into C after the 8th bit
        CALL i2c_rx_loop
        XOR  0x54             ; 0x2A << 1 | W: zero for the write address
        JZ   i2c_a_wr
        DEC                   ; 0x55 (read) -> zero
        JZ   i2c_a_rd
        JMP  i2c_idle             ; not our address: leave SDA alone = NACK
i2c_i_lo:
        JPIN 9 0 i2c_idle         ; SCL high and SDA low: wait for SDA to rise (a STOP)
        JPIN 8 0 i2c_i_lo
        JMP  i2c_i_hi

; ---- write: the first byte is the pointer, then data bytes until STOP or a repeated START
i2c_a_wr:
        CALL i2c_ack
        ODRV 0 1
        CALL i2c_rx_byte          ; pointer byte
        TAX                   ; X = pointer (the memory only looks at its low 4 bits)
        CALL i2c_ack
        ODRV 0 1
i2c_w_loop:
        CALL i2c_rx_byte          ; data byte
        STMX 0                ; reg[pointer] = byte
        XADD 1                ; pointer + 1
        CALL i2c_ack
        ODRV 0 1
        JMP  i2c_w_loop

; ---- read: send reg[pointer], reg[pointer + 1], ... until the master NACKs
i2c_a_rd:
        JPIN 9 1 i2c_a_rd         ; wait for SCL low (the 8th bit is over)
        ODRV 0 0              ; ACK the address
        LDMX 0                ; A = first register
        XADD 1
i2c_a_rh:
        JPIN 9 0 i2c_a_rh         ; the ACK clock: SCL high ...
i2c_a_rl:
        JPIN 9 1 i2c_a_rl         ; ... and low again: bit 7 follows at once
i2c_rd_bits:
        CALL i2c_txbit
        CALL i2c_txbit
        CALL i2c_txbit
        CALL i2c_txbit
        CALL i2c_txbit
        CALL i2c_txbit
        CALL i2c_txbit
        CALL i2c_txbit
        ODRV 0 1              ; release SDA: the master's ACK / NACK
i2c_rd_a:
        JPIN 9 0 i2c_rd_a         ; SCL high
        JPIN 8 1 i2c_idle         ; SDA high = NACK: that was the last byte, wait for STOP / START
        LDMX 0                ; ACK: the next register, loaded while the ACK clock finishes
        XADD 1
i2c_rd_w:
        JPIN 9 1 i2c_rd_w         ; SCL low: the next byte starts
        JMP  i2c_rd_bits

; ---- i2c_txbit: send the next bit of A (MSB first); SDA changes right after SCL fell, returns after the next fall
i2c_txbit:
        SHL                   ; C = next bit
        ODRVC 0               ; SDA = C: low if 0, released if 1
i2c_tb_h:
        JPIN 9 0 i2c_tb_h         ; SCL high
i2c_tb_l:
        JPIN 9 1 i2c_tb_l         ; SCL low
        RET

; ---- i2c_rx_byte: SCL is low (an ACK bit has just ended). Returns with A = the next byte. Bit 7 is where a STOP or a
; ---- (repeated) START can appear: SDA changes while SCL is high. A change that is followed by SCL falling at once
; ---- is only the next data bit (re-checked). STOP leaves via i2c_idle, START via the address phase (the call is
; ---- simply abandoned: the 4-entry return stack is circular).
i2c_rx_byte:
i2c_r7:
        JPIN 9 0 i2c_r7           ; wait for SCL high
        JPIN 8 1 i2c_r7_hi
i2c_r7_lo:
        JPIN 9 0 i2c_r7_d0        ; bit 7 = 0: SCL fell
        JPIN 8 1 i2c_r7_stp       ; SDA rose
        JMP  i2c_r7_lo
i2c_r7_stp:
        JPIN 9 0 i2c_r7_d0
        JMP  i2c_idle             ; STOP
i2c_r7_hi:
        JPIN 9 0 i2c_r7_d1        ; bit 7 = 1: SCL fell
        JPIN 8 0 i2c_r7_sta       ; SDA fell
        JMP  i2c_r7_hi
i2c_r7_sta:
        JPIN 9 0 i2c_r7_d1
        JMP  i2c_a_phase          ; (repeated) START
i2c_r7_d0:
        LDA  2                ; bit 7 and the sentinel one place above it
        JMP  i2c_rx_loop
i2c_r7_d1:
        LDA  3
; ---- i2c_rx_loop: A holds the bits so far under a sentinel 1; every pass shifts one more bit in at the bottom.
; ---- The pass whose SHL pushes the sentinel out (C = 1) is the one for the last bit.
i2c_rx_loop:
        SHL
        CALL i2c_bitclk           ; wait for the next rising edge of SCL
        INB  8                ; A[0] = SDA
        JNC  i2c_rx_loop
        RET

; ---- i2c_ack: after the 8th bit, wait for SCL low, pull SDA low for the 9th clock pulse, return when SCL is low again
; ---- (the caller releases SDA)
i2c_ack:
        JPIN 9 1 i2c_ack
        ODRV 0 0
i2c_ack_h:
        JPIN 9 0 i2c_ack_h
i2c_ack_l:
        JPIN 9 1 i2c_ack_l
        RET

; ---- i2c_bitclk: wait for SCL low, then for SCL high: returns just after a rising edge
i2c_bitclk:
        JPIN 9 1 i2c_bitclk
i2c_bc_h:
        JPIN 9 0 i2c_bc_h
        RET

; ================================================================ thread 3: UART status line (TX on uo[1])
; MEM[0] = the counter. Every line is "UP xx" CR LF. Per bit: SHR, OUTC, WAIT 104, DJNZ = 108 turns = 432 clocks.
u_start:
        PIN  1 1              ; TX idles high (uo[1] is low after reset, unlike uo[0])
        WAIT 107              ; one bit time of idle line before the first start bit
u_line:
        LDA  0x55             ; 'U'
        CALL u_send
        LDA  0x50             ; 'P'
        CALL u_send
        LDA  0x20             ; ' '
        CALL u_send
        LDM  0
        SWAP
        CALL u_hex            ; high digit
        LDM  0
        CALL u_hex            ; low digit
        LDA  0x0D
        CALL u_send
        LDA  0x0A
        CALL u_send
        LDM  0
        INC
        STM  0
        WAIT 4095             ; about 1.3 ms of idle line between status lines
        JMP  u_line

u_hex:                        ; send the low nibble of A as a hex digit
        AND  0x0F
        CMP  10
        JC   u_dig
        ADD  7                ; 'A'..'F'
u_dig:  ADD  0x30
u_send:                       ; send A (LSB first); A and X are destroyed
        PIN  1 0              ; start bit
        LDX  8
        WAIT 104
u_bit:  SHR
        OUTC 1
        WAIT 104
        DJNZ u_bit
        NOP
        PIN  1 1              ; stop bit
        WAIT 104
        RET
