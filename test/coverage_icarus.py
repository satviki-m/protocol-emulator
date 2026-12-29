#!/usr/bin/env python3
"""Line, branch and toggle coverage of src/ with Icarus alone, for a machine without Verilator.

  python test/coverage_icarus.py [--seeds 6] [--cycles 30000] [--allow-fifo-bug] [--list report.txt]

A copy of src/ is instrumented and runs the sessions of the random test in one simulation; the model is still compared on
every clock, so the instrumentation is known not to change what the chip does.
  branch  every arm of every if and case in an always block, including the implicit else and default
  line    every line with a statement in an always block: hit when its innermost arm was
  toggle  every bit of every port, wire, reg and register array (not clk): seen to rise and to fall, sampled once
          per clock just before the rising edge
  ?:      both outcomes of the condition of every conditional operator (outside parameter expressions); in
          combinational logic, the value it has just before a rising edge
The separate terms of a condition are not measured. Instances of a module are merged.
"""
import argparse
import collections
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import run_random  # noqa: E402
import stimulus  # noqa: E402

TOKEN = re.compile(r"[A-Za-z_`$][\w$]*|\d*'[sS]?[bodhBODH][0-9a-fA-F_xzXZ?]+|\d+|\S")


def blank(text):
    """The text with comments, strings and `ifdef FORMAL blocks turned into spaces; positions are unchanged."""
    def spaces(m):
        return re.sub(r"[^\n]", " ", m.group(0))
    text = re.sub(r'//[^\n]*|/\*.*?\*/|"[^"\n]*"', spaces, text, flags=re.S)
    return re.sub(r"`ifdef FORMAL\b.*?`endif|`default_nettype[^\n]*|`timescale[^\n]*", spaces, text, flags=re.S)


class Module:
    def __init__(self, path):
        self.text = open(path).read()
        self.name = os.path.basename(path)[:-2]
        self.toks = [(m.group(0), m.start(), m.end()) for m in TOKEN.finditer(blank(self.text))]
        self.i = 0
        self.inserts = []               # (position, text), kept in the order they must appear at one position
        self.arms = []                  # (line, what)
        self.lines = collections.defaultdict(set)       # line number -> arms it belongs to (None: always reached)
        self.ternaries = []             # (line, condition)

    # ---- token helpers ----
    def peek(self, k=0):
        return self.toks[self.i + k][0] if self.i + k < len(self.toks) else None

    def take(self, want=None):
        tok = self.toks[self.i]
        assert want is None or tok[0] == want, f"{self.name}:{self.line(tok[1])}: expected {want}, got {tok[0]}"
        self.i += 1
        return tok

    def line(self, pos):
        return self.text.count("\n", 0, pos) + 1

    def skip_group(self):
        depth, start = 0, self.toks[self.i][1]
        while True:
            tok = self.take()
            depth += (tok[0] in "([{") - (tok[0] in ")]}")
            if depth == 0:
                return self.text[start:tok[2]]

    def skip_to(self, ends):
        depth = 0
        while True:
            tok = self.peek()
            if depth == 0 and tok in ends:
                return self.take()
            depth += (tok in ("(", "[", "{")) - (tok in (")", "]", "}"))
            self.take()

    # ---- statements: insert a mark into every arm ----
    def new_arm(self, pos, what):
        self.arms.append((self.line(pos), what))
        return len(self.arms) - 1

    def arm(self, what):
        start = self.toks[self.i][1]
        k = self.new_arm(start, what)
        self.inserts.append((start, f"begin cov_arm[{k}] = 1'b1; "))
        end = self.statement(k)
        self.inserts.append((end, " end"))
        return end

    def statement(self, arm):
        """Parse one statement and return the position just after it."""
        tok, pos, _ = self.toks[self.i]
        if tok == "begin":
            self.take()
            if self.peek() == ":":
                self.take()
                self.take()
            while self.peek() != "end":
                self.statement(arm)
            return self.take("end")[2]
        if tok == "if":
            self.take()
            self.lines[self.line(pos)].add(arm)
            cond = " ".join(self.skip_group().split())
            end = self.arm(f"if {cond}")
            if self.peek() == "else":
                self.take()
                return self.arm(f"else of if {cond}")
            k = self.new_arm(pos, f"(no else) if {cond} false")
            self.inserts.append((end, f" else cov_arm[{k}] = 1'b1;"))
            return end
        if tok in ("case", "casez", "casex"):
            self.take()
            self.lines[self.line(pos)].add(arm)
            subject = " ".join(self.skip_group().split())
            default = False
            while self.peek() != "endcase":
                first = self.toks[self.i][1]
                if self.peek() == "default":
                    default = True
                    self.take()
                    if self.peek() == ":":
                        self.take()
                    label = "default"
                else:
                    colon = self.skip_to((":",))
                    label = " ".join(self.text[first:colon[1]].split())
                self.arm(f"case {subject} item {label}")
            last = self.take("endcase")
            if not default:
                k = self.new_arm(pos, f"case {subject}: no item matched")
                self.inserts.append((last[1], f"default: cov_arm[{k}] = 1'b1; "))
            return last[2]
        if tok == "for":
            self.take()
            self.skip_group()
            return self.statement(arm)
        self.lines[self.line(pos)].add(arm)
        depth = 0
        while not (depth == 0 and self.peek() == ";"):
            depth += (self.peek() in ("(", "[", "{")) - (self.peek() in (")", "]", "}"))
            self.ternary(self.clocked)
            self.take()
        return self.take()[2]

    # ---- the whole module: declarations get toggle monitors, always blocks get marks ----
    def declaration(self, in_header):
        self.take()
        while self.peek() in ("wire", "reg", "signed"):
            self.take()
        width = self.skip_group() if self.peek() == "[" else ""
        names = []
        while True:
            name = self.take()[0]
            span = ""
            while self.peek() == "[":
                span = self.skip_group()
            if name != "clk":
                names.append((name, span))
            if self.peek() == "=":
                self.take()
                depth = 0
                while not (depth == 0 and self.peek() in (",", ";")):
                    depth += (self.peek() in ("(", "[", "{")) - (self.peek() in (")", "]", "}"))
                    self.ternary(False)
                    self.take()
            if self.peek() == "," and self.peek(1) not in ("input", "output", "inout"):
                self.take()
                continue
            break
        end = None
        if not in_header:
            end = self.take(";")[2]
        return width, names, end

    def monitor(self, width, signal):
        name, span = signal
        dump = f'$display("TOG {self.name} {name}'
        if not span:
            return (f"\n  reg {width} cov_p_{name}; reg {width} cov_r_{name} = 0; reg {width} cov_f_{name} = 0;"
                    # wait for a change, then look just before the next rising edge: idle signals cost nothing
                    f"\n  always begin @({name}); @(posedge tb_vectors.clk); cov_r_{name} = cov_r_{name} | (~cov_p_{name} & {name}); "
                    f"cov_f_{name} = cov_f_{name} | (cov_p_{name} & ~{name}); cov_p_{name} = {name}; end"
                    f'\n  always @(tb_vectors.cov_dump) {dump} %b %b", cov_r_{name}, cov_f_{name});\n')
        lo, hi = span[1:-1].split(":")                  # a register array: every element
        loop = f"for (cov_k_{name} = {lo}; cov_k_{name} <= {hi}; cov_k_{name} = cov_k_{name} + 1)"
        k = f"[cov_k_{name}]"
        return (f"\n  reg {width} cov_p_{name} {span}; reg {width} cov_r_{name} {span}; reg {width} cov_f_{name} {span};"
                f"\n  integer cov_k_{name};"
                f"\n  initial {loop} begin cov_r_{name}{k} = 0; cov_f_{name}{k} = 0; end"
                f"\n  always @(posedge tb_vectors.clk) {loop} begin "
                f"cov_r_{name}{k} = cov_r_{name}{k} | (~cov_p_{name}{k} & {name}{k}); "
                f"cov_f_{name}{k} = cov_f_{name}{k} | (cov_p_{name}{k} & ~{name}{k}); cov_p_{name}{k} = {name}{k}; end"
                f'\n  always @(tb_vectors.cov_dump) {loop} {dump}[%0d] %b %b", cov_k_{name}, '
                f"cov_r_{name}{k}, cov_f_{name}{k});\n")

    def ternary(self, clocked):
        """If the current token is a `?`, pass its condition through a function that records it."""
        if self.peek() != "?":
            return
        depth, j = 0, self.i - 1
        while j >= 0:
            tok, pos, end = self.toks[j]
            if tok in (")", "]", "}"):
                depth += 1
            elif tok in ("(", "[", "{"):
                if depth == 0:
                    break
                depth -= 1
            elif depth == 0 and tok in (",", ":", "?", ";"):
                break
            elif depth == 0 and tok == "=":
                before, after = self.toks[j - 1], self.toks[j + 1]
                if before[2] == pos and before[0] in "=!>":          # ==, !=, >=
                    j -= 2
                    continue
                if after[0] == "=" and after[1] == end:
                    j -= 1
                    continue
                break                                               # =, or the <= of a non-blocking assignment
            j -= 1
        first = j + 1
        if self.toks[j][0] == "=" and self.toks[j - 1][0] == "<" and self.toks[j - 1][2] == self.toks[j][1]:
            first = j + 1
        k = len(self.ternaries)
        start, stop = self.toks[first][1], self.toks[self.i - 1][2]
        self.ternaries.append((self.line(start), " ".join(self.text[start:stop].split())))
        self.inserts.append((start, f"cov_q_{'now' if clocked else 'later'}(|("))
        self.inserts.append((stop, f"), {k})"))

    def instrument(self):
        in_header, header, mark_at = False, [], None
        while self.i < len(self.toks):
            tok = self.peek()
            if tok == "module":
                in_header = True
                self.take()
            elif in_header and tok == ";":
                in_header = False
                mark_at = self.take()[2]
                self.inserts.append((mark_at, "".join(self.monitor(w, n) for w, n in header)))
            elif tok in ("input", "output", "inout", "wire", "reg"):
                width, names, end = self.declaration(in_header)
                if in_header:
                    header += [(width, n) for n in names]
                else:
                    self.inserts.append((end, "".join(self.monitor(width, n) for n in names)))
            elif tok == "always":
                self.take()
                self.take("@")
                self.clocked = self.peek() != "*" and self.peek(1) == "posedge"
                self.take("*") if self.peek() == "*" else self.skip_group()
                self.statement(None)
            elif tok == "initial":
                self.take()
                self.statement(None)
                for k in [k for k, v in self.lines.items() if k == self.line(self.toks[self.i - 1][1])]:
                    del self.lines[k]
            elif tok in ("localparam", "parameter"):
                self.skip_to((";", ")")) if not in_header else self.take()
            elif tok == "assign":
                self.take()
            else:
                self.ternary(False)
                self.take()
        if self.ternaries:
            n = len(self.ternaries)
            self.inserts.insert(0, (mark_at, f"\n  reg [{2 * n - 1}:0] cov_q = 0; reg [{n - 1}:0] cov_c;"
                "\n  function cov_q_now(input c, input integer k); begin if (c === 1'b1) cov_q[2*k] = 1'b1; "
                "else if (c === 1'b0) cov_q[2*k+1] = 1'b1; cov_q_now = c; end endfunction"
                "\n  function cov_q_later(input c, input integer k); begin cov_c[k] = c; cov_q_later = c; end endfunction"
                f"\n  integer cov_i; always @(posedge tb_vectors.clk) for (cov_i = 0; cov_i < {n}; cov_i = cov_i + 1) "
                "if (cov_c[cov_i] === 1'b1) cov_q[2*cov_i] = 1'b1; else if (cov_c[cov_i] === 1'b0) cov_q[2*cov_i+1] = 1'b1;"
                f'\n  always @(tb_vectors.cov_dump) $display("TERN {self.name} %b", cov_q);\n'))
        if self.arms:
            n = len(self.arms)
            self.inserts.append((mark_at, f"\n  reg [{n - 1}:0] cov_arm = 0;"
                                          f'\n  always @(tb_vectors.cov_dump) $display("ARM {self.name} %b", cov_arm);\n'))
            self.inserts.sort(key=lambda x: (x[0], "cov_arm = 0" not in x[1]))     # stable: nesting order is kept
        else:
            self.inserts.sort(key=lambda x: x[0])
        out, done = [], 0
        for pos, text in self.inserts:
            out.append(self.text[done:pos])
            out.append(text)
            done = pos
        out.append(self.text[done:])
        return "".join(out)


def pct(a, b):
    return f"{100 * a / b:5.1f}% {a:5d}/{b:<5d}" if b else "    -           "


def ranges(bits):
    out, bits = [], sorted(bits)
    for b in bits:
        if out and b == out[-1][1] + 1:
            out[-1][1] = b
        else:
            out.append([b, b])
    return ",".join(str(a) if a == b else f"{b}:{a}" for a, b in out)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--seeds", type=int, default=6)
    ap.add_argument("--cycles", type=int, default=30000)
    ap.add_argument("--allow-fifo-bug", action="store_true")
    ap.add_argument("--list", help="write every uncovered item to this file")
    args = ap.parse_args()

    work = os.path.join(run_random.BUILD, "cov_src")
    os.makedirs(work, exist_ok=True)
    modules = {}
    for f in run_random.sources():
        m = Module(f)                                       # sources() gives full paths
        with open(os.path.join(work, os.path.basename(f)), "w") as out:
            out.write(m.instrument())
        modules[m.name] = m

    sim = os.path.join(run_random.BUILD, "cov.vvp")
    run_random.build(sim, src=work, extra=["-DCOVERAGE"])
    jobs = [(s, None) for s in range(args.seeds)] + [(500 + s, "stream") for s in range(4)] + \
           [(700, "extremes"), (701, "edges"), (702, "long queue")] + \
           [(1000 + i, p) for i, p in enumerate(stimulus.shipped_programs())]
    cycles = [c for s, p in jobs for c in stimulus.session(s, args.cycles, p)]
    cycles += [c for kind, seed, n in stimulus.DETECTOR_SESSIONS for c in stimulus.session(seed, n, f"detect-{kind}")]
    captured = []
    real_run = subprocess.run

    def capture(cmd, **kw):
        kw.pop("stdout", None)
        r = real_run(cmd, stdout=subprocess.PIPE, text=True, **kw)
        captured.append(r.stdout)
        return r
    subprocess.run = capture
    _, error = run_random.run(sim, "cov", cycles, args.allow_fifo_bug)
    subprocess.run = real_run
    print(f"{len(jobs)} sessions, {len(cycles)} clocks; model comparison: {error or 'no mismatch'}\n")

    arms = collections.defaultdict(int)
    rise, fall = {}, {}
    tern = collections.defaultdict(int)
    for line in captured[-1].splitlines():
        f = line.split()
        if f and f[0] == "ARM":
            arms[f[1]] |= int(re.sub("[^1]", "0", f[2]), 2)
        elif f and f[0] == "TERN":
            tern[f[1]] |= int(re.sub("[^1]", "0", f[2]), 2)
        elif f and f[0] == "TOG":
            key = (f[1], f[2])
            r, g = (int(re.sub("[^1]", "0", x), 2) for x in f[3:5])
            width = len(f[3])
            rise[key] = (rise.get(key, (0, width))[0] | r, width)
            fall[key] = fall.get(key, 0) | g

    total, listing = [0] * 8, []
    print(f"{'module':18s}{'line':19s}{'branch':19s}{'toggle (bits)':19s} {'?: outcomes':19s}")
    for name, m in modules.items():
        hit = arms[name]
        a_hit = sum(hit >> k & 1 for k in range(len(m.arms)))
        lines = {n: any(a is None or hit >> a & 1 for a in s) for n, s in m.lines.items()}
        t_hit = t_all = 0
        for s in [sig for mod, sig in rise if mod == name]:
            r, width = rise[(name, s)]
            both = r & fall[(name, s)]
            t_hit += bin(both).count("1")
            t_all += width
            missing = [b for b in range(width) if not both >> b & 1]
            if missing:
                never = [b for b in missing if not (r | fall[(name, s)]) >> b & 1]
                listing.append(f"toggle {name}.{s}: {len(missing)} of {width} bits [{ranges(missing)}]"
                               f" ({len(never)} never move)")
        q_hit = sum(tern[name] >> k & 1 for k in range(2 * len(m.ternaries)))
        listing += [f"?:     {name}.v:{ln}  `{c}` never {('true', 'false')[side]}" for k, (ln, c) in enumerate(m.ternaries)
                    for side in (0, 1) if not tern[name] >> (2 * k + side) & 1]
        listing += [f"branch {name}.v:{ln}  {what}" for k, (ln, what) in enumerate(m.arms) if not hit >> k & 1]
        listing += [f"line   {name}.v:{n}" for n, ok in sorted(lines.items()) if not ok]
        row = [sum(lines.values()), len(lines), a_hit, len(m.arms), t_hit, t_all, q_hit, 2 * len(m.ternaries)]
        total = [x + y for x, y in zip(total, row)]
        print(f"{name:18s}{pct(*row[:2])} {pct(*row[2:4])} {pct(*row[4:6])} {pct(*row[6:])}")
    print(f"{'total':18s}{pct(*total[:2])} {pct(*total[2:4])} {pct(*total[4:6])} {pct(*total[6:])}")
    if args.list:
        with open(args.list, "w") as f:
            f.write("\n".join(listing) + "\n")
    else:
        print("\n".join(listing))
    return 1 if error else 0


if __name__ == "__main__":
    sys.exit(main())
