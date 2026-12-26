#!/usr/bin/env python3
"""Tiny assembler for the protocol-emulator CPU.

Usage: asm.py OUT.v IN1.asm [IN2.asm ...]   (see tools/build_rom.sh)

Syntax: one instruction per line, `;` starts a comment, `label:` defines a label.
Numbers are decimal or 0x-hex. See docs/isa.md for the instruction set (version 2: ALU, conditional
branches, data memory, JMPA/CALLA/RETL, wide pin ops, JMPF/CALLF, the shared data memory XLD/XST/...).

Pages: the loadable program memory has 16 pages of 256 words (4096 words). `.page N` on a line of its own
starts page N (address 256 * N; the rest of the page before is filled with HALT; pages go forward). Every address field is 8 bits and a
thread runs inside its current page, so a jump, branch, DJNZ, CALL, JPIN or SPAWN must name a label in
the page it is in (the assembler checks this). A label used as an 8-bit value (LDA, RETL, ...) gives
its address within its page, for JMPA / CALLA / JMPF / CALLF. `JMPF` / `CALLF` take the page: a
number, or a label (its page), e.g. `LDA far_label` then `JMPF far_label`.
"""
import sys

ROM_DEPTH = 256   # the ROM: one page, 8-bit program counter
PAGE = 256        # words per page of the loadable program memory
PAGES = 16
RAM_DEPTH = PAGE * PAGES   # 4096 words
HALT_WORD = 0xF000

# mnemonic -> (opcode, operand names)
OPS = {
    "NOP":  (0xF, []),                      # extended family, sub-opcode 4
    "PIN":  (0x1, ["pin", "val"]),          # drive one output pin
    "OUT":  (0x2, ["imm8"]),                # drive all 8 output pins
    "WAIT": (0x3, ["n"]),                   # take 1+n cycles in total
    "JMP":  (0x4, ["addr"]),
    "JPIN": (0x5, ["pin", "val", "addr"]),  # jump if input pin == val (val=0 uses opcode 0x0)
    "LDA":  (0x6, ["imm8"]),
    "SHR":  (0x7, []),                      # C = A[0]; A >>= 1
    "OUTC": (0x8, ["pin"]),                 # output pin = C
    "LDX":  (0x9, ["imm8"]),
    "DJNZ": (0xA, ["addr"]),                # X -= 1; jump if X != 0
    "IN":   (0xB, []),                      # A = input pins [7:0]
    "SHL":  (0xC, []),                      # C = A[7]; A <<= 1
    "INB":  (0xD, ["pin"]),                 # A[0] = input pin
    "CALL": (0xE, ["addr"]),                # push return address, jump
    # extended family (opcode 0xF, sub-opcode in bits 11:8)
    "HALT": (0xF, []),                      # stop until reset
    "RET":  (0xF, []),                      # pop return address, jump
    "ODRV": (0xF, ["pin", "val"]),          # open-drain pin: val=0 pull low, val=1 release
    "ODRVC": (0xF, ["pin"]),                # open-drain pin: pull low if C=0, release if C=1
    "SEND": (0xF, []),                      # channel: send A (blocks while the channel is full)
    "RECV": (0xF, []),                      # channel: A = received byte (blocks while empty)
    "SPAWN": (0xF, ["thread", "addr"]),     # start thread 1..3 at addr
    # ---- ISA v2 (docs/isa.md): every one of these sits in bits that v1 ignored ----
    # conditional branches: opcode 0x4 with a condition in bits 11:8 (JMP is condition 0)
    "JC":   (0x4, ["addr"]),                # jump if C == 1
    "JNC":  (0x4, ["addr"]),                # jump if C == 0
    "JZ":   (0x4, ["addr"]),                # jump if A == 0
    "JNZ":  (0x4, ["addr"]),                # jump if A != 0
    "JMI":  (0x4, ["addr"]),                # jump if A[7] == 1
    "JPL":  (0x4, ["addr"]),                # jump if A[7] == 0
    "JEQ":  (0x4, ["addr"]),                # jump if A == X
    "JNE":  (0x4, ["addr"]),                # jump if A != X
    # accumulator with an immediate: opcode 0x6 with the operation in bits 11:8 (LDA is 0)
    "ADD":  (0x6, ["imm8"]),                # {C, A} = A + imm8
    "SUB":  (0x6, ["imm8"]),                # A -= imm8; C = borrow
    "AND":  (0x6, ["imm8"]),
    "OR":   (0x6, ["imm8"]),
    "XOR":  (0x6, ["imm8"]),
    "CMP":  (0x6, ["imm8"]),                # C = (A < imm8)
    "ADC":  (0x6, ["imm8"]),                # {C, A} = A + imm8 + C
    "SBC":  (0x6, ["imm8"]),                # A = A - imm8 - C; C = borrow
    # accumulator / X without an operand: opcode 0x7 with the function in bits 11:8 (SHR is 0)
    "ROR":  (0x7, []),                      # rotate right through C
    "ROL":  (0x7, []),                      # rotate left through C
    "INC":  (0x7, []),
    "DEC":  (0x7, []),
    "NOT":  (0x7, []),
    "CMPX": (0x7, []),                      # C = (A < X)
    "SWAP": (0x7, []),                      # swap the nibbles of A
    "TAX":  (0x7, []),                      # X = A
    "TXA":  (0x7, []),                      # A = X
    "XCHG": (0x7, []),                      # exchange A and X
    "ADDX": (0x7, []),                      # {C, A} = A + X
    "SUBX": (0x7, []),                      # A -= X; C = borrow
    "ANDX": (0x7, []),
    "ORX":  (0x7, []),
    "XORX": (0x7, []),
    # X with an immediate: opcode 0x9 with the operation in bits 11:8 (LDX is 0)
    "XADD": (0x9, ["imm8"]),                # X += imm8
    "XCMP": (0x9, ["imm8"]),                # C = (X < imm8)
    # wide pin access: opcode 0xB with the function in bits 11:8 (IN is 0)
    "INH":  (0xB, []),                      # A = input pins [15:8]
    "OUTA": (0xB, []),                      # output pins = A
    "ODRVA": (0xB, []),                     # open-drain pads = A (0 pulls low, 1 releases)
    "PPA":   (0xB, []),                     # push-pull mode of the uio pads = A (pads 4, 5 never)
    # shared 16 KB data memory (opcode 0xB, functions 6..10): every thread has a 14-bit pointer DP
    "XLD":   (0xB, []),                     # A = XMEM[DP]
    "XLDI":  (0xB, []),                     # A = XMEM[DP]; DP += 1
    "XLDX":  (0xB, []),                     # A = XMEM[DP + X]
    "XLDXI": (0xB, []),                     # A = XMEM[DP + X]; DP += 1
    "XST":   (0xB, []),                     # XMEM[DP] = A
    "XSTI":  (0xB, []),                     # XMEM[DP] = A; DP += 1
    "XSTX":  (0xB, []),                     # XMEM[DP + X] = A
    "XSTXI": (0xB, []),                     # XMEM[DP + X] = A; DP += 1
    "XPTR":  (0xB, []),                     # DP = {X[5:0], A}
    "XADV":  (0xB, ["imm8"]),               # DP += imm8
    "XPL":   (0xB, []),                     # A = DP[7:0]
    "XPH":   (0xB, []),                     # A = DP[13:8]
    # data memory and computed jumps (extended family)
    "LDM":  (0xF, ["off"]),                 # A = MEM[off]
    "STM":  (0xF, ["off"]),                 # MEM[off] = A
    "LDMX": (0xF, ["off"]),                 # A = MEM[(X + off) & 15]
    "STMX": (0xF, ["off"]),                 # MEM[(X + off) & 15] = A
    "JMPA": (0xF, []),                      # PC = A
    "CALLA": (0xF, []),                     # push PC+1; PC = A
    "RETL": (0xF, ["imm8"]),                # A = imm8; return
    "JMPF": (0xB, ["page"]),                # page = p (0..15); PC = A (jump to another page)
    "CALLF": (0xB, ["page"]),               # push {page, PC+1}; page = p; PC = A
}

# Sub-operation field (bits 11:8) of the v2 mnemonics that share an opcode with a v1 one.
COND = {"JMP": 0, "JC": 1, "JNC": 2, "JZ": 3, "JNZ": 4, "JMI": 5, "JPL": 6, "JEQ": 7, "JNE": 8}
ACC_IMM = {"LDA": 0, "ADD": 1, "SUB": 2, "AND": 3, "OR": 4, "XOR": 5, "CMP": 6, "ADC": 7, "SBC": 8}
ACC_X = {"SHR": 0, "ROR": 1, "ROL": 2, "INC": 3, "DEC": 4, "NOT": 5, "CMPX": 6, "SWAP": 7,
         "TAX": 8, "TXA": 9, "XCHG": 10, "ADDX": 11, "SUBX": 12, "ANDX": 13, "ORX": 14, "XORX": 15}
X_IMM = {"LDX": 0, "XADD": 1, "XCMP": 2}
WIDE_PIN = {"IN": 0, "INH": 1, "OUTA": 2, "ODRVA": 3, "PPA": 4}
# data memory: extended sub-opcode 0xC, bit 7 = store, bit 6 = X-indexed, bits 3:0 = offset
MEM_OPS = {"LDM": 0x00, "LDMX": 0x40, "STM": 0x80, "STMX": 0xC0}
# shared data memory: the whole word below bits 7:0 (bit 1 = DP + X, bit 0 = DP += 1 afterwards)
XMEM_OPS = {"XLD": 0x600, "XLDI": 0x601, "XLDX": 0x602, "XLDXI": 0x603,
            "XST": 0x700, "XSTI": 0x701, "XSTX": 0x702, "XSTXI": 0x703,
            "XPTR": 0x800, "XPL": 0xA00, "XPH": 0xA01}
XMEM_BYTES = 16384


ADDR_OPERANDS = ("addr",)


def num(tok, labels=None):
    if labels is not None and tok in labels:
        return labels[tok]
    return int(tok, 0)


def encode(mn, args, labels, lineno, here=0):
    """Encode one instruction at address `here` (its page decides which labels it may jump to)."""
    op, names = OPS[mn]
    if len(args) != len(names):
        raise SystemExit(f"line {lineno}: {mn} takes {len(names)} operand(s), got {len(args)}")
    v = {}
    for n, a in zip(names, args):
        if a in labels:
            full = labels[a]
            if n == "page":
                v[n] = full // PAGE
            elif n in ADDR_OPERANDS:
                if full // PAGE != here // PAGE:
                    raise SystemExit(f"line {lineno}: {mn} {a}: label '{a}' is in page {full // PAGE}, "
                                     f"this instruction in page {here // PAGE} (use JMPF / CALLF)")
                v[n] = full % PAGE
            else:
                v[n] = full % PAGE        # an 8-bit value: the address within its page
        else:
            v[n] = int(a, 0)

    def rng(name, hi):
        if not 0 <= v[name] <= hi:
            raise SystemExit(f"line {lineno}: {mn} operand '{name}'={v[name]} out of range 0..{hi}")

    w = op << 12
    if mn in COND:
        rng("addr", ROM_DEPTH - 1)
        w |= (COND[mn] << 8) | v["addr"]
    elif mn in ACC_IMM and mn != "LDA":
        rng("imm8", 255)
        w |= (ACC_IMM[mn] << 8) | v["imm8"]
    elif mn in ACC_X:
        w |= ACC_X[mn] << 8
    elif mn in ("XADD", "XCMP"):
        rng("imm8", 255)
        w |= (X_IMM[mn] << 8) | v["imm8"]
    elif mn in ("INH", "OUTA", "ODRVA", "PPA"):
        w |= WIDE_PIN[mn] << 8
    elif mn in XMEM_OPS:
        w |= XMEM_OPS[mn]
    elif mn == "XADV":
        rng("imm8", 255)
        w |= 0x900 | v["imm8"]
    elif mn in ("JMPF", "CALLF"):
        rng("page", PAGES - 1)
        w |= (0x5 << 8) | ((1 if mn == "CALLF" else 0) << 4) | v["page"]
    elif mn in MEM_OPS:
        rng("off", 15)
        w |= (0xC << 8) | MEM_OPS[mn] | v["off"]
    elif mn in ("JMPA", "CALLA"):
        w |= (0xD << 8) | (1 if mn == "CALLA" else 0)
    elif mn == "RETL":
        rng("imm8", 255)
        w |= (0x7 << 8) | v["imm8"]
    elif mn == "PIN":
        rng("pin", 7); rng("val", 1)
        w |= (v["pin"] << 8) | v["val"]
    elif mn in ("OUT", "LDA", "LDX"):
        rng("imm8", 255)
        w |= v["imm8"]
    elif mn == "WAIT":
        rng("n", 4095)
        w |= v["n"]
    elif mn in ("JMP", "DJNZ"):
        rng("addr", ROM_DEPTH - 1)
        w |= v["addr"]
    elif mn == "JPIN":
        rng("pin", 15); rng("val", 1); rng("addr", ROM_DEPTH - 1)
        a = v["addr"]
        # opcode carries the pin state; address = {bit 11, bits 6:0}
        w = ((0x5 if v["val"] else 0x0) << 12) | ((a >> 7) << 11) | (v["pin"] << 7) | (a & 0x7F)
    elif mn == "OUTC":
        rng("pin", 7)
        w |= v["pin"] << 8
    elif mn == "INB":
        rng("pin", 15)
        w |= v["pin"] << 7
    elif mn == "CALL":
        rng("addr", ROM_DEPTH - 1)
        w |= v["addr"]
    elif mn == "NOP":
        w |= 0x4 << 8
    elif mn == "RET":
        w |= 0x1 << 8
    elif mn == "ODRV":
        rng("pin", 7); rng("val", 1)
        w |= (0x2 << 8) | (v["val"] << 3) | v["pin"]
    elif mn == "ODRVC":
        rng("pin", 7)
        w |= (0x3 << 8) | v["pin"]
    elif mn == "SEND":
        w |= 0x5 << 8
    elif mn == "RECV":
        w |= 0x6 << 8
    elif mn == "SPAWN":
        rng("thread", 3); rng("addr", ROM_DEPTH - 1)
        w |= ((0x8 + v["thread"]) << 8) | v["addr"]
    return w


def assemble(text, depth=RAM_DEPTH):
    """Assemble `text`. Returns (words, labels); words[i] is the word at address i (page N, if the
    program has one, starts at index 256 * N, with HALT words filling the rest of the pages before)."""
    labels, lines = {}, []      # lines: (address, mnemonic, operands, line number)
    addr = 0
    page_set = False            # the next instruction's address was set by .page
    for lineno, raw in enumerate(text.splitlines(), 1):
        line = raw.split(";")[0].strip()
        if not line:
            continue
        if line.lower().startswith(".page"):
            parts = line.split()
            if len(parts) != 2 or not parts[1].isdigit() or int(parts[1]) * PAGE >= depth:
                raise SystemExit(f"line {lineno}: use '.page N' with N from 0 to {depth // PAGE - 1}")
            start = int(parts[1]) * PAGE
            if start < addr:
                raise SystemExit(f"line {lineno}: .page {parts[1]}: already at address {addr}")
            addr = start
            page_set = True
            continue
        while ":" in line:
            lab, line = line.split(":", 1)
            lab = lab.strip()
            if lab in labels:
                raise SystemExit(f"line {lineno}: duplicate label '{lab}'")
            labels[lab] = addr
            line = line.strip()
        if line:
            parts = line.replace(",", " ").split()
            mn = parts[0].upper()
            if mn not in OPS:
                raise SystemExit(f"line {lineno}: unknown instruction '{parts[0]}'")
            if addr % PAGE == 0 and addr and not page_set:
                raise SystemExit(f"line {lineno}: page {addr // PAGE - 1} is full: the PC wraps within a "
                                 f"page, so start page {addr // PAGE} with '.page {addr // PAGE}' and jump there with JMPF")
            lines.append((addr, mn, parts[1:], lineno))
            addr += 1
            page_set = False
    if addr > depth:
        raise SystemExit(f"program too long: {addr} > {depth} words")
    words = [HALT_WORD] * addr
    for at, mn, a, ln in lines:
        words[at] = encode(mn, a, labels, ln, at)
    return words, labels


def emit_verilog(words, src):
    out = [
        f"// GENERATED by tools/asm.py from {src} -- do not edit by hand.",
        "`default_nettype none",
        "",
        "module rom (",
        "    input  wire [7:0]  addr,",
        "    output reg  [15:0] data",
        ");",
        "  always @* begin",
        "    case (addr)",
    ]
    for i, w in enumerate(words):
        out.append(f"      8'd{i}: data = 16'h{w:04X};")
    out += [
        "      default: data = 16'hF000;  // HALT",
        "    endcase",
        "  end",
        "endmodule",
        "",
    ]
    return "\n".join(out)


def main():
    if len(sys.argv) < 3:
        raise SystemExit(__doc__)
    dst, srcs = sys.argv[1], sys.argv[2:]
    # Source files are concatenated in order; labels are global across files.
    text = "\n".join(open(s).read() for s in srcs)
    words, labels = assemble(text, ROM_DEPTH)
    open(dst, "w").write(emit_verilog(words, ", ".join(srcs)))
    print(f"assembled {len(words)} instructions from {len(srcs)} file(s) -> {dst}")


if __name__ == "__main__":
    main()
