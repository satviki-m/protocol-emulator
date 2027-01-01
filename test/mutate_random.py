#!/usr/bin/env python3
"""Does the random test notice a broken chip? Break one line of the RTL at a time and expect a mismatch.

  python test/mutate_random.py          (IVERILOG as for run_random.py)

While src/byte_fifo.v still has its original full flag, the model mimics it here, so that only the planted fault counts.
"""
import os
import shutil
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import run_random  # noqa: E402
import stimulus  # noqa: E402

MUTANTS = [
    ("engine_slice.v", "begin line <= sh[0]; sh <= {1'b0, sh[7:1]}; end",
     "begin line <= sh[7]; sh <= {1'b0, sh[7:1]}; end", "shift_out sends the wrong end of the register"),
    ("engine_slice.v", "dwell_cnt <= cur_half;", "dwell_cnt <= cur_dwell;", "resync waits a whole bit"),
    ("engine_slice.v", "3'd5: c1 <= sh[3:0];", "3'd5: c1 <= rx[3:0];", "c1 = sh reads rx"),
    ("pin_matrix.v", "(k % 3 != 2)", "1'b1", "cs_n can be open drain"),
    ("host_regs.v", "irq_at[i] <= 4'd1;", "irq_at[i] <= 4'd2;", "IRQ reset level"),
    ("host_regs.v", "&& !ctrl[e][0];", ";", "table writable while the engine runs"),
    ("tick_gen.v", "count + 16'd1 >= period", "count >= period", "tick one clock late"),
    ("tick_gen.v", "longer <= half && !longer", "longer <= half", "a period of x.5 clocks counts as x + 1"),
    ("host_spi_slave.v", "if (bit_count == 4'd15 && is_write) begin", "if (bit_count == 4'd15) begin",
     "a read access also writes"),
    ("stuff_tracker.v", "assign stuff_due = due;", "assign stuff_due = (run > limit);", "stuff bit a bit late"),
    ("engine_block.v", "assign busy       = active && (state != 0);", "assign busy       = (state != 0) || active;",
     "STATUS says busy when idle"),
    ("engine_block.v", "enable && !deselect_ff[1];", "enable && !deselect_ff[0];", "the select pin acts a clock early"),
    ("engine_slice.v", "width <= timer_next;", "width <= timer;", "pulse width one tick short"),
    ("engine_slice.v", "edge_now || (edge_seen && !evaluate)", "edge_seen && !evaluate", "an edge at state entry is lost"),
    ("tx_gate.v", "enable_sync[1] && enable_pin;", "enable_sync[1];", "releasing P2 does not stop the bus at once"),
    ("autodetect.v", "if (calm && quiet >= needed) begin state <= S_ENABLE; step <= 0; end",
     "begin state <= S_ENABLE; step <= 0; end", "the receiver starts in the middle of a word"),
    ("autodetect.v", "if (host_takes_over) bridging <= 1'b0;", ";", "bytes still passed on after the host took over"),
    ("sram_fifo.v", "{3'd0, arriving} < 4'd8;", "4'd0 < 4'd8;", "a byte arrives with no room for it"),
    ("sram_fifo.v", "mark <= rd;", "mark <= rd_next;", "`rewind` misses the first byte of the message"),
    ("queue_sram.v", "16'hFF00 : 16'h00FF", "16'hFFFF : 16'h00FF", "a byte overwrites its neighbour in the SRAM"),
    ("detect_measure.v", "= off_grid_w || no_break", "= no_break", "an edge off the bit grid is not held against the signal"),
    ("detect_measure.v", "burst[p] == 6'd22", "burst[p] == 6'd20", "PS/2 is looked for with 10 clocks"),
    ("detect_measure.v", "high <= 7'd66;", "high <= 7'd47;", "a long WS2812 pulse makes a bad cell"),
    ("detect_measure.v", "stable == 3'd4", "stable == 3'd0", "USB: the wires are looked at before both have changed"),
    ("detect_measure.v", "some_1 && !odd_1 && good_2", "some_1 && odd_1 && good_2", "Manchester: odd numbers of short pulses count as good"),
    ("detect_measure.v", "BREAK_UNITS = 7'd12", "BREAK_UNITS = 7'd15", "a break of 13 bits is held against the sender"),
    ("detect_measure.v", "&& count == 5'd31;", "&& count >= 5'd30;", "the gate trusts one frame too few"),
]


def original_fifo():
    return "(wr - rd) == DEPTH;" in open(os.path.join(run_random.SRC, "byte_fifo.v")).read()


def main():
    bug = original_fifo()
    work = os.path.join(run_random.BUILD, "mutant_src")
    sim = os.path.join(run_random.BUILD, "mutant.vvp")
    sessions = [(f"random{s}", s, None) for s in range(6)] + [("stream0", 500, "stream"), ("edges", 701, "edges"),
               ("long_queue", 702, "long queue")] + \
               stimulus.PULSE_SESSIONS + \
               [(p, 1000 + i, p) for i, p in enumerate(stimulus.shipped_programs())]
    detector = [(f"detect_{kind}", seed, f"detect-{kind}") for kind, seed, n in stimulus.DETECTOR_SESSIONS]
    length = {f"detect_{kind}": n for kind, seed, n in stimulus.DETECTOR_SESSIONS}
    cache, survived = {}, 0

    def run(name, seed, program):
        if name not in cache:
            cache[name] = stimulus.session(seed, length.get(name, 30000), program)
        return run_random.run(sim, "mutant", cache[name], bug)[1]

    # a session that fails on the real chip would "catch" anything
    run_random.build(sim)
    for name, seed, program in sessions + detector:
        error = run(name, seed, program)
        if error:
            print(f"the unmutated chip fails {name}: {error}")
            return 1
    for module, old, new, what in MUTANTS:
        shutil.rmtree(work, ignore_errors=True)
        shutil.copytree(run_random.SRC, work)
        path = os.path.join(work, module)
        text = open(path).read()
        assert text.count(old) == 1, f"mutation does not apply: {what}"
        open(path, "w").write(text.replace(old, new))
        run_random.build(sim, src=work)
        first = detector if module in ("tx_gate.v", "autodetect.v", "detect_measure.v") else []
        for name, seed, program in first + sessions:
            if run(name, seed, program):
                print(f"caught   {what:48s} by {name}", flush=True)
                break
        else:
            survived += 1
            print(f"SURVIVED {what}", flush=True)
    print(f"{len(MUTANTS) - survived}/{len(MUTANTS)} mutants caught")
    return 1 if survived else 0


if __name__ == "__main__":
    sys.exit(main())
