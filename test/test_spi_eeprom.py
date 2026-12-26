# SPDX-License-Identifier: Apache-2.0
"""The 16 KB SPI EEPROM (firmware/examples/spi_eeprom.asm, docs/examples-spi-eeprom.md): the shared data memory.

Run with:  cd test && make COCOTB_TEST_MODULES=test_spi_eeprom

The program is loaded with the schedule 0,1,0,1 and all 16384 bytes of random contents (after the 16 program pages,
docs/loading.md). Then an SPI master (mode 0) reads and writes them, through the pins only, against a reference
model: READ at the first and last addresses, across the wrap from 0x3FFF to 0, across the boundary between the
two data-memory macros (0x1FFF / 0x2000) and at random places, RDSR, WRITE
without and with WREN (also across the wrap), the latch cleared by the end of a WRITE, WRDI, unknown commands,
and a frame cut off in the middle of a byte.
"""
import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles

from loader import load_program
import test_spi_target as spi
from test_spi_target import SpiMaster, to_bits, to_bytes

import sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))
from load_image import build_image  # noqa: E402

FIRMWARE = Path(__file__).resolve().parent.parent / "firmware" / "examples" / "spi_eeprom.asm"
READ, WRITE, RDSR, WREN, WRDI = 0x03, 0x02, 0x05, 0x06, 0x04


class Eeprom:
    """Reference model of the firmware's behaviour (see the comment at the top of spi_eeprom.asm)."""

    def __init__(self, contents):
        self.mem = bytearray(contents)
        self.wel = 0

    def frame(self, tx):
        """The bytes the chip sends back for the bytes `tx` (one CS_N-low frame of whole bytes)."""
        out = [0] * len(tx)
        if not tx:
            return out
        cmd = tx[0]
        if cmd == RDSR:
            out[1:] = [2 * self.wel] * (len(tx) - 1)
        elif cmd == READ and len(tx) >= 3:
            a = ((tx[1] & 0x3F) << 8) | tx[2]
            for i in range(3, len(tx)):
                out[i] = self.mem[(a + i - 3) & 0x3FFF]
        elif cmd == WRITE and self.wel:
            if len(tx) >= 3:
                a = ((tx[1] & 0x3F) << 8) | tx[2]
                for i in range(3, len(tx)):
                    self.mem[(a + i - 3) & 0x3FFF] = tx[i]
            self.wel = 0                       # the end of a WRITE clears the latch
        elif cmd == WREN:
            self.wel = 1
        elif cmd == WRDI:
            self.wel = 0
        return out


async def boot(dut, contents, period):
    cocotb.start_soon(Clock(dut.clk, 20, unit="ns").start())
    dut.ena.value = 1
    dut.ui_in.value = spi.CS_N
    dut.uio_in.value = 0
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 10)
    dut.rst_n.value = 1
    await load_program(dut, build_image([str(FIRMWARE)]), sched=(0, 1, 0, 1), data=contents)
    master = SpiMaster(dut, period=period, mode=0)   # CS_N high, SCK low
    dut.uio_in.value = 0                             # LOAD low: the program starts
    await ClockCycles(dut.clk, 50)
    return master


async def xfer(master, ref, tx, what):
    rx = to_bytes(await master.frame(to_bits(tx)))
    want = ref.frame(tx)
    assert rx == want, f"{what}: sent {bytes(tx).hex()} got {bytes(rx).hex()} want {bytes(want).hex()}"
    assert master.miso() == 0, f"{what}: MISO not low after the frame"
    return rx


async def battery(master, ref, rng):
    await xfer(master, ref, [RDSR, 0, 0], "status after start-up")
    await xfer(master, ref, [READ, 0, 0] + [0] * 8, "read from 0")
    await xfer(master, ref, [READ, 0x3F, 0xFC] + [0] * 8, "read across the end (0x3FFF -> 0)")
    await xfer(master, ref, [READ, 0x1F, 0xFD] + [0] * 6, "read across the two macros (0x1FFF -> 0x2000)")
    await xfer(master, ref, [READ, 0xE5, 0x31] + [0] * 3, "address high bits above 0x3F are ignored")
    for n in range(6):
        await xfer(master, ref, [READ, rng.randrange(256), rng.randrange(256)] + [0] * rng.randint(1, 6),
                   f"random read {n}")
    await xfer(master, ref, [WRITE, 0x00, 0x10, 0xAA, 0x55], "write without WREN (ignored)")
    await xfer(master, ref, [READ, 0x00, 0x10, 0, 0], "read back: unchanged")
    await xfer(master, ref, [WREN], "WREN")
    await xfer(master, ref, [RDSR, 0], "status: write enabled")
    await xfer(master, ref, [WRITE, 0x3F, 0xFE, 0x11, 0x22, 0x33, 0x44], "write across the end")
    await xfer(master, ref, [RDSR, 0, 0], "status: the write cleared the latch")
    await xfer(master, ref, [READ, 0x3F, 0xFD, 0, 0, 0, 0, 0, 0], "read back across the end")
    await xfer(master, ref, [WREN], "WREN")
    await xfer(master, ref, [WRITE, 0x1F, 0xFF, 0x5A, 0xA5], "write across the two macros")
    await xfer(master, ref, [READ, 0x1F, 0xFE, 0, 0, 0, 0], "read back across the two macros")
    await xfer(master, ref, [WREN], "WREN")
    await xfer(master, ref, [WRDI], "WRDI")
    await xfer(master, ref, [RDSR, 0], "status: write disabled")
    await xfer(master, ref, [0x9F, 0, 0], "unknown command: nothing")
    for n in range(4):
        a, data = rng.randrange(0x4000), [rng.randrange(256) for _ in range(rng.randint(1, 5))]
        await xfer(master, ref, [WREN], "WREN")
        await xfer(master, ref, [WRITE, a >> 8, a & 0xFF] + data, f"random write {n}")
        await xfer(master, ref, [READ, a >> 8, a & 0xFF] + [0] * (len(data) + 1), f"read back {n}")


@cocotb.test()
async def test_eeprom_1mhz(dut):
    """Every command at 1 MHz SCK, against the reference, with all 16 KB loaded."""
    rng = random.Random(1)
    contents = bytes(rng.randrange(256) for _ in range(16384))
    master = await boot(dut, contents, period=50)
    ref = Eeprom(contents)
    await battery(master, ref, rng)
    # A frame cut off after 4 bits of a data byte: the byte is not written, and the latch is still cleared.
    await xfer(master, ref, [WREN], "WREN")
    bits = to_bits([WRITE, 0x01, 0x00, 0x77]) + [1, 0, 1, 1]
    await master.frame(bits)
    ref.mem[0x100] = 0x77
    ref.wel = 0
    await xfer(master, ref, [READ, 0x01, 0x00, 0, 0], "partial byte not written")
    await xfer(master, ref, [RDSR, 0], "status after the cut-off write")


@cocotb.test()
async def test_eeprom_500khz_random(dut):
    """Random frames at 500 kHz SCK, against the reference."""
    rng = random.Random(2)
    contents = bytes(rng.randrange(256) for _ in range(16384))
    master = await boot(dut, contents, period=100)
    ref = Eeprom(contents)
    for n in range(30):
        cmd = rng.choice([READ, READ, READ, WRITE, WRITE, RDSR, WREN, WREN, WRDI, rng.randrange(256)])
        tx = [cmd] + [rng.randrange(256) for _ in range(rng.randint(0, 7))]
        if cmd == READ:
            tx[3:] = [0] * (len(tx) - 3)
        await xfer(master, ref, tx, f"frame {n}")
