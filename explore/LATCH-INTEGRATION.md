# Latch state table: what integrating it takes

## The change

* `src/table_mem.v` only. Same module name and ports, so `engine_block`, `info.yaml`, `test/Makefile` and the testbench
  are untouched. No conflict with the pulse-timer or detector changes.
* `formal/table_mem/` (new) and one step in `.github/workflows/formal.yaml`.

## The flow (read from the logs of gds run 7)

| Point | Finding | What the source does |
|---|---|---|
| Lint | runs Verilator with `--Werror-LATCH`, so an inferred latch **fails the run** | names the cell `sg13cmos5l_dlhq_1` when `SCL_sg13cmos5l_stdcell` is defined (lint defines it, and gets the cell's black box) |
| Synthesis | `SYNTH_LATCH_MAP` maps inferred latches to `dlhq_1` as well | works whether or not synthesis has the define |
| PDK switch | `gds.yaml` allows `ihp-sg13g2` | second branch for `sg13g2_dlhq_1` |
| Config | no `config.json` or SDC change | |
| Gate-level test | `test/Makefile` already compiles the standard-cell and primitive models, latches included | nothing |

Port names `Q`, `D`, `GATE` are from the sg13g2 Verilog model and LibreLane's `latch_map.v` (read on GitHub). The
`sg13cmos5l` model was **not** read; its cell name appears in the run's logs. A wrong port name would fail at lint.

## Timing

* Write: `we` and `waddr` sampled; one clock with the word's gate open; gate closes. `wdata` must hold for that clock.
  Host link: proved for any SPI pin waveform (next write is at least a whole transaction away). Detector loader
  (`autodetect.v` on the gds branch): by reading, its next staging write is two clocks after a commit (it writes the
  state number first). **If anyone later streams words back to back, this breaks**: add an assertion, or a holding
  register in `table_mem` (about 2,500 um2 per table).
* Static timing: the gates are data signals, not clocks. Expect the tool to report the latch enables as unclocked, to
  time nothing that starts at a latch (the table is constant while an engine runs) and possibly to time the staging
  register through an open latch into engine logic. The path through the next-state select into the read multiplexer is
  still timed from flip-flops. **Read the latch and unconstrained-endpoint lines of the first gds report.**
* A reset during a write can leave that word wrong. Tables are undefined after power-up and are uploaded again anyway.

## Not done

* No gds, precheck or gate-level run. Nothing has been pushed.
* Verilator is not installed here, so the lint behaviour is reasoned from the run's command line, not tried.
* The proofs are for 4 words of 3 bits (table) and 2 engines of 4 states (host link); the structure repeats.
