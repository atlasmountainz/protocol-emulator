#!/usr/bin/env python3
"""Build a program image for the chip's loadable program memory.

Usage: load_image.py [--sched A,B,C,D] [--data FILE] OUT_PREFIX IN1.asm [IN2.asm ...]

Assembles the sources like tools/asm.py (labels are global across files), checks that the
program fits in the program memory (16 pages of 256 words), pads every page up to its last one with HALT,
and writes
  OUT_PREFIX.bin   512 bytes of page 0, in the order the chip expects them (low byte of each word first);
                   with --sched, or when the program has more than one page, a 513th byte follows: the
                   thread schedule (thread owning slot 0,1,2,3; the default 0,1,2,3 if --sched is not given);
                   then 512 bytes for each further page (1, 2, ...) up to the program's last one;
                   with --data, the program is padded to all 16 pages and the bytes of FILE (up to 16384) follow:
                   they go into the shared data memory from address 0
  OUT_PREFIX.hex   256 (or 512) lines of 16-bit hex words, for $readmemh and for inspection
See docs/loading.md for how to send the bytes to the chip.
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import asm  # noqa: E402

PAGE_WORDS = 256
RAM_WORDS = 16 * PAGE_WORDS
HALT_WORD = 0xF000
DEFAULT_SCHED = 0xE4      # 0,1,2,3


def build_image(sources):
    """The words of every page up to the program's last one, each padded with HALT (a multiple of 256 words)."""
    text = "\n".join(Path(s).read_text() for s in sources)
    words, _ = asm.assemble(text)
    if len(words) > RAM_WORDS:
        raise SystemExit(f"program is {len(words)} words; program memory holds {RAM_WORDS}")
    size = max(1, -(-len(words) // PAGE_WORDS)) * PAGE_WORDS
    return words + [HALT_WORD] * (size - len(words))


def image_bytes(words):
    out = bytearray()
    for w in words:
        out += bytes([w & 0xFF, w >> 8])
    return bytes(out)


def sched_byte(text):
    """'0,1,0,2' -> the schedule byte (slot s in bits [2s+1:2s]); rejects illegal schedules."""
    s = [int(v) for v in text.split(",")]
    if len(s) != 4 or any(not 0 <= v <= 3 for v in s):
        raise SystemExit("--sched needs four thread numbers 0..3, e.g. 0,1,0,2")
    if any(s[i] == s[(i + 1) % 4] for i in range(4)):
        raise SystemExit("illegal schedule: a thread may not own two slots that follow each other "
                         "(slot 3 and slot 0 follow each other too)")
    return s[0] | s[1] << 2 | s[2] << 4 | s[3] << 6


def main():
    args = sys.argv[1:]
    sched, data = None, None
    while len(args) >= 2 and args[0] in ("--sched", "--data"):
        if args[0] == "--sched":
            sched = sched_byte(args[1])
        else:
            data = Path(args[1]).read_bytes()
            if len(data) > 16384:
                raise SystemExit(f"--data: {len(data)} bytes; the data memory holds 16384")
        args = args[2:]
    if len(args) < 2:
        raise SystemExit(__doc__)
    prefix, srcs = args[0], args[1:]
    words = build_image(srcs)
    if data is not None:
        words += [HALT_WORD] * (RAM_WORDS - len(words))   # the data bytes follow the 16th page
    if len(words) > PAGE_WORDS and sched is None:
        sched = DEFAULT_SCHED          # page 1 is loaded after the schedule byte
    out = image_bytes(words[:PAGE_WORDS]) + (bytes([sched]) if sched is not None else b"")
    out += image_bytes(words[PAGE_WORDS:]) + (data or b"")
    Path(prefix + ".bin").write_bytes(out)
    Path(prefix + ".hex").write_text("".join(f"{w:04x}\n" for w in words))
    used = sum(1 for w in words if w != HALT_WORD)
    extra = f", schedule byte {sched:#04x}" if sched is not None else ""
    extra += f", {len(data)} data bytes" if data is not None else ""
    print(f"image: {used} of {len(words)} words used{extra} -> {prefix}.bin, {prefix}.hex")


if __name__ == "__main__":
    main()
