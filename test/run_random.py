#!/usr/bin/env python3
"""Random tests of the whole chip with Icarus Verilog alone (no cocotb): every pin, every clock, against chip_model.py.

  python test/run_random.py                      30 random-table sessions, 4 FIFO streams, one per shipped program
  python test/run_random.py --seeds 5 --cycles 20000
  python test/run_random.py --seed 17            replay one failing session
  python test/run_random.py --allow-fifo-bug     model src/byte_fifo.v's original full flag instead of a correct queue

Set IVERILOG to the directory of iverilog/vvp if they are not on PATH.
"""
import argparse
import os
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import chip_model  # noqa: E402
import stimulus  # noqa: E402

SRC = os.path.join(HERE, "..", "src")
BUILD = os.path.join(HERE, "sim_build", "random")


def sources(src=SRC):
    text = open(os.path.join(HERE, "Makefile")).read()
    names = re.search(r"PROJECT_SOURCES = (.*)", text).group(1).split()
    return [os.path.join(src, n) for n in names]


def tool(name):
    d = os.environ.get("IVERILOG")
    return os.path.join(d, name) if d else name


def build(out, src=SRC, extra=()):
    os.makedirs(os.path.dirname(out), exist_ok=True)
    subprocess.run([tool("iverilog"), "-g2012", "-o", out, "-s", "tb_vectors", "-DSIM", *[a for a in extra],
                    os.path.join(HERE, "tb_vectors.v"), os.path.join(HERE, "sram_model.v"), *sources(src)], check=True)


def run(sim, name, cycles, fifo_bug=False, extra_modules=()):
    """Simulate the input vectors, run the model on the same ones, and compare. Returns (model, mismatch or None)."""
    vec, out = os.path.join(BUILD, name + ".vec"), os.path.join(BUILD, name + ".out")
    with open(vec, "w") as f:
        f.writelines(f"{r:x} {u:x} {b:x}\n" for r, u, b in cycles)
    subprocess.run([tool("vvp"), "-n", sim, f"+vectors={vec}", f"+out={out}"], check=True, stdout=subprocess.DEVNULL)
    model = chip_model.Chip(fifo_bug)
    got = open(out).read().split("\n")
    for i, (inp, line) in enumerate(zip(cycles, got)):
        want = model.cycle(*inp)
        if i < 3:                               # unknown until the first reset clocks have gone through
            continue
        have = line.split()
        try:
            have = tuple(int(x, 16) for x in have)
        except ValueError:
            return model, f"clock {i}: unknown value on a pin: uo_out={have[0]} uio_out={have[1]} uio_oe={have[2]}"
        if have != want:
            return model, (f"clock {i}: chip uo_out={have[0]:02x} uio_out={have[1]:02x} uio_oe={have[2]:02x}, "
                           f"model uo_out={want[0]:02x} uio_out={want[1]:02x} uio_oe={want[2]:02x}")
    if len(got) < len(cycles):
        return model, f"simulation stopped after {len(got)} of {len(cycles)} clocks"
    os.remove(vec)
    os.remove(out)
    return model, None


def plan(seeds, cycles):
    """(name, seed, cycles, program) of every session of a full run."""
    jobs = [(f"random{s}", s, cycles, None) for s in range(seeds)]
    jobs += [(f"stream{s}", 500 + s, cycles, "stream") for s in range(4)]
    jobs += [("extremes", 700, cycles, "extremes"), ("edges", 701, cycles, "edges"), ("long_queue", 702, cycles, "long queue")]
    jobs += [(f"detect_{kind}", seed, n, f"detect-{kind}") for kind, seed, n in stimulus.DETECTOR_SESSIONS]
    jobs += [(name, seed, cycles, program) for name, seed, program in stimulus.PULSE_SESSIONS]
    jobs += [(p, 1000 + i, cycles, p) for i, p in enumerate(stimulus.shipped_programs())]
    return jobs


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--seeds", type=int, default=30)
    ap.add_argument("--cycles", type=int, default=30000)
    ap.add_argument("--seed", type=int)
    ap.add_argument("--allow-fifo-bug", action="store_true")
    ap.add_argument("--require-coverage", action="store_true", help="fail unless every functional coverage bin is hit")
    args = ap.parse_args()
    sim = os.path.join(BUILD, "chip.vvp")
    build(sim)
    jobs = plan(args.seeds, args.cycles)
    if args.seed is not None:
        jobs = [j for j in jobs if j[1] == args.seed] or [(f"random{args.seed}", args.seed, args.cycles, None)]
    total, failed, clocks, start = chip_model.Coverage(), [], 0, time.time()
    for name, seed, n, program in jobs:
        cycles = stimulus.session(seed, n, program)
        model, error = run(sim, name, cycles, args.allow_fifo_bug)
        clocks += len(cycles)
        if error:
            failed.append((name, seed))
            print(f"FAIL {name} (seed {seed}): {error}", flush=True)
        else:
            total.merge(model.cov)
            print(f"ok   {name} (seed {seed}, {len(cycles)} clocks)", flush=True)
    print(f"\n{len(jobs) - len(failed)}/{len(jobs)} sessions passed, {clocks} clocks, {time.time() - start:.0f} s")
    print("\nfunctional coverage (passing sessions):")
    report, got, goal = total.report()
    print(report)
    if args.require_coverage and got < goal:
        print(f"FAIL functional coverage: {goal - got} bins not hit")
        return 1
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
