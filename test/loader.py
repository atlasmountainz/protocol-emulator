# SPDX-License-Identifier: Apache-2.0
"""Testbench side of the program loader (docs/loading.md): drives LOAD / STROBE / data pins."""
import random

from cocotb.triggers import ClockCycles

LOAD = 0x20    # uio[5]
STROBE = 0x10  # uio[4]
RAM_WORDS = 256                # words in page 0 (a program that fits in one page)
PAGE_WORDS = 256
SCHED_BYTE = 2 * RAM_WORDS    # index of the schedule register: the byte after the 512 bytes of page 0
DEFAULT_SCHED = (0, 1, 2, 3)
HALT_WORD = 0xF000


def sched_byte(sched):
    """Pack a schedule (docs/isa.md, 'Timing and the schedule'): slot s is in bits 2s+1:2s.
    Any four values 0..3 are packed, legal or not: the hardware decides what to do with them."""
    assert len(sched) == 4 and all(0 <= t <= 3 for t in sched), f"bad schedule {sched}"
    return sched[0] | sched[1] << 2 | sched[2] << 4 | sched[3] << 6


async def _send_byte(dut, byte, rng):
    dut.ui_in.value = byte
    await ClockCycles(dut.clk, rng.randint(3, 6) if rng else 3)
    dut.uio_in.value = LOAD | STROBE
    await ClockCycles(dut.clk, rng.randint(3, 12) if rng else 3)
    dut.uio_in.value = LOAD
    await ClockCycles(dut.clk, rng.randint(3, 6) if rng else 3)


async def load_program(dut, words, rng=None, sched=None, data=None):
    """Load `words` (low byte of each word first) into the program memory.

    Up to 256 words go into page 0. With `sched` (four thread numbers 0..3, slot 0 first) the page must be
    the full 256 words: one more byte, the 513th (byte index 512), is sent after the 512 bytes of page 0
    with the same strobe sequence, and the chip takes it as the thread schedule, sched[0] | sched[1] << 2 |
    sched[2] << 4 | sched[3] << 6 (an illegal schedule is ignored by the chip, which then keeps the default
    0 1 2 3). Without `sched` the schedule register is not written and keeps its default.
    A program of more than 256 words (assembled with `.page N`) is sent as page 0 (padded to 256 words),
    the schedule byte (the default 0 1 2 3 if `sched` is None) and pages 1, 2, ... up to its last one, each
    padded with HALT to 256 words.
    With `data` (up to 16384 bytes), the program is padded to all 16 pages and the bytes follow: they go into the
    shared data memory from address 0.

    Leaves LOAD high and the CPU held in reset; the caller releases it by lowering LOAD (and
    sets whatever pin values the program should start with). With `rng`, the host is sloppy:
    random setup times and strobe widths, to check that only the strobe's rising edge counts.
    """
    page1 = []
    if data is not None:
        assert len(data) <= 16384
        words = list(words) + [HALT_WORD] * (16 * PAGE_WORDS - len(words))
    if len(words) > PAGE_WORDS:
        assert len(words) <= 16 * PAGE_WORDS
        pages = -(-len(words) // PAGE_WORDS)
        page1 = list(words[PAGE_WORDS:]) + [HALT_WORD] * (pages * PAGE_WORDS - len(words))
        words = words[:PAGE_WORDS]
        if sched is None:
            sched = DEFAULT_SCHED
    assert sched is None or len(words) == RAM_WORDS, \
        "the schedule is byte 512: send the whole 256-word image before it"
    dut.ui_in.value = 0
    dut.uio_in.value = LOAD
    await ClockCycles(dut.clk, 4)
    for w in words:
        for byte in (w & 0xFF, w >> 8):
            await _send_byte(dut, byte, rng)
    if sched is not None:
        await _send_byte(dut, sched_byte(sched), rng)
    for w in page1:
        for byte in (w & 0xFF, w >> 8):
            await _send_byte(dut, byte, rng)
    for byte in data or ():
        await _send_byte(dut, byte, rng)
