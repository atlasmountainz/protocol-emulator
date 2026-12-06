# Hardware build results

From the LibreLane build in CI (`gds` workflow) of the full four-thread design with instruction set version 2: CPU
with ALU, 16 bytes of data memory per thread, a loadable thread schedule and the push-pull mode of the `uio` pads (`PPA`), 256-word ROM with the built-in firmware,
256-word loadable program memory and loader. IHP 130 nm CMOS5L, 8x4 tiles (the size confirmed for the March 2027
shuttle), 20 ns clock (50 MHz).

| | |
|---|---|
| Standard cells (excluding fill and antenna diodes) | 35,696 |
| of which flip-flops | 5,152 (about 4,100 are the loadable program memory, 512 the data memory, and the four threads' other state is about 250) |
| Standard-cell area (excluding fill) | 599,162 µm² (about 598,531 µm² without the antenna diodes) |
| Core area (8x4 tiles) | about 1,208,000 µm², so about 50 % used |
| Setup timing at 20 ns | no violations in any corner (nom_slow 1.08 V 125 C, nom_typ, nom_fast) |
| Hold timing | no violations in any corner |
| Antenna, LVS, DRC, precheck | pass |
| Gate-level simulation of the synthesized netlist | the default cocotb suite (60 tests: the ROM firmware, the instruction set, the fast SPI master, the USB receiver and host, SWD, CAN and three protocols at once) passes (CI `gl_test`) |

## What the push-pull mode cost

`PPA` added 6 flip-flops (one per `uio` pad that can be switched; pads 4 and 5 never can, so synthesis removed their
two) and the logic in front of the pads: 97 cells and about 1,400 µm² more than the build before it (35,599 cells,
597,745 µm²). Timing at 20 ns, antenna, DRC, LVS and the precheck still pass.

## What instruction set version 2 cost

The same design with the original instruction set (version 1: no ALU, no data memory, a fixed schedule) built to
31,911 cells, 4,625 flip-flops, 539,613 µm² (about 45 % of the core), also with no setup or hold violations at 20 ns.
Version 2 added 3,688 cells (+12 %), 521 flip-flops and 57,400 µm² (+11 %): the 512 flip-flops of the data memory with
their read and write multiplexers account for most of it, and the adder, comparators, rotate and logic operations,
the extra branch conditions and the program-counter forwarding path for the faster schedule for the rest. The 20 ns
clock was met without any change to the layout settings.

For comparison, the earlier single-thread design with a 128-word program memory was 16,051 cells and about
272,000 µm² (6x4 tiles). Most of the growth since then is the 256-word program memory.

## What limited the clock

With the 128-word program memory added, the first layout failed setup timing at 20 ns: it only met 25 ns.
The post-route report showed most of the critical path was not logic but a chain of weak buffers fanning
the program counter out to the memory's read multiplexers (thousands of select pins). The fix was one copy
of `PC[6:0]` per instruction bit (`src/pc_rep.v`, marked `keep_hierarchy` so synthesis does not merge the
copies), so each copy drives a single bit slice. The change does not alter any instruction's timing.

Other options that were tried: a 64-word memory (met 20 ns), a slower 25 to 30 ns clock (met timing), and
fetching both candidate next instructions in the same cycle (kept the 128 words but the layout tools did
not finish within the CI time limit).

## Why half the area is empty: a bigger program memory does not route

The core is about half full, so the obvious use of the rest was more program memory. Every address field of the
instruction set is 8 bits, so more than 256 words needs a second page: two new instructions (`JMPF` / `CALLF`, a
spare wide sub-opcode) jump to the address in `A` in another page, the return stack keeps the page, `SPAWN` starts a
thread in its spawner's page, and the loader takes page 1 after the schedule byte, so every existing image loads
unchanged. That version was built and verified (the reference model, the assembler with `.page 1`, the timing
analyzer, 100 + 100 random differential seeds with code in both pages, the pipeline proof, three CPU mutants caught,
and a 380-word example running an SPI target in page 0 with an I2C target and a UART in page 1). It is kept on the
branches `pmem512` and `pmem384`. Neither size made it through the layout:

| Program memory | Utilization after synthesis | After placement and hold repair | Result |
|---|---|---|---|
| 256 words (this design) | 0.40 | about 50 % | passes: timing at 20 ns, DRC, LVS, precheck |
| 384 words (page 1 of 128) | 0.61 | 66 %, then 75 % | global routing congested, detailed routing failed |
| 512 words (two pages of 256) | 0.78 | 81 %, then 96 % | detailed placement checks failed (cells overlap) |

Setup timing was met at 20 ns in both (no violations after placement): the limit is wiring, not logic or speed.
A flip-flop memory read in one clock is a 16-bit-wide multiplexer from every word, and each extra 128 words added
about a fifth of the core in cells and far more than that in wires. The dense way to fill the area is an IHP SRAM
macro. It registers its address on the clock edge and gives the word during the next cycle, which is what the CPU
already does with its registered fetch address (`fa`) and the instruction register (`ir`), so a macro fed with
`fa_next` would keep every instruction's timing; the open questions are the macro's integration in the Tiny
Tapeout flow (power grid, placement) and its access time at 20 ns.

## Earlier build, for reference

Before the move to 8x4 and the 256-word memory, the same four-thread core built at 6x4 with a 128-word loadable
memory: about 18,100 cells, 2,561 flip-flops and 301,600 µm² (about 33 % of that smaller area), also with no
setup or hold violations at 20 ns.
