# AI usage

The competition asks entrants to say how AI was used. In short: **most of this repository was written by an AI coding
agent**, under the direction of the project owner.

## Tool and way of working

* Claude (Anthropic), run as a coding agent with a shell, the repository and a browser to read CI results.
* Several agent sessions worked in parallel, each in its own git worktree with its own area (engine and hardening,
  formal verification, protocol programs, host tools and protocol detection), coordinated by another session.
* The owner set the goals and made the design decisions, among them: two engines; detection that runs on the chip with as
  little host as possible; receive-only for anything inferred; and the conditions under which the chip may send
  ([autodetect.md](autodetect.md), section 6).

## What AI produced

Effectively all kinds of content here: the design document in the README, the Verilog in `src/`, the state-table
programs, the compiler and host tools, the Python models, the cocotb tests, the formal harnesses and properties, the CI
workflows and the documentation, including this file.

This file does not record which lines, if any, a person wrote or reviewed line by line.

## How AI-written work is checked

The same agent often wrote the design and the thing that checks it, so agreement between them is weak evidence on its
own. What guards against that:

* **Formal proofs** on the real RTL, run in CI. What is proved, what is only bounded and what is only tested is listed in
  [README section 9.4](../README.md#94-what-is-proved-and-what-is-tested).
* **Mutation checks:** several proof jobs rebuild a deliberately broken design or program and fail if it still passes
  (which jobs: section 9.4).
* **Simulation** (cocotb) against Python models of the other side of each protocol, and co-simulation of the host tools
  and detector model against the RTL.
* **CI** on every push: tests, proofs, host tests and the Tiny Tapeout flow.

Limits of this: the golden model of the engine and the peer models were written inside the project, with the RTL at hand,
so they are not independent specifications. Nothing has run on silicon or against a real device.

## Where the AI got it wrong

Kept because it says more about the method than the successes do.

| Mistake | How it was found |
|---------|------------------|
| The byte FIFO stops reporting "full" once its pointers wrap, so unread data is overwritten. The overflow test passed because it starts from reset, and the FIFOs were not proved | Co-simulating the detector RTL: bytes went missing while the "bytes lost" flag stayed 0 |
| A board example used Python step slices, which MicroPython does not have | Checking the MicroPython documentation |
| The first I2C receive template sampled the acknowledge clock as data | Loading it into the RTL in simulation |
| The first detector model could not decode traffic without pauses, or listening that started mid-message, although its tests passed | Measuring with random traffic instead of the written cases |
| The detector was first built to run on a PC, which was not what the project needed | The owner |

At the time of writing the FIFO fix has been reported but is not in this branch.
