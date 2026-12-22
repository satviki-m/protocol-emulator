#!/usr/bin/env python3
"""Per-module line, branch and toggle percentages from Verilator coverage.dat files, merged.

  python coverage_verilator.py a.dat b.dat ...      (only files under src/ are counted)
"""
import collections
import re
import sys


def main(paths):
    hits = collections.Counter()                        # point -> times hit, summed over the runs
    for path in paths:
        for line in open(path, encoding="utf-8", errors="replace"):
            m = re.match(r"C '(.*)' (\d+)$", line.rstrip("\n"))
            if m:
                hits[m.group(1)] += int(m.group(2))
    modules = collections.defaultdict(lambda: collections.defaultdict(dict))     # module -> kind -> point -> hit
    for key, count in hits.items():
        f = dict(part.split("\x02", 1) for part in key.split("\x01") if "\x02" in part)
        if "/src/" not in f.get("f", "").replace("\\", "/"):
            continue
        kind, _, module = f.get("page", "").partition("/")
        module = module.split("__")[0]                   # parameterised copies of a module are one module
        point = (f.get("l"), f.get("n"), f.get("o"))     # instances of a module are merged
        seen = modules[module][kind.replace("v_", "")]
        seen[point] = seen.get(point, False) or count > 0
    if not modules:
        sys.exit("no coverage points for src/ found")
    kinds = ["line", "branch", "toggle"]
    print(f"{'module':18s}" + "".join(f"{k:21s}" for k in kinds))
    total = {k: [0, 0] for k in kinds}
    missing = []
    for module in sorted(modules):
        row = f"{module:18s}"
        for k in kinds:
            points = modules[module].get(k, {})
            a, b = sum(points.values()), len(points)
            total[k][0] += a
            total[k][1] += b
            row += f"{100 * a / b:5.1f}% {a:5d}/{b:<7d}" if b else f"{'-':21s}"
            missing += [f"{k} {module} line {p[0]} {p[2]}" for p, ok in sorted(points.items(), key=str) if not ok]
        print(row)
    print(f"{'total':18s}" + "".join(f"{100 * a / b:5.1f}% {a:5d}/{b:<7d}" if b else f"{'-':21s}"
                                     for a, b in total.values()))
    print("\nnot covered:\n" + "\n".join(missing))


if __name__ == "__main__":
    main(sys.argv[1:])
