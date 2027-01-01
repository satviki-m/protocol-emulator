#!/usr/bin/env python3
"""The cases of stress.py on the detector's Verilog (Icarus): is what it decides the same as in the model?

    python sw/model/stress_rtl.py [cases per protocol and condition, default 5] [first seed, default 0] [--jobs=3]
                                  [--part=k/n: only every n-th case from the k-th, k = 0..n-1]

Compared, for every case, is the first decision that names a protocol or loads a receiver: the features, the protocol, the
program and its settings. (That a receiver's frames are judged as in the model is compared by test/run_random.py.)
IVERILOG names the directory of iverilog and vvp if they are not on the path.
"""
import concurrent.futures
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.join(HERE, "..", "..")
sys.path.insert(0, HERE)
import autodetect  # noqa: E402
import stress  # noqa: E402

PROGRAMS = {0: None, 1: "clocked_rx", 2: "clocked_rx9", 3: "can_frame_rx_var", 4: "uart_rx", 6: "uart_rx_parity"}


def tool(name):
    return os.path.join(os.environ.get("IVERILOG", ""), name)


def build(out):
    sources = [os.path.join(ROOT, "test", "tb_stress_detect.v")]
    sources += [os.path.join(ROOT, "src", f) for f in ("autodetect.v", "detect_measure.v", "autodetect_rom.v")]
    subprocess.check_call([tool("iverilog"), "-g2012", "-I", os.path.join(ROOT, "src"), "-o", out] + sources)


def run_rtl(binary, runs, folder, name):
    path = os.path.join(folder, name)
    with open(path, "w") as f:
        for i, (a, b, n) in enumerate(runs):
            if i == len(runs) - 1 and n >= autodetect.SAT:
                n = autodetect.SAT + 1000           # enough silence for the detector to decide
            f.write("%d %d %d\n" % (a, b, n))
    text = subprocess.run([tool("vvp"), binary, "+wave=" + path.replace("\\", "/")], capture_output=True,
                          text=True, check=True).stdout
    os.remove(path)
    lines = [line for line in text.splitlines() if line.startswith(("R ", "NONE"))]
    if not lines:
        raise RuntimeError(text)
    return decision(lines[0])


def decision(line):
    if line == "NONE":
        return None
    matched, entry, features, wanted, loadable, clock_b, falling, half, length, idle, unit, ticks, odd = \
        (int(v) if v.isdigit() else 0 for v in line.split()[1:])      # x: never measured, and not used either
    if not matched and not loadable:
        return None
    program = PROGRAMS[wanted] if loadable else None
    found = {"protocol": autodetect.SIGNATURES[entry]["name"] if matched else "clocked" if wanted in (1, 2) else "asynchronous",
             "matched": bool(matched), "program": program, "features": features}
    if str(program).startswith("clocked"):
        found.update(clock_pin=clock_b, sample="falling" if falling else "rising", half_period=half)
    elif program:
        found.update(period=ticks / 2, frame_length=length, idle=idle, unit=unit, parity=odd if wanted == 6 else None)
    return found


def run_model(runs):
    filters = (autodetect.FILTER_CLOCKS, autodetect.SLOW_FILTER_CLOCKS) * (stress.ATTEMPTS // 2)
    for filter_clocks in filters:
        result, used = stress.attempt(autodetect.deglitch(runs, filter_clocks))
        if result["matched"] or result["program"]:
            p, program = result["parameters"], result["program"]
            found = {k: result[k] for k in ("protocol", "matched", "program", "features")}
            if str(program).startswith("clocked"):
                found.update({k: p[k] for k in ("clock_pin", "sample", "half_period")})
            elif program:
                found.update({k: p.get(k) for k in ("period", "frame_length", "idle", "unit", "parity")})
            return found
        runs = stress.skip(runs, used)
        if not runs:
            break


def one(job):
    binary, folder, kind, condition, seed = job
    runs, _ = stress.make_case(kind, condition, seed)
    return kind, condition, seed, run_rtl(binary, runs, folder, "%s_%s_%d.txt" % (kind.replace("/", ""), condition, seed)), run_model(runs)


def main():
    numbers = [int(a) for a in sys.argv[1:] if a.isdigit()]
    cases, first = (numbers + [5, 0][len(numbers):])[:2]
    jobs_at_once = next((int(a[7:]) for a in sys.argv[1:] if a.startswith("--jobs=")), 3)
    part, parts = next((map(int, a[7:].split("/")) for a in sys.argv[1:] if a.startswith("--part=")), (0, 1))
    with tempfile.TemporaryDirectory() as folder:
        binary = os.path.join(folder, "detect.vvp")
        build(binary)
        jobs = [(binary, folder, kind, condition, seed) for condition in stress.CONDITIONS for kind in stress.TRAFFIC
                for seed in range(first, first + cases)][part::parts]
        with concurrent.futures.ThreadPoolExecutor(jobs_at_once) as pool:
            done = list(pool.map(one, jobs))
    differ = [r for r in done if r[3] != r[4]]
    print("%d cases, %d with a decision, %d decided differently" % (len(done), sum(r[4] is not None for r in done), len(differ)))
    for kind, condition, seed, rtl, model in differ:
        print("  %s | %s | seed %d\n    Verilog %s\n    model   %s" % (kind, condition, seed, rtl, model))
    return bool(differ)


if __name__ == "__main__":
    sys.exit(main())
