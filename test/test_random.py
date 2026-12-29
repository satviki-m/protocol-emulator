# The random test of run_random.py under cocotb: the same stimulus, model and scoreboard, driven through tb_vectors.v.
#   make -f Makefile.random                 (icarus)
#   make -f Makefile.random SIM=verilator
# RANDOM_SEEDS (default 6) random-table sessions, one stream session, the extremes session and every shipped program, in one simulation.
# ALLOW_FIFO_BUG=1 makes the model mimic src/byte_fifo.v's original full flag.
import os

import cocotb
from cocotb.triggers import Timer

import chip_model
import stimulus


@cocotb.test()
async def test_random_against_model(dut):
    seeds = int(os.environ.get("RANDOM_SEEDS", "6"))
    cycles = int(os.environ.get("RANDOM_CYCLES", "30000"))
    model = chip_model.Chip(fifo_bug=os.environ.get("ALLOW_FIFO_BUG") == "1")
    jobs = [(f"random{s}", s, None) for s in range(seeds)] + [("stream0", 500, "stream"), ("extremes", 700, "extremes"), ("edges", 701, "edges"),
            ("long_queue", 702, "long queue")] + \
           [(p, 1000 + i, p) for i, p in enumerate(stimulus.shipped_programs())]
    jobs += [(f"detect_{kind}", seed, f"detect-{kind}") for kind, seed, n in stimulus.DETECTOR_SESSIONS]
    length = {f"detect_{kind}": n for kind, seed, n in stimulus.DETECTOR_SESSIONS}
    dut.ena.value = 1
    for name, seed, program in jobs:            # every session starts with a reset; what is not reset carries over
        for i, (rst_n, ui_in, uio_in) in enumerate(stimulus.session(seed, length.get(name, cycles), program)):
            dut.clk.value = 0
            dut.rst_n.value = rst_n
            dut.ui_in.value = ui_in
            dut.uio_in.value = uio_in
            await Timer(5, unit="ns")
            want = model.cycle(rst_n, ui_in, uio_in)
            if i >= 3:
                have = (int(dut.uo_out.value), int(dut.uio_out.value), int(dut.uio_oe.value))
                assert have == want, f"{name} (seed {seed}) clock {i}: chip {have}, model {want}"
            dut.clk.value = 1
            await Timer(5, unit="ns")
        dut._log.info("ok %s (seed %d)", name, seed)
    dut._log.info("functional coverage:\n%s", model.cov.report()[0])
