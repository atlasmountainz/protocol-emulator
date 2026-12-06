# SPDX-License-Identifier: Apache-2.0
"""Three protocols at once from a two-page image (firmware/examples/big.asm, docs/examples-multi.md).

Run with:  cd test && make COCOTB_TEST_MODULES=test_big

The image is 379 words: the SPI target (threads 0 + 1, 252 words) fills page 0, the I2C target with 16 registers
(thread 2) and the UART status line (thread 3) are in page 1. It is loaded through the real pin loader (page 0, the
schedule byte, page 1), and then, all at the same time and through the pins only:
  * the SPI master of test_spi_target.py sends every command, and random frames, and every MISO bit is compared with
    that test's bit-level reference model;
  * the I2C master of i2c_target_bus.py runs register writes and reads against a reference model, with its bus
    checks;
  * every UART frame on uo[1] must sit exactly on the 432-clock bit grid and the lines must read "UP 00", "UP 01", ...
So code in page 1 and code in page 0 run side by side, each exactly as the stand-alone programs do.
"""
import random
import sys
from pathlib import Path

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, RisingEdge

from loader import load_program
import i2c_target_bus as itr
import test_leds_keyboard_midi as lkm
import test_spi_target as spi

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))
from load_image import build_image  # noqa: E402

FIRMWARE = Path(__file__).resolve().parent.parent / "firmware" / "examples" / "big.asm"


async def boot(dut, timing, **master_args):
    task = getattr(dut, "_clk_task", None)
    if task is None or task.done():
        dut._clk_task = cocotb.start_soon(Clock(dut.clk, 20, unit="ns").start())
    dut.ena.value = 1
    dut.ui_in.value = spi.CS_N
    dut.uio_in.value = 0
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 10)
    dut.rst_n.value = 1
    words = build_image([str(FIRMWARE)])
    assert len(words) == 384                       # both pages: 256 + 128 words
    await load_program(dut, words)
    master = spi.SpiMaster(dut, **master_args)     # CS_N high, SCK idle
    dut.uio_in.value = 0b11                        # LOAD low (the program starts); SDA and SCL idle high
    bus = itr.Bus(dut, timing)
    bus.task = cocotb.start_soon(bus.run())
    # uo[1] is low after reset: watch the UART once thread 3 has set the line idle (high), before its first frame
    for _ in range(400):
        await RisingEdge(dut.clk)
        if (int(dut.uo_out.value) >> 1) & 1:
            break
    else:
        raise AssertionError("the UART line never went idle (high)")
    uart = lkm.UartMonitor(dut, 432, pin=1)
    cocotb.start_soon(uart.run())
    await ClockCycles(dut.clk, 100)
    return master, bus, uart


async def i2c_traffic(bus, ref, rng, done):
    n = 0
    while not done[0]:
        op = rng.randrange(3)
        if op == 0:
            await itr.write_check(bus, ref, rng.randrange(16), [rng.randrange(256) for _ in range(rng.randrange(1, 5))])
        elif op == 1:
            await itr.read_check(bus, ref, rng.randrange(1, 5))
        else:
            await itr.set_pointer_read(bus, ref, rng.randrange(16), rng.randrange(1, 4))
        n += 1
    return n


def check_uart(uart, lines_wanted):
    assert not uart.errors, uart.errors[:5]
    text = bytes(uart.bytes).decode("ascii")
    complete = text.split("\r\n")[:-1]
    assert len(complete) >= lines_wanted, repr(text)
    assert complete == [f"UP {i:02X}" for i in range(len(complete))], repr(text)
    return len(complete)


@cocotb.test()
async def test_spi_i2c_uart_at_once(dut):
    """Every SPI command (mode 0, 1 MHz) and 40 random frames, while random I2C traffic at 400 kHz runs and the UART
    sends its status lines."""
    master, bus, uart = await boot(dut, itr.FAST, period=50, mode=0)
    rng, ref_i2c, done = random.Random(7), itr.Regs(), [False]
    traffic = cocotb.start_soon(i2c_traffic(bus, ref_i2c, rng, done))
    ref = spi.Reference()
    await spi.battery(master, ref)
    for n in range(40):
        cmd = rng.choice([0x9F, 0x03, 0x05, rng.randrange(256)])
        data = [cmd] + [rng.randrange(256) for _ in range(rng.randint(0, 8))]
        bits = spi.to_bits(data)
        if rng.random() < 0.3:
            bits = bits[:rng.randint(1, len(bits))]
        await spi.check(master, ref, bits, f"random frame {n}")
    await spi.check_bytes(master, ref, [0x05], 2, "final status")
    while bus.cycle < 300_000:                     # at least two UART lines
        await ClockCycles(dut.clk, 1000)
    done[0] = True
    n_i2c = await traffic
    bus.check(tvd=itr.TVD_FM)
    lines = check_uart(uart, 2)
    dut._log.info(f"SPI: every command + 40 random frames; I2C: {n_i2c} transactions; UART: {lines} lines")


@cocotb.test()
async def test_spi_mode3_with_all_i2c_registers(dut):
    """SPI mode 3 while all 16 I2C registers are written and read back at 100 kHz."""
    master, bus, uart = await boot(dut, itr.STD, period=40, mode=3)
    ref_i2c = itr.Regs()

    async def i2c_all():
        await itr.write_check(bus, ref_i2c, 0, itr.pattern(5))
        await itr.set_pointer_read(bus, ref_i2c, 0, 16)
    task = cocotb.start_soon(i2c_all())
    ref = spi.Reference()
    await spi.battery(master, ref)
    await task
    bus.check(tvd=itr.TVD_SM)
    check_uart(uart, 1)
