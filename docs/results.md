# Hardware build results

From the LibreLane build in CI (`gds` workflow) of the full four-thread design with instruction set version 2: CPU
with ALU, 16 bytes of private data memory per thread, a loadable thread schedule and the push-pull mode of the `uio`
pads (`PPA`), 256-word ROM with the built-in firmware, a **4096-word loadable program memory (16 pages of 256 words)
in an IHP SRAM macro**, a **16 KB data memory shared by all threads in two more SRAM macros**, and the loader. IHP
130 nm CMOS5L, 8x4 tiles (the size confirmed for the March 2027 shuttle), 20 ns clock (50 MHz).

| | |
|---|---|
| Memories | three `RM_IHPSG13_1P_4096x16_c3_bm_bist` SRAM macros from the IHP PDK (4096 x 16 bits, 416.64 x 618.3 µm = 257,609 µm² each): the program memory and the two halves of the shared data memory, 772,826 µm² together |
| Standard cells (excluding fill and antenna diodes) | 11,279 |
| of which flip-flops | 1,086 (512 the private data memories, the rest the four threads' state and pointers, the loader and the pads) |
| Standard-cell area (excluding fill) | 164,328 µm² (164,078 µm² without the antenna diodes) |
| Core area (8x4 tiles) | about 1,208,000 µm²: the macros and the cells together use about 937,000 µm², 78 % |
| Setup timing at 20 ns | no violations in any corner; the slowest corner (nom_slow 1.08 V 125 C) would run at 70.7 MHz |
| Hold timing | no violations in any corner |
| Routing | no DRC violations left after detailed routing |
| Power grid | every shape of VPWR and VGND connected (OpenROAD PSM); worst IR drop 8.6 mV on VPWR, 2.6 mV on VGND |
| Antenna, LVS | pass |
| DRC | the precheck's full KLayout DRC of the final GDS (with the three SRAMs' own layout in it) passes; see below for Magic |
| Precheck | pass |
| Gate-level simulation of the synthesized netlist | the default cocotb suite (66 tests: the ROM firmware, the instruction set, 16 pages, the fast SPI master, the USB receiver and host, SWD, CAN, three protocols at once, the 16 KB SPI EEPROM with all of the data memory loaded) passes with the PDK's simulation model of the SRAM (CI `gl_test`) |
| Formal proofs | the pipeline invariants and thread isolation for all four threads pass on this design (CI `formal`, docs/verification.md section 4) |

The post-route timing report also lists 30 max-slew warnings at the slow corner (1 at the fast one), and a few
max-capacitance warnings; they do not stop the flow, and setup and hold are met with them.

## Two more SRAM macros: 16 KB of shared data memory

With the program memory in one SRAM macro, about a third of the core was in use (34 %: one macro and about 150,000
µm² of cells), and the threads had only 16 bytes of memory each. Two more macros give them 16384 bytes they all
share, read and written with `XLD` / `XST` through a 14-bit pointer per thread (`docs/isa.md`, "Shared data
memory"), and loadable by the host after the program (`docs/loading.md`). That is what a protocol emulator
was missing: the contents of a memory it pretends to be (`firmware/examples/spi_eeprom.asm` is a 16 KB SPI EEPROM),
packet buffers, and tables. The core is now 78 % used: 64 % by the three macros, the rest by the logic, which keeps
the left of the core, under the tile's pins.

The access costs no stall and no new pipeline stage, for the same reason as the program memory: the macros register
the address on the clock edge, and the access is started at the edge between the instruction's fetch and its
execute, when the instruction word and the thread's pointer, `X` and `A` are all already final. The loaded byte comes
out during the execute clock. Bit 13 of the address picks the macro (only that one is enabled), and a flip-flop
remembers which one the last read went to, to pick its output. The logic for all of it is small (about 560 cells:
the four pointers, the address adder, the decode and the output choice); setup timing at the slow corner went from
75.6 MHz (program memory only) to 70.7 MHz.

The memory was added in two steps, 8 KB in one macro and then the second half, and both physical builds passed the
first time: the macros sit side by side 11.5 µm apart at the right of the core (the program memory nearest the
logic), their tops line up so the same two power straps serve all three, and the power script (`src/pdn_cfg.tcl`)
handles a list of macros (72 power bars extended on each, 5,540 via cuts). Magic's DEF-view DRC reports 53 of the
same wide-metal flags as with one macro (`M2.f`, `M3.f`, the macros' abstract drawn as solid Metal2 and Metal3 plates,
now three of them); the precheck's full KLayout DRC of the real layout passes.

## From flip-flops to an SRAM macro

The design before the SRAM macros kept its 256-word program memory in flip-flops (the numbers are below, in "The 256-word
flip-flop build"). That memory was most of the chip: about 4,100 flip-flops plus a 256-to-1 read multiplexer for
each of the 16 bits, and the core was about half full. Bigger flip-flop memories did not route (next section). The
SRAM macro stores 65,536 bits in 257,609 µm², about 4 µm² per bit; the flip-flop memory took roughly 110 µm² per bit
once its multiplexers and wires are counted. So the chip got 16 times the program memory in less area, which left room for the
data memory (above).

The CPU did not need a new pipeline for it. The macro registers its address on the clock edge and gives the word
during the next cycle; the CPU already fetched that way (a registered fetch address `fa`, the word latched into the
instruction register `ir` at the next edge), so the macro is fed `fa_next`, the address `fa` is about to take, and
every instruction keeps its timing to the clock. The macro's worst read time (about 9 ns at the slow corner) fits in
the 20 ns clock with the slack above. Writes come only from the loader, so the macro's single port is never wanted
for a read and a write at once.

Getting the first macro through the Tiny Tapeout flow on CMOS5L took four builds:

1. **The power grid.** On CMOS5L the tile's grid is vertical Metal4 stripes (TopMetal1 above them belongs to the Tiny
   Tapeout top level), and the macro's power pins are vertical Metal4 bars on an 11.24 µm grid, with obstructions
   between them, so no regular stripe pattern lands on them, and LibreLane's usual macro grid (connect Metal4 to the
   vertical layer) is refused because both are Metal4. `src/pdn_cfg.tcl` makes the ordinary grid, then removes it
   over the macro, lays two Metal3 straps (VPWR and VGND) in a channel above it, reaching the grid stripes on the
   side, and extends every power bar that reaches the macro's top edge up across both straps, with Via3 arrays where
   bar and strap are the same net: 72 bars and 1,920 via cuts.
2. **Where the macro sits.** The first full build placed it at the left of the core and detailed routing never
   converged (about 2,000 violations left after 6 hours, the CI limit). The tile's 43 signal pins are all on the top
   edge between x = 30 and 191 µm, right above the macro, so every one of them had to squeeze sideways through the
   power channel, and the router also used gaps in the macro's Metal4 that it could not really use (thousands of
   shorts with the power bars). Moving the macro to the right of the core, away from the pins, and keeping signal
   routing off Metal4 over it (a routing obstruction; its LEF already blocks Metal2 and Metal3) fixed both: the
   routing converged to zero violations in a few minutes. A vertical halo of 20 µm keeps standard cells out of the
   channel above it.
3. **Magic's DRC.** On the full GDS, Magic's DRC spent hours inside the SRAM's own layout. It now runs on the DEF view
   (the macro as its LEF abstract), and the full-layout DRC is the precheck's KLayout run, which passes. Magic's
   DEF-view run reports 13 wide-metal spacing rules (`M2.f`, `M3.f`) at the macro's bottom edge: the abstract draws
   Metal2 and Metal3 as one solid plate over the whole macro, so the wires to its pins look like they are next to a
   400 µm wide plate. The real layout has no such plate, and the KLayout DRC of the real layout passes. The build
   prints Magic's report (step "Magic DRC report").
4. **The precheck's pin check.** The grid stripes under the macro had kept their power pins, which Tiny Tapeout
   rejects because they do not reach the tile's top edge. They are now plain wires without pins (still powered
   through the rails), and the precheck passes.

The whole build (synthesis to GDS) takes 45 to 55 minutes in CI.

## Why the flip-flop memory stopped at 256 words

With the 256-word flip-flop memory the core was about half full, so the obvious use of the rest was more program
memory. Every address field of the instruction set is 8 bits, so more than 256 words needs a second page: two new instructions (`JMPF` / `CALLF`, a
spare wide sub-opcode) jump to the address in `A` in another page, the return stack keeps the page, `SPAWN` starts a
thread in its spawner's page, and the loader takes page 1 after the schedule byte, so every existing image loads
unchanged. That version was built and verified (the reference model, the assembler with `.page 1`, the timing
analyzer, 100 + 100 random differential seeds with code in both pages, the pipeline proof, three CPU mutants caught,
and a 380-word example running an SPI target in page 0 with an I2C target and a UART in page 1); with the SRAM it
became 16 pages. The flip-flop versions are kept on the branches `pmem512` and `pmem384`. Neither size made it
through the layout:

| Program memory | Utilization after synthesis | After placement and hold repair | Result |
|---|---|---|---|
| 256 words (the flip-flop build) | 0.40 | about 50 % | passes: timing at 20 ns, DRC, LVS, precheck |
| 384 words (page 1 of 128) | 0.61 | 66 %, then 75 % | global routing congested, detailed routing failed |
| 512 words (two pages of 256) | 0.78 | 81 %, then 96 % | detailed placement checks failed (cells overlap) |

Setup timing was met at 20 ns in both (no violations after placement): the limit is wiring, not logic or speed.
A flip-flop memory read in one clock is a 16-bit-wide multiplexer from every word, and each extra 128 words added
about a fifth of the core in cells and far more than that in wires. That is what led to the SRAM macro above.

## The 256-word flip-flop build

The build before the SRAM macro, from the LibreLane build in CI (`gds` workflow) of the full four-thread design with instruction set version 2: CPU
with ALU, 16 bytes of data memory per thread, a loadable thread schedule and the push-pull mode of the `uio` pads (`PPA`), 256-word ROM with the built-in firmware,
256-word loadable program memory in flip-flops and loader. IHP 130 nm CMOS5L, 8x4 tiles (the size confirmed for the March 2027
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
copies), so each copy drives a single bit slice. The change does not alter any instruction's timing. (The SRAM
macro has no read multiplexer to fan out to, so `pc_rep.v` is gone in the current design.)

Other options that were tried: a 64-word memory (met 20 ns), a slower 25 to 30 ns clock (met timing), and
fetching both candidate next instructions in the same cycle (kept the 128 words but the layout tools did
not finish within the CI time limit).

## Earlier build, for reference

Before the move to 8x4 and the 256-word memory, the same four-thread core built at 6x4 with a 128-word loadable
memory: about 18,100 cells, 2,561 flip-flops and 301,600 µm² (about 33 % of that smaller area), also with no
setup or hold violations at 20 ns.
