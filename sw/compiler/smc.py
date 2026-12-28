#!/usr/bin/env python3
"""Minimal .sm compiler (Phase 1 vertical slice).

Compiles a state-machine program into table words and emits a Verilog include
file. Also runs the graph-level program checks (docs/history.md section 9.3, layer 1):
every arc target exists, every state has a default arc, no unreachable states.

Word layout (LSB first), AW = 4 + ABITS. Must match src/engine_slice.v:
  arc0, arc1, arc2        each AW bits = {cond[3:0], next[ABITS-1:0]}
                          conditions are 5 bits: arc0's bit 4 is arc2's cond bit 0, arc1's bit 4 is arc2's cond bit 1;
                          arc2 is the default, so it has no condition of its own (its cond bits 2, 3 are unused)
  ctr_op  [2]  0 none, 1 load ctr_val (`c0 = N`), 2 dec, 3 inc
  pin_act [6]  line[1:0], sck[3:2], cs[5:4]; each 0 hold, 1 low, 2 high, 3 release (`pins line=z`: stop driving,
               keep the value; works on P11..P18 only, see releases())
  blk_op  [4]  0 none, 1 pull, 2 shift_out (LSB first), 3 shift_out_msb, 4 sample (MISO into rx), 5 push (rx to host), 6 push_c0 (the counter value, as a result code), 7 push_time (last pulse width),
               8 send_raw, 9 send_data, 10 send_crc, 11 send_stuff  (through the CRC / stuffing / NRZI pipeline),
               12 recv_raw, 13 recv_data, 14 rx_start, 15 push_status  (receive pipeline)
  dwell   [5]
  ctr_val [4]  value loaded by `c0 = N` (ctr_op 1) or `c1 = N` (c1_op 1)
  c1_op   [3]  second counter: 0 none, 1 load ctr_val, 2 dec, 3 inc, 4 load the low 4 bits of rx (`c1 = rx`), 5 load the low 4 bits of sh (`c1 = sh`)
"""
import re
import sys

CONDS = {"always": 0, "c0_zero": 1, "tx_nonempty": 2, "never": 3, "rx_lsb": 4, "arb_lost": 5, "stuff_due": 6, "in_low": 7, "in_high": 8, "c1_zero": 9, "se0": 10, "in2_low": 11, "in2_high": 12,
         "edge": 13, "long_pulse": 14, "timeout": 15,
         "crc_ok": 16, "stuff_error": 17, "rx_match": 18}
BLK = {"pull": 1, "shift_out": 2, "shift_out_msb": 3, "sample": 4, "push": 5, "push_c0": 6, "push_time": 7,
       "send_raw": 8, "send_data": 9, "send_crc": 10, "send_stuff": 11,
       "recv_raw": 12, "recv_data": 13, "rx_start": 14, "push_status": 15}


class CompileError(Exception):
    pass


def releases(states):
    """The output signals the program releases somewhere (pin action 3), in the order line, sck, cs."""
    return [sig for sh, sig in ((0, "line"), (2, "sck"), (4, "cs"))
            if any((st["pin"] >> sh) & 3 == 3 for st in states.values())]


def parse(text):
    states = {}
    order = []
    for raw in re.findall(r"state\s+(\w+)\s*\{(.*?)\}", re.sub(r"#.*", "", text), re.S):
        name, body = raw
        if name in states:
            raise CompileError(f"duplicate state {name}")
        st = dict(dwell=0, pin=0, blk=0, ctr=0, c1=0, cval=0, arcs=[], default=None)
        for item in [i.strip() for i in body.split(";") if i.strip()]:
            if m := re.fullmatch(r"dwell\s+(\d+)", item):
                st["dwell"] = int(m.group(1))
            elif item.startswith("pins "):
                for tok in item.split()[1:]:
                    m = re.fullmatch(r"(line|sck|cs)=([01z])", tok)
                    if not m:
                        raise CompileError(f"{name}: bad pin action '{tok}'")
                    sh = {"line": 0, "sck": 2, "cs": 4}[m.group(1)]
                    act = {"0": 1, "1": 2, "z": 3}[m.group(2)]
                    if st["pin"] >> sh & 3 not in (0, act):
                        raise CompileError(f"{name}: {m.group(1)} is given two different pin actions")
                    st["pin"] |= act << sh
            elif item in BLK:
                st["blk"] = BLK[item]
            elif m := re.fullmatch(r"c0\s*=\s*(\d+)", item):
                if int(m.group(1)) > 15:
                    raise CompileError(f"{name}: counter value {m.group(1)} does not fit in 4 bits")
                if st["c1"] == 1 and st["cval"] != int(m.group(1)):
                    raise CompileError(f"{name}: c0 and c1 are both loaded, but with different values (they share one value field)")
                st["ctr"] = 1
                st["cval"] = int(m.group(1))
            elif m := re.fullmatch(r"c1\s*=\s*(\d+)", item):
                if int(m.group(1)) > 15:
                    raise CompileError(f"{name}: counter value {m.group(1)} does not fit in 4 bits")
                if st["ctr"] == 1 and st["cval"] != int(m.group(1)):
                    raise CompileError(f"{name}: c0 and c1 are both loaded, but with different values (they share one value field)")
                st["c1"] = 1
                st["cval"] = int(m.group(1))
            elif item == "c1 = sh":
                st["c1"] = 5
            elif item == "c1 = rx":
                st["c1"] = 4
            elif item == "c1--":
                st["c1"] = 2
            elif item == "c1++":
                st["c1"] = 3
            elif item == "c0--":
                st["ctr"] = 2
            elif item == "c0++":
                st["ctr"] = 3
            elif m := re.fullmatch(r"on\s+(\w+)\s*->\s*(\w+)", item):
                if m.group(1) not in CONDS:
                    raise CompileError(f"{name}: unknown condition {m.group(1)}")
                st["arcs"].append((CONDS[m.group(1)], m.group(2)))
            elif m := re.fullmatch(r"(?:else\s*)?->\s*(\w+)", item):
                st["default"] = m.group(1)
            else:
                raise CompileError(f"{name}: cannot parse '{item}'")
        states[name] = st
        order.append(name)
    return order, states


def check(order, states):
    if not order:
        return ["no states in the program"]
    errs = []
    for n in order:
        st = states[n]
        if st["default"] is None:
            errs.append(f"{n}: no default arc (totality violated)")
        if len(st["arcs"]) > 2:
            errs.append(f"{n}: more than 2 conditional arcs")
        if not 0 <= st["dwell"] < 32:
            errs.append(f"{n}: dwell out of range")
        for _, t in st["arcs"] + ([(0, st["default"])] if st["default"] else []):
            if t not in states:
                errs.append(f"{n}: arc target {t} does not exist")
    seen, todo = set(), [order[0]]
    while todo:
        n = todo.pop()
        if n in seen or n not in states:
            continue
        seen.add(n)
        todo += [t for _, t in states[n]["arcs"]] + ([states[n]["default"]] if states[n]["default"] else [])
    for n in order:
        if n not in seen:
            errs.append(f"{n}: unreachable state")
    return errs


def reset_warnings(order, states):
    """Work in state 0 that is skipped after reset: the engine starts there without "entering" it (only its pin actions
    and dwell apply). rx_start is left out: the reset leaves the receive pipeline exactly as rx_start would."""
    st = states[order[0]]
    if st["ctr"] or st["c1"] or st["blk"] not in (0, BLK["rx_start"]):
        return [f"{order[0]}: the first state's counter and block ops do not run after reset, only when it is entered again"]
    return []


def abits_for(n):
    b = 1
    while (1 << b) < n:
        b += 1
    return b


def encode(order, states, abits):
    aw = 4 + abits
    idx = {n: i for i, n in enumerate(order)}
    base = 3 * aw
    width = base + 24
    words = []
    for n in order:
        st = states[n]
        # an unused arc is "always -> the default target": it changes nothing, and leaves no unused code in the table
        arcs = list(st["arcs"]) + [(CONDS["always"], st["default"])] * (2 - len(st["arcs"]))
        arcs.append((0, st["default"]))
        w = 0
        for k, (c, t) in enumerate(arcs):
            w |= (((c & 15) << abits) | idx[t]) << (k * aw)
            if k < 2:
                w |= (c >> 4) << (2 * aw + abits + k)          # condition bit 4, in the default arc's spare bits
        w |= st["ctr"] << base
        w |= st["pin"] << (base + 2)
        w |= st["blk"] << (base + 8)
        w |= st["dwell"] << (base + 12)
        w |= st["cval"] << (base + 17)
        w |= st["c1"] << (base + 21)
        words.append(w)
    return width, words


def main(argv):
    if len(argv) != 3:
        print("usage: smc.py program.sm out.vh", file=sys.stderr)
        return 2
    with open(argv[1], encoding="utf-8") as f:
        text = f.read()
    try:
        order, states = parse(text)
        errs = check(order, states)
    except CompileError as e:
        errs, order, states = [str(e)], [], {}
    if errs:
        print("\n".join("error: " + e for e in errs), file=sys.stderr)
        return 1
    for w in reset_warnings(order, states):
        print("warning: " + w, file=sys.stderr)
    abits = abits_for(len(order))
    nstates = 1 << abits
    width, words = encode(order, states, abits)
    words += [0] * (nstates - len(words))
    flat = 0
    for i, w in enumerate(words):
        flat |= w << (i * width)
    with open(argv[2], "w", encoding="utf-8") as f:
        f.write(f"// generated by smc.py from {argv[1]}; do not edit\n")
        f.write(f"localparam ABITS = {abits};\nlocalparam NS = {nstates};\nlocalparam W = {width};\n")
        f.write(f"localparam [{nstates * width - 1}:0] TABLE = {nstates * width}'h{flat:x};\n")
    print(f"ok: {len(order)} states, ABITS={abits}, word width {width} bits, all graph checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
