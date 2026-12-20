#!/usr/bin/env python3
"""Generate inductive-strengthening invariants for a compiled .sm program.

Idea: simulate the compiled table (same semantics as formal/common/engine_slice.v) with the host always offering
a byte and a tick every step. For every tick `k` since the byte was taken, record the engine's state, counter,
dwell counter, shifts done and samples taken. Emit them as a Verilog `case (k)` of assertions.

Data-dependent branches: a condition that reads input data (`rx_lsb`, the last sampled bit) is unknown to the
simulation, so it forks into both outcomes. Every complete path is a "trace". At each `k` the invariant is the
disjunction over the traces still alive; once a trace has taken a data-dependent decision, its term also
carries `smp_eff[s-1] == V && rx_o[0] == V`, which ties the engine's branch to the independent monitor's record of
the s-th sampled bit. This keeps the two paths apart in the induction step.

These invariants are only strengthening lemmas for k-induction. They are asserted and proved like any other
property, so a wrong invariant makes the proof fail (never pass wrongly). They come from the program while the spec
monitor is written independently of it, so the generator cannot hide a program bug.

Monitor interface contract (names the proof file must provide): active, k, byte_q, rxm_eff, pushed, smp_eff,
and the engine probes state, c0, dw, sh, rx_o. With --count-rises also `rise` (SCL rising edge seen this cycle) and
`nrise_eff` (rising edges counted in this frame, including one seen this cycle).
"""
import sys
import os

sys.path.insert(0, os.path.dirname(__file__))
import smc  # noqa: E402

RX_LSB = 4
ARB_LOST = 5


def simulate(order, states):
    idx = {n: i for i, n in enumerate(order)}
    names = {i: n for n, i in idx.items()}
    idle_dwell = states[names[0]]["dwell"]
    done = []

    def successors(s):
        """One engine tick. Returns a list of successor snapshots (2 when a data decision is needed)."""
        s = dict(s)
        s["trace"] = list(s["trace"])
        s["decisions"] = list(s["decisions"])
        if s["dwell"] != 0:
            s["dwell"] -= 1
            return [(s, False)]
        st = states[names[s["cur"]]]
        arcs = list(st["arcs"]) + [(0, st["default"])]
        out = []

        def eval_arcs(i, snap):
            if i == len(arcs):
                raise RuntimeError("no arc taken")
            c, t = arcs[i]
            if c in (RX_LSB, ARB_LOST):
                for v in (0, 1):
                    sn = dict(snap)
                    sn["decisions"] = snap["decisions"] + [(len(snap["trace"]), snap["samples"], v, c)]
                    if v:
                        out.append((sn, t))
                    else:
                        eval_arcs(i + 1, sn)
                return
            val = {0: True, 1: snap["c0"] == 0, 2: True, 3: False}[c]
            if val:
                out.append((snap, t))
            else:
                eval_arcs(i + 1, snap)

        eval_arcs(0, s)
        res = []
        for snap, t in out:
            sn = dict(snap)
            sn["trace"] = list(snap["trace"])
            ns = states[t]
            popped = ns["blk"] == 1
            if popped:
                sn["shifts"] = 0
                sn["samples"] = 0
            elif ns["blk"] in (2, 3):
                sn["shifts"] += 1
            elif ns["blk"] == 4:
                sn["samples"] += 1
            if ns["ctr"] == 1:
                sn["c0"] = ns["cval"]
            elif ns["ctr"] == 2:
                sn["c0"] = (sn["c0"] - 1) & 15
            elif ns["ctr"] == 3:
                sn["c0"] = (sn["c0"] + 1) & 15
            sn["cur"] = idx[t]
            sn["dwell"] = ns["dwell"]
            pa = (ns["pin"] >> 2) & 3
            new_sck = 0 if pa == 1 else 1 if pa == 2 else sn["sck"]
            sn["rise_now"] = 1 if (new_sck == 1 and sn["sck"] == 0) else 0
            sn["sck"] = new_sck
            if popped:
                sn["rises"] = 0
            sn["rises"] += sn["rise_now"]
            if ns["blk"] == 5 and sn.get("push_k") is None:
                sn["push_k"] = len(sn["trace"])
            res.append((sn, popped))
        return res

    sck0 = 1 if ((states[names[0]]["pin"] >> 2) & 3) == 2 else 0     # pins at reset come from state 0
    init = dict(cur=0, dwell=idle_dwell, c0=0, shifts=0, samples=0, trace=[], decisions=[], push_k=None,
                started=False, sck=sck0, rises=0, rise_now=0)
    work = [init]
    steps = 0
    while work:
        s = work.pop()
        steps += 1
        if steps > 200000:
            raise RuntimeError("trace enumeration did not terminate")
        for sn, popped in successors(s):
            if popped and not sn["started"]:
                sn["started"] = True
                sn["trace"] = []
                sn["push_k"] = None
                sn["decisions"] = []
            elif sn["started"] and sn["cur"] == 0 and sn["dwell"] == idle_dwell:
                done.append(sn)
                continue
            if sn["started"]:
                sn["trace"].append((sn["cur"], sn["c0"], sn["dwell"], sn["shifts"], sn["samples"], sn["rises"], sn["rise_now"]))
            work.append(sn)
    if not done:
        raise RuntimeError("program did not return to its idle state")
    return done


def main(argv):
    flags = [a for a in argv[1:] if a.startswith("--")]
    argv = [argv[0]] + [a for a in argv[1:] if not a.startswith("--")]
    count_rises = "--count-rises" in flags     # monitor provides `rise` and `nrise_eff`
    if len(argv) != 3:
        print("usage: invgen.py [--count-rises] program.sm out.vh", file=sys.stderr)
        return 2
    order, states = smc.parse(open(argv[1], encoding="utf-8").read())
    errs = smc.check(order, states)
    if errs:
        print("\n".join("error: " + e for e in errs), file=sys.stderr)
        return 1
    traces = simulate(order, states)
    # dedupe identical traces (same entries and decisions)
    uniq = {}
    for t in traces:
        uniq[(tuple(t["trace"]), tuple(t["decisions"]))] = t
    traces = list(uniq.values())
    frame_max = max(len(t["trace"]) for t in traces)
    msb = any(st["blk"] == 3 for st in states.values())
    has_rx = any(st["blk"] == 4 for st in states.values())
    push_ks = {t["push_k"] for t in traces}

    out = [f"// generated by invgen.py from {argv[1]}; do not edit",
           f"localparam FRAME = {frame_max};   // longest path",
           f"// {len(traces)} path(s); data-dependent decisions: " +
           ("; ".join(f"path {i}: " + (", ".join(f"after sample {s} {'lost' if kd == 5 else 'bit'}={v}" for _, s, v, kd in t['decisions']) or "none")
                      for i, t in enumerate(traces))),
           "// inductive strengthening: engine state as a function of ticks since the byte was taken",
           "always @* if (!first) begin",
           "  if (!active) assert (state == 0);",
           "  if (active) begin",
           f"    assert (k < {frame_max});"]
    if len(push_ks) == 1 and None not in push_ks:
        out.append(f"    assert (pushed == (k >= {next(iter(push_ks))}));")
    out.append("    case (k)")
    for k in range(frame_max):
        terms = []
        for t in traces:
            if k >= len(t["trace"]):
                continue
            s, c0, d, n, m, rs, rn = t["trace"][k]
            shexpr = f"((byte_q << {n}) & 8'hFF)" if msb else f"(byte_q >> {n})"
            parts = [f"state == {s}", f"c0 == 4'd{c0}", f"dw == 5'd{d}", f"sh == {shexpr}"]
            if has_rx and m:
                mask = (1 << min(m, 8)) - 1
                parts.append(f"(rx_o & 8'd{mask}) == (rxm_eff & 8'd{mask})")
            if count_rises:
                parts.append(f"nrise_eff == 4'd{rs}")
                if m:
                    parts.append(f"rx_o[0] == smp_eff[{m - 1}]")     # engine's last sample = monitor's record
                if not rn:
                    parts.append("!rise")
            for kd, smp, v, kind in t["decisions"]:
                if k >= kd:
                    if kind == RX_LSB:
                        parts.append(f"smp_eff[{smp - 1}] == 1'b{v} && rx_o[0] == 1'b{v}")
                    else:   # arb_lost: sampled bit differs from the bit driven (MSB-first byte, bit s-1 of the frame)
                        parts.append(f"(smp_eff[{smp - 1}] ^ byte_q[{8 - smp}]) == 1'b{v}")
            if len(push_ks) > 1 and t["push_k"] is not None:
                parts.append(f"pushed == 1'b{int(k >= t['push_k'])}")
            terms.append("(" + " && ".join(parts) + ")")
        terms = list(dict.fromkeys(terms))
        body = terms[0] if len(terms) == 1 else " || ".join(terms)
        out.append(f"      7'd{k}: assert ({body});")
    out += ["    endcase", "  end", "end"]
    open(argv[2], "w", encoding="utf-8").write("\n".join(out) + "\n")
    print(f"ok: generated invariants: {len(traces)} path(s), longest frame {frame_max} ticks")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
