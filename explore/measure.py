#!/usr/bin/env python3
"""Synthesize a design with yosys onto explore/cells.lib and report cells, flip-flops, latches, approximate area and
a rough longest-path delay.

Usage: measure.py TOP FILE... [-p NAME=VALUE ...] [--label TEXT] [--path]
YOSYS env var picks the binary (default yowasp-yosys). Files are given relative to the repository root.

The area uses assumed standard-cell areas and the delay uses an assumed linear cell-delay model (below). Neither is
sign-off; use them to compare variants, not to claim timing."""
import json, math, os, re, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
YOSYS = os.environ.get("YOSYS", "yowasp-yosys")
AREA = {m[0]: float(m[1]) for m in re.findall(r"cell\((\w+)\)\s*\{\s*area:\s*([\d.]+)", open(os.path.join(ROOT, "explore/cells.lib")).read())}
# assumed delay in ns at fanout 1, slow corner; each extra load adds LOAD ns; fanout above 8 is assumed buffered in a tree
DELAY = dict(inv=.08, buf=.15, nand2=.12, nor2=.15, and2=.20, or2=.22, nand3=.16, nor3=.22, a21oi=.18, o21ai=.18,
             a22oi=.22, xor2=.26, xnor2=.26, mux2=.28, dff=.35, latch=.30)
LOAD, SETUP = 0.04, 0.20

def synth(top, files, params, flat=True):
    out = os.path.join(ROOT, "explore/out")
    os.makedirs(out, exist_ok=True)
    tag = re.sub(r"\W", "_", top + "_".join(f"{k}{v}" for k, v in params.items()))
    js = f"explore/out/{tag}_{os.getpid()}.json"
    script = [f"read_verilog -sv {f}" for f in files]
    script.insert(0, "read_liberty -lib explore/cells.lib")
    script += [f"chparam -set {k} {v} {top}" for k, v in params.items()]
    script += [f"hierarchy -check -top {top}", f"synth -top {top} -flatten", "memory_map",
               "dfflibmap -liberty explore/cells.lib", "abc -liberty explore/cells.lib", "opt_clean", "setundef -zero",
               f"write_json {js}"]
    r = subprocess.run([YOSYS, "-q", "-p", "; ".join(script)], cwd=ROOT, capture_output=True, text=True)
    if r.returncode:
        sys.exit(r.stdout[-3000:] + r.stderr[-3000:])
    with open(os.path.join(ROOT, js)) as f:
        d = json.load(f)
    os.remove(os.path.join(ROOT, js))
    return d["modules"][top]

def report(mod):
    cells = {k: v for k, v in mod["cells"].items() if v["type"] != "$scopeinfo"}
    count = {}
    for c in cells.values():
        count[c["type"]] = count.get(c["type"], 0) + 1
    unknown = sorted(set(count) - set(AREA))
    area = sum(AREA.get(t, 30.0) * n for t, n in count.items())
    driver, load = {}, {}
    for name, c in cells.items():
        for p, bits in c["connections"].items():
            for b in bits:
                if c["port_directions"][p] == "output":
                    driver[b] = name
                else:
                    load[b] = load.get(b, 0) + 1
    def net_delay(b):
        n = load.get(b, 1)
        return LOAD * (min(n, 8) - 1) + (DELAY["buf"] + 7 * LOAD) * max(0, math.ceil(math.log(max(n, 1), 8)) - 1)
    arrive = {}          # cell -> (output arrival, predecessor cell)
    def arr(name):
        if name in arrive:
            return arrive[name]
        stack = [name]
        while stack:
            n = stack[-1]
            c = cells[n]
            seq = c["type"] in ("dff", "latch") or c["type"].startswith("$")
            preds = [] if seq else [driver[b] for p, bs in c["connections"].items() if c["port_directions"][p] == "input"
                                    for b in bs if b in driver]
            todo = [p for p in preds if p not in arrive]
            if todo:
                stack += todo
                continue
            stack.pop()
            best, bp = 0.0, None
            for p in preds:
                if arrive[p][0] > best:
                    best, bp = arrive[p][0], p
            out = [b for p, bs in c["connections"].items() if c["port_directions"][p] == "output" for b in bs]
            arrive[n] = (best + DELAY.get(c["type"], .3) + max([net_delay(b) for b in out] or [0]), bp)
        return arrive[name]
    worst, end = 0.0, None
    for name, c in cells.items():
        if c["type"] in ("dff", "latch"):
            for p, bs in c["connections"].items():
                if p in ("D", "G"):
                    for b in bs:
                        if b in driver:
                            t = arr(driver[b])[0] + SETUP
                            if t > worst:
                                worst, end = t, (driver[b], name)
    path, n = [], end[0] if end else None
    while n:
        path.append(n)
        n = arrive[n][1]
    path.reverse()
    q = {tuple(c["connections"]["Q"])[0]: name for name, c in cells.items() if "Q" in c["connections"]}
    names = {}
    for nn, v in mod["netnames"].items():
        if not v.get("hide_name"):
            for b in v["bits"]:
                names.setdefault(b, nn)
    def label(n):
        c = cells[n]
        o = c["connections"].get("Y", c["connections"].get("Q", [None]))[0]
        return f"{c['type']}({names.get(o, '')})"
    end_name = names.get(cells[end[1]]["connections"]["Q"][0], "?") if end else "-"
    return dict(cells=len(cells), ff=count.get("dff", 0), latch=count.get("latch", 0), area=area, ns=worst,
                levels=len(path), unknown=unknown, path=[label(n) for n in path] + [f"-> {end_name}"])

def measure(top, files, params=None):
    return report(synth(top, files, params or {}))

def main(argv):
    top, files, params, label, show = argv[0], [], {}, None, False
    it = iter(argv[1:])
    for a in it:
        if a == "-p":
            k, v = next(it).split("=")
            params[k] = v
        elif a == "--label":
            label = next(it)
        elif a == "--path":
            show = True
        else:
            files.append(a)
    r = measure(top, files, params)
    print(f"{label or top:40s} cells {r['cells']:6d}  ff {r['ff']:5d}  latch {r['latch']:5d}  area {r['area']:9.0f} um2"
          f"  path {r['ns']:5.2f} ns ({r['levels']} cells){'  UNKNOWN ' + str(r['unknown']) if r['unknown'] else ''}", flush=True)
    if show:
        print("   " + " ".join(r["path"]))

if __name__ == "__main__":
    main(sys.argv[1:])
