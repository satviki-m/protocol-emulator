#!/usr/bin/env python3
"""The cases of stress.py, run on the detector's Verilog (Icarus) and scored the same way.

    python sw/model/stress_rtl.py [cases per protocol and condition, default 5] [first seed, default 0] [--jobs=3]

The model is run on the same cases, so the two can be compared case by case. IVERILOG names the directory of
iverilog and vvp if they are not on the path.
"""
import collections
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

PROGRAMS = {0: None, 1: "clocked_rx", 2: "clocked_rx9", 3: "can_frame_rx_var", 4: "uart_rx"}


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
    empty = {"protocol": "unknown", "known": False, "program": None, "parameters": {}}
    if lines[0] == "NONE":
        return empty
    known, entry, features, wanted, loadable, clock_b, falling, period, length, idle, unit, half = map(int, lines[0].split()[1:])
    program = PROGRAMS[wanted]
    name = autodetect.SIGNATURES[entry]["name"] if known else \
        ("clocked" if wanted in (1, 2) else "asynchronous" if wanted == 4 else "unknown")
    return {"protocol": name, "known": bool(known), "program": program if loadable else None, "features": features,
            "parameters": {"clock_pin": clock_b, "sample": "falling" if falling else "rising",
                           "frame_bits": 9 if features & autodetect.NINE_BITS else 8, "period": period,
                           "frame_length": length, "idle": idle, "unit": unit, "half_period": half}}


def one(job):
    binary, folder, kind, condition, seed = job
    raw, truth = stress.make_case(kind, condition, seed)
    rtl = run_rtl(binary, raw, folder, "%d.txt" % abs(hash((kind, condition, seed))))
    model = stress.detect(raw)
    return kind, condition, seed, stress.score(rtl, truth), stress.score(model, truth), rtl, model, truth


def main():
    numbers = [int(a) for a in sys.argv[1:] if a.isdigit()]
    cases, first = (numbers + [5, 0][len(numbers):])[:2]
    jobs_at_once = next((int(a[7:]) for a in sys.argv[1:] if a.startswith("--jobs=")), 3)
    with tempfile.TemporaryDirectory() as folder:
        binary = os.path.join(folder, "detect.vvp")
        build(binary)
        jobs = [(binary, folder, kind, condition, seed) for condition in stress.CONDITIONS for kind in stress.TRAFFIC
                for seed in range(first, first + cases)]
        with concurrent.futures.ThreadPoolExecutor(jobs_at_once) as pool:
            done = []
            for result in pool.map(one, jobs):
                done.append(result)
                if len(done) % 108 == 0:
                    print("%d of %d" % (len(done), len(jobs)), flush=True)
    for label, column in (("Verilog", 3), ("model, same cases", 4)):
        table = collections.defaultdict(collections.Counter)
        for r in done:
            table[(r[0], r[1])][r[column]] += 1
        print("\n==== %s\nby condition" % label)
        stress.report(table, 1, stress.CONDITIONS)
        print("\nby traffic")
        stress.report(table, 0, stress.TRAFFIC)
        total = collections.Counter(r[column] for r in done)
        print("\nall:", {o: total[o] for o in stress.OUTCOMES}, "of", len(done))
    differ = [r for r in done if r[3] != r[4]]
    print("\ncases scored differently: %d" % len(differ))
    for kind, condition, seed, rtl_score, model_score, rtl, model, truth in differ:
        print("  %-22s %-20s seed %-4d verilog %-8s model %s" % (kind, condition, seed, rtl_score, model_score))
    for kind, condition, seed, rtl_score, model_score, rtl, model, truth in done:
        if rtl_score in ("guess", "LIE"):
            print("wrong: %s | %s | %d | %s | got %s %s | truth %s" % (kind, condition, seed, rtl_score,
                  rtl["protocol"], rtl["program"], truth))


if __name__ == "__main__":
    main()
