# Example: a 16 KB SPI EEPROM

`firmware/examples/spi_eeprom.asm` (88 words, one thread) makes the chip answer like a 16 KB serial EEPROM of the
25LC128 kind. The 16384 bytes it serves are the chip's **shared data memory** (`docs/isa.md`, "Shared data memory"),
and the host can load them together with the program, so the chip can stand in for a configuration EEPROM, a
calibration table or a small boot flash that another board reads at power-up, with whatever contents the test needs,
and change them over SPI.

Without the data-memory SRAM macros the chip could only offer 16 bytes per thread (`i2c_target_regs.asm` has 16
registers); this example needs the 16 KB.

## Pins

| Pin | Signal |
|---|---|
| `ui[0]` | SCK (in) |
| `ui[1]` | MOSI (in) |
| `ui[2]` | CS_N (in, active low) |
| `uo[0]` | MISO (out, push-pull; low when not selected) |

SPI mode 0, MSB first, SCK up to 1 MHz. The image runs with the schedule `0,1,0,1`, so the one thread runs every
2 clocks.

## Commands

| Command | Bytes after it | Answer |
|---|---|---|
| `0x03` READ | address high (bits 5:0 used), address low | the byte at the address, the next one, ... for as long as CS_N stays low (wraps from 0x3FFF to 0) |
| `0x02` WRITE | address high, address low, data ... | writes every complete data byte, at the address and onwards (only after WREN); raising CS_N clears the write-enable latch |
| `0x06` WREN | | sets the write-enable latch |
| `0x04` WRDI | | clears it |
| `0x05` RDSR | | the status register, repeated: bit 1 = write enabled, bit 0 (busy) always 0 |
| anything else | | nothing until CS_N goes high |

Differences from a real 25LC128: a WRITE is not limited to one 64-byte page, it takes no time (the chip is never
busy), and there is no block protection.

## Building and loading

```
python3 tools/load_image.py --sched 0,1,0,1 --data contents.bin build/ee firmware/examples/spi_eeprom.asm
```

`contents.bin` is up to 16384 bytes. The image is page 0 (the program), the schedule byte, pages 1..15 (padded with
`HALT`) and then the data bytes, which the loader writes into the data memory from address 0 (`docs/loading.md`).

## How it works

One thread does everything. `rx` shifts in a byte with `SHL` / `INB` on every rising SCK edge; `tx` shifts one out
with `SHL` / `OUTC` on every falling edge. Every wait loop also watches CS_N, so the frame can end anywhere. READ sets
the pointer with `XPTR` (`DP = {X[5:0], A}`) and then streams with `XLDI` (load and advance); WRITE stores with
`XSTI`.

The tight spot is the gap between the last address bit and the first data bit of READ: after the last falling SCK
edge, the first data bit must be on MISO before the next rising edge, half a clock period later (500 ns at 1 MHz).
So READ receives the address low byte in a loop of its own that keeps the high byte in `X[5:0]` and counts pairs of
bits in `X[7:6]` (two bits per pass, `XADD 64`, done after 4 passes). The moment the last bit is in, `A` and `X` are exactly what `XPTR` needs, and
the first data bit is out 8 instructions (320 ns) after the edge. The command byte is decoded by XOR-ing `A` with the
differences between the command codes (RDSR first, since its answer also starts at once), without saving it.

## Test

`test/test_spi_eeprom.py` (in the default suite, so it also runs on the gate-level netlist) loads the program with
16384 random bytes and checks, against a reference model and through the pins only: READ from address 0, across the
end of the memory, across the boundary between the two data-memory macros (0x1FFF / 0x2000), with address bits above
0x3FFF, and at random places; RDSR; WRITE before WREN (ignored) and after
(also across the end and across the two macros), the latch cleared by the end of a WRITE, WRDI, an unknown command, a WRITE cut off in the
middle of a byte, and 30 random frames at 500 kHz. SCK at 1 MHz passes with the SPI master's CS_N timing moved
through all 8 phases of the clock grid; at 1.14 MHz the first bit of a READ byte comes too late, so 1 MHz is the
limit.
