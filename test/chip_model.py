# Cycle-accurate reference model of the whole chip, used as the scoreboard of the random tests.
#
# Written from the module header comments, the register map in src/host_regs.v and the word layout in
# sw/compiler/smc.py. It was written in this project with the RTL at hand, so it is a second description of the chip,
# not an independent specification.
#
# One call of `cycle(rst_n, ui_in, uio_in)` is one clock: it returns the pins as they are with these inputs, before the
# rising edge, and then advances. The registers the hardware does not reset start at 0 (test/tb_vectors.v does the same).
#
# The protocol detector and its transmit gate are in detector_model.py.
#
# `coverage` collects functional coverage as the model runs: see `goals()` for what there is to hit.

import detector_model

N, AB, NS = 2, 5, 32
AW = 4 + AB
W = 3 * AW + 24

CONDITIONS = ["always", "c0_zero", "tx_nonempty", "never", "rx_lsb", "arb_lost", "stuff_due", "in_low", "in_high",
              "c1_zero", "se0", "in2_low", "in2_high", "edge", "long_pulse", "timeout", "crc_ok", "stuff_error",
              "rx_match"]
BLOCK_OPS = ["none", "pull", "shift_out", "shift_out_msb", "sample", "push", "push_c0", "push_time", "send_raw",
             "send_data", "send_crc", "send_stuff", "recv_raw", "recv_data", "rx_start", "push_status"]
C1_OPS = ["none", "load", "dec", "inc", "from_rx", "from_sh", "rewind", "keep"]

# address -> (name, "r", "w" or "rw")
REGISTERS = {
    0x00: ("ID", "r"), 0x01: ("STATUS", "r"), 0x02: ("SEL", "rw"), 0x03: ("CTRL", "rw"), 0x04: ("PERIOD_LO", "rw"),
    0x05: ("PERIOD_HI", "rw"), 0x06: ("TBL_STATE", "rw"), 0x07: ("TBL_B0", "rw"), 0x08: ("TBL_B1", "rw"),
    0x09: ("TBL_B2", "rw"), 0x0A: ("TBL_B3", "rw"), 0x0B: ("TBL_B4", "rw"), 0x0C: ("TBL_B5", "rw"),
    0x0D: ("TBL_COMMIT", "w"), 0x0E: ("PIN_LINE", "rw"), 0x0F: ("PIN_SCK", "rw"), 0x10: ("PIN_CS", "rw"),
    0x11: ("PIN_IN", "rw"), 0x12: ("TX_DATA", "w"), 0x13: ("RX_DATA", "r"), 0x14: ("FIFO_STATUS", "r"),
    0x15: ("FIFO_CLEAR", "w"), 0x16: ("TBL_B6", "rw"), 0x17: ("PIN_IN2", "rw"), 0x18: ("CRC_WIDTH", "rw"),
    0x19: ("CRC_POLY_LO", "rw"), 0x1A: ("CRC_POLY_HI", "rw"), 0x1B: ("CRC_INIT_LO", "rw"),
    0x1C: ("CRC_INIT_HI", "rw"), 0x1D: ("CRC_RES_LO", "rw"), 0x1E: ("CRC_RES_HI", "rw"),
    0x1F: ("CRC_INVERT", "rw"), 0x20: ("STUFF", "rw"), 0x21: ("IRQ_LEVEL", "rw"),
    0x22: ("PULSE_LONG", "rw"), 0x23: ("PULSE_TIMEOUT", "rw"), 0x24: ("MODE", "rw"),
    0x25: ("MATCH", "rw"), 0x26: ("MASK", "rw"), 0x27: ("PIN_SELECT", "rw"),
    0x28: ("AUTO", "rw"), 0x29: ("AUTO_ENTRY", "r"), 0x2A: ("AUTO_FEAT_LO", "r"), 0x2B: ("AUTO_FEAT_HI", "r"),
    0x2C: ("AUTO_UNIT0", "r"), 0x2D: ("AUTO_UNIT1", "r"), 0x2E: ("AUTO_UNIT2", "r"), 0x2F: ("AUTO_FRAME", "r"),
}


def goals():
    """Every functional coverage bin, by group."""
    g = {}
    g["condition seen true"] = [c for i, c in enumerate(CONDITIONS) if i != 3]
    g["condition seen false"] = [c for i, c in enumerate(CONDITIONS) if i != 0]
    g["arc taken"] = ["arc0", "arc1", "default"]
    g["block op executed"] = BLOCK_OPS
    g["block op x stuff_en"] = [f"{BLOCK_OPS[o]}/stuff={s}" for o in (8, 9, 10, 11, 12, 13) for s in (0, 1)]
    g["block op x nrzi_en"] = [f"{BLOCK_OPS[o]}/nrzi={s}" for o in (8, 9, 10, 11, 12, 13) for s in (0, 1)]
    g["counter op"] = ["c0 none", "c0 load", "c0 dec", "c0 inc", "c0 dec skipped on a stuff bit"] + \
                      [f"c1 {n}" for n in C1_OPS]
    g["pin action"] = [f"{p} {a}" for p in ("line", "sck", "cs") for a in ("hold", "low", "high", "code3")]
    g["state number entered"] = [str(i) for i in range(NS)]
    g["engine events"] = ["resync", "stuff error seen", "crc ok pushed", "crc bad pushed", "refill from fifo",
                          "pull from empty fifo", "tx overflow (push when full)", "rx overflow",
                          "rx fifo full", "tx fifo full", "irq raised", "pin conflict", "open drain releases a pin",
                          "read own chip output", "dwell 0", "dwell 31", "reset while running", "deselected"]
    g["register read"] = [n for a, (n, m) in sorted(REGISTERS.items()) if "r" in m] + ["unmapped"]
    g["register write"] = [n for a, (n, m) in sorted(REGISTERS.items()) if "w" in m] + ["unmapped", "read-only"]
    g["register access, no engine selected"] = ["read", "write"]
    g["table write"] = ["accepted", "refused: engine enabled"]
    g["detector state"] = ["off", "clear", "listen", "rates", "match", "choose", "load", "wait", "enable", "run"]
    g["detector result"] = ["matched", "inferred", "nothing loadable"]
    g["detector signature matched"] = ["I2C", "CAN", "UART", "SPI", "PS/2", "WS2812", "USB low-speed", "Manchester"]
    g["detector events"] = ["host start", "host stop", "host takes over", "byte passed on", "calibration byte",
                            "bytes lost", "protocol known", "receiver found wrong", "break seen", "frames confirmed", "gate open", "pad pulled low"]
    return g


class Coverage:
    def __init__(self):
        self.hits = {k: {} for k in goals()}
        self.arcs = set()           # (table id, state, arc) triples exercised

    def hit(self, group, name):
        d = self.hits[group]
        d[name] = d.get(name, 0) + 1

    def merge(self, other):
        for g, d in other.hits.items():
            for k, v in d.items():
                self.hits[g][k] = self.hits[g].get(k, 0) + v
        self.arcs |= other.arcs

    def report(self):
        lines, total, got = [], 0, 0
        for group, bins in goals().items():
            missing = [b for b in bins if not self.hits[group].get(b)]
            total += len(bins)
            got += len(bins) - len(missing)
            lines.append(f"  {group:38s} {len(bins) - len(missing):3d}/{len(bins):<3d}" +
                         (f"  missing: {', '.join(missing)}" if missing else ""))
        lines.append(f"  {'TOTAL':38s} {got:3d}/{total:<3d}  ({100 * got / total:.1f} %)")
        return "\n".join(lines), got, total


class Fifo:
    """A queue of `depth` bytes (a power of two)."""

    def __init__(self, bug, depth):
        self.depth = depth
        self.mem = [0] * depth
        self.wr = self.rd = 0
        self.overflow = False
        self.bug = bug              # model src/byte_fifo.v's full flag as it was first written (32-bit subtraction)

    level = property(lambda s: (s.wr - s.rd) % (2 * s.depth))
    empty = property(lambda s: s.wr == s.rd)
    full = property(lambda s: (s.wr - s.rd) == s.depth if s.bug else s.level == s.depth)
    head = property(lambda s: s.mem[s.rd % s.depth])

    def step(self, rst_n, clear, push, din, pop):
        full, empty = self.full, self.empty
        if push and not full:
            self.mem[self.wr % self.depth] = din
        if not rst_n or clear:
            self.wr = self.rd = 0
            self.overflow = False
            return
        if push and full:
            self.overflow = True
        if push and not full:
            self.wr = (self.wr + 1) % (2 * self.depth)
        if pop and not empty:
            self.rd = (self.rd + 1) % (2 * self.depth)


class LongFifo:
    """The transmit queue of engine 0: 2048 bytes in an SRAM behind a queue of 8. The same parts as src/sram_fifo.v, clock
    for clock, because the refill after a `rewind` and the byte that a pull from the empty queue gives can be seen on
    the pins. That these parts make a queue is proved in formal/sram_fifo."""

    def __init__(self):
        self.mem = [0] * 2048
        self.front = Fifo(False, 8)
        self.wr = self.fetch = self.rd = self.mark = 0
        self.kept = self.arriving = False
        self.rdata = 0

    empty = property(lambda s: s.front.empty)
    head = property(lambda s: s.front.head)
    full = property(lambda s: (s.wr - s.mark) % 4096 == 2048)

    def step(self, rst_n, clear, push, din, pop, keep, rewind, idle):
        clear = clear or not rst_n
        store = push and not self.full and not clear
        room = self.front.level + self.arriving < 8
        direct = store and self.fetch == self.wr and not self.arriving and room
        copy = not store and self.fetch != self.wr and room and not clear
        rd_next = (self.rd + (pop and not self.empty)) % 4096
        self.front.step(rst_n, clear or rewind, direct or self.arriving, self.rdata if self.arriving else din, pop)
        if store:
            self.mem[self.wr % 2048] = din
        if copy:
            self.rdata = self.mem[self.fetch % 2048]
        self.arriving = bool(copy and not rewind)
        if clear:
            self.wr = self.fetch = self.rd = self.mark = 0
            self.kept = False
            return
        self.wr = (self.wr + store) % 4096
        if rewind:
            self.rd = self.fetch = self.mark
            self.kept = False
            return
        self.fetch = (self.fetch + (direct or copy)) % 4096
        if keep:
            self.mark, self.kept = self.rd, True
        elif idle or not self.kept:
            self.mark, self.kept = rd_next, False
        self.rd = rd_next


class Stuff:
    def __init__(self):
        self.run, self.last, self.due = 0, 0, 0     # due: a flip-flop in src/stuff_tracker.v

    def step(self, restart, step, bit, only_ones, limit):
        if restart:
            self.run, self.last = 0, 0
        elif step:
            if only_ones:
                self.run = (self.run + 1) & 15 if bit else 0
            else:
                self.run = (self.run + 1) & 15 if bit == self.last else 1
            self.last = bit
        self.due = int(self.run >= limit)


def field(word, lo, width):
    return (word >> lo) & ((1 << width) - 1)


class Engine:
    def __init__(self, index, cov, fifo_bug):
        self.index, self.cov = index, cov
        self.table = [0] * NS
        self.tx, self.rx = LongFifo() if index == 0 else Fifo(fifo_bug, 8), Fifo(fifo_bug, 16)
        self.sync = [0, 0]          # the two input synchronisers: [first flop, second flop] for each pin
        self.sync2 = [0, 0]
        self.deselect = [0, 0]
        self.count = 0              # tick generator
        self.miso_q = 0
        self.cur = 0
        self.state = self.dwell = self.c0 = self.c1 = self.sh = self.left = self.rxr = 0
        self.line, self.sck, self.cs = 1, 0, 1
        self.t_crc = self.x_crc = 0
        self.x_ok = 0
        self.crc_mask = self.crc_msb = 0                     # src/crc_serial.v keeps the decoded width a clock behind
        self.t_stuff, self.x_stuff = Stuff(), Stuff()
        self.t_prev = self.x_prev = 1
        self.x_err = 0
        self.longer = 0
        self.timer = self.pulse = self.seen = 0     # pulse timer: ticks since an edge, last width, edge since entry

    def step(self, rst_n, cfg, pin1, pin2, deselect, tbl_we, waddr, wdata, tx_push, tx_byte, rx_pop, clear):
        """One clock. `cfg` is the register set of this engine; pin1/pin2 are the raw inputs from the pin matrix."""
        cov = self.cov
        enable = cfg.ctrl & 1 and not self.deselect[1]      # and selected
        stuff_en, nrzi_en, resync_en = cfg.ctrl >> 1 & 1, cfg.ctrl >> 2 & 1, cfg.ctrl >> 4 & 1
        limit, only_ones = cfg.stuff & 15, cfg.stuff >> 4
        width, poly, init, residue, invert = cfg.width, cfg.poly, cfg.init, cfg.residue, cfg.invert
        miso, miso2 = self.sync[1], self.sync2[1]
        erst = rst_n and enable
        last = self.count >= cfg.period if self.longer else ((self.count + 1) & 0xFFFF) >= cfg.period
        tick = enable and last
        mask = 0xFFFF >> ((16 - width) & 31)
        msb = (width - 1) & 15
        kept = self.crc_mask                                # decoded from `width` a clock ago

        # ---- the next state, from the word of the current one ----
        due = self.t_stuff.due
        t_due = stuff_en and due
        cv = [1, self.c0 == 0, not self.tx.empty, 0, self.rxr & 1, (self.rxr & 1) != self.line, t_due,
              not miso, miso, self.c1 == 0, not miso and not miso2, not miso2, miso2,
              self.seen, self.pulse >= cfg.long, self.timer >= cfg.timeout,
              self.x_ok, self.x_err, ((self.rxr ^ cfg.match) & cfg.mask) == 0]
        cv += [0] * (32 - len(cv))                                          # codes with no condition: never true
        edge = miso != self.miso_q
        level_in = int(self.pulse >= cfg.long) if cfg.mode & 1 else miso        # what `sample` and recv_* take
        # 5-bit conditions: bit 4 of arc 0's and arc 1's is in the default arc's spare condition bits
        arcs = [(field(self.cur, i * AW + AB, 4) | (field(self.cur, 2 * AW + AB + i, 1) << 4 if i < 2 else 0),
                 field(self.cur, i * AW, AB)) for i in range(3)]
        taken = 0 if cv[arcs[0][0]] else 1 if cv[arcs[1][0]] else 2
        nxt = arcs[taken][1]
        nw = self.table[nxt]
        f_ctr, f_line, f_sck, f_cs = field(nw, 3 * AW, 2), field(nw, 3 * AW + 2, 2), field(nw, 3 * AW + 4, 2), \
            field(nw, 3 * AW + 6, 2)
        op, f_dwell = field(nw, 3 * AW + 8, 4), field(nw, 3 * AW + 12, 5)
        f_cval, f_c1 = field(nw, 3 * AW + 17, 4), field(nw, 3 * AW + 21, 3)

        evaluate = tick and self.dwell == 0
        send = evaluate and 8 <= op <= 11
        takes = send and op <= 9
        refill = takes and self.left == 0
        pull = evaluate and op == 1
        recv = evaluate and op in (12, 13)
        rx_start = evaluate and op == 14
        tx_data, tx_valid = self.tx.head, not self.tx.empty
        pop = erst and (pull or refill)
        push = erst and evaluate and op in (5, 6, 7, 15)
        crc_ok = self.x_ok                                  # registered (src/rx_pipeline.v)
        push_data = (self.x_err << 1 | crc_ok) if op == 15 else self.pulse if op == 7 else self.c0 if op == 6 else self.rxr

        # ---- transmit pipeline ----
        databit = (tx_data >> 7) & 1 if refill else (self.sh >> 7) & 1
        crcbit = ((self.t_crc >> msb) & 1) ^ invert
        stuffbit = 0 if only_ones else self.t_stuff.last ^ 1
        wbit = crcbit if op & 3 == 2 else stuffbit if op & 3 == 3 else databit
        nrz = self.t_prev if wbit else self.t_prev ^ 1
        level = nrz if nrzi_en else wbit

        # ---- receive pipeline ----
        x_due = self.x_stuff.due
        bit = int(level_in == self.x_prev) if nrzi_en else level_in
        valid = recv and not (stuff_en and x_due)
        stuff_error = recv and stuff_en and x_due and bit != (0 if only_ones else self.x_stuff.last ^ 1)

        # ---- resync ----
        cur_op = field(self.cur, 3 * AW + 8, 4)
        resync = resync_en and miso != self.miso_q and cur_op in (12, 13) and not evaluate

        if erst and evaluate:
            for i in range(taken + 1 if taken < 2 else 2):
                name = CONDITIONS[arcs[i][0]] if arcs[i][0] < len(CONDITIONS) else f"code {arcs[i][0]}"
                cov.hit("condition seen true" if cv[arcs[i][0]] else "condition seen false", name)
            cov.hit("arc taken", ("arc0", "arc1", "default")[taken])
            cov.arcs.add((self.index, self.state, taken))
            cov.hit("block op executed", BLOCK_OPS[op])
            if 8 <= op <= 13:
                cov.hit("block op x stuff_en", f"{BLOCK_OPS[op]}/stuff={stuff_en}")
                cov.hit("block op x nrzi_en", f"{BLOCK_OPS[op]}/nrzi={nrzi_en}")
            cov.hit("counter op", ("c0 none", "c0 load", "c0 dec", "c0 inc")[f_ctr])
            cov.hit("counter op", f"c1 {C1_OPS[f_c1]}")
            for name, a in (("line", f_line), ("sck", f_sck), ("cs", f_cs)):
                cov.hit("pin action", f"{name} {('hold', 'low', 'high', 'code3')[a]}")
            cov.hit("state number entered", str(nxt))
            if f_ctr == 2 and op in (12, 13) and not valid:
                cov.hit("counter op", "c0 dec skipped on a stuff bit")
            if refill:
                cov.hit("engine events", "refill from fifo")
            if (pull or refill) and not tx_valid:
                cov.hit("engine events", "pull from empty fifo")
            if stuff_error:
                cov.hit("engine events", "stuff error seen")
            if push and op == 15:
                cov.hit("engine events", "crc ok pushed" if crc_ok else "crc bad pushed")
            if f_dwell in (0, 31):
                cov.hit("engine events", f"dwell {f_dwell}")
        if erst and resync:
            cov.hit("engine events", "resync")
        if rst_n and tx_push and self.tx.full:
            cov.hit("engine events", "tx overflow (push when full)")
        if rst_n and push and self.rx.full:
            cov.hit("engine events", "rx overflow")
        if self.tx.full:
            cov.hit("engine events", "tx fifo full")
        if self.rx.full:
            cov.hit("engine events", "rx fifo full")
        if not erst and self.state != 0:
            cov.hit("engine events", "reset while running")

        # ---- clock edge ----
        self.miso_q = miso
        self.sync = [pin1, self.sync[0]]
        self.sync2 = [pin2, self.sync2[0]]
        self.deselect = [deselect, self.deselect[0]]
        self.longer = 0 if (not rst_n or not enable) else int(cfg.mode & 2 and not self.longer) if last else self.longer
        self.count = 0 if (not rst_n or not enable or last) else (self.count + 1) & 0xFFFF
        word0 = self.table[0]
        if tbl_we:
            self.table[waddr] = wdata

        # CRC, stuffer and NRZI registers
        if not erst or pull:
            self.t_crc = init & mask
        elif send and op == 10:
            self.t_crc = (self.t_crc << 1) & kept
        elif send and op == 9:
            fb = ((self.t_crc >> self.crc_msb) & 1) ^ databit
            self.t_crc = ((self.t_crc << 1) & kept) ^ (poly & kept if fb else 0)
        self.t_stuff.step(not erst or pull, send and stuff_en, wbit, only_ones, limit)
        if not erst or pull:
            self.t_prev = 1
        elif send:
            self.t_prev = nrz
        if not erst or rx_start:
            self.x_crc = init & mask
        elif valid and op == 13:
            fb = ((self.x_crc >> self.crc_msb) & 1) ^ bit
            self.x_crc = ((self.x_crc << 1) & kept) ^ (poly & kept if fb else 0)
        self.x_ok = int(self.x_crc == (residue & mask))      # the flag follows the register it is taken from
        self.crc_mask, self.crc_msb = mask, msb
        self.x_stuff.step(not erst or rx_start, recv and stuff_en, bit, only_ones, limit)
        if not erst or rx_start:
            self.x_prev = 1
        elif recv:
            self.x_prev = level_in
        if not erst or rx_start:
            self.x_err = 0
        elif stuff_error:
            self.x_err = 1

        # the FIFOs (the engine's view of them was sampled above)
        keep, rewind = (bool(erst and evaluate and f_c1 == code) for code in (7, 6))
        if self.index == 0:
            self.tx.step(rst_n, clear, tx_push, tx_byte, pop, keep, rewind, self.state == 0)
        else:
            self.tx.step(rst_n, clear or rewind, tx_push, tx_byte, pop)
        self.rx.step(rst_n, clear, push, push_data, rx_pop)
        self.received = (push_data if push else None, op == 15)

        # pulse timer
        if not erst:
            self.timer = self.pulse = self.seen = 0
        else:
            self.seen = int(edge or (self.seen and not evaluate))
            ticks = self.timer + 1 if tick and self.timer != 255 else self.timer
            if edge:
                self.pulse, self.timer = ticks, 0
            else:
                self.timer = ticks

        # engine registers
        if not erst:
            self.state = 0
            self.cur = word0
            self.line = 0 if field(word0, 3 * AW + 2, 2) == 1 else 1
            self.sck = 1 if field(word0, 3 * AW + 4, 2) == 2 else 0
            self.cs = 0 if field(word0, 3 * AW + 6, 2) == 1 else 1
            self.c0 = self.c1 = self.sh = self.left = self.rxr = 0
            self.dwell = field(word0, 3 * AW + 12, 5)
            return
        cur_half = field(self.cur, 3 * AW + 12, 5) >> 1
        if tick:
            if self.dwell:
                self.dwell -= 1
            else:
                old_sh, old_rx = self.sh, self.rxr
                self.state, self.cur, self.dwell = nxt, nw, f_dwell
                if f_line in (1, 2):
                    self.line = f_line - 1
                if f_sck in (1, 2):
                    self.sck = f_sck - 1
                if f_cs in (1, 2):
                    self.cs = f_cs - 1
                if op == 1:
                    self.sh, self.left = tx_data, 8
                elif op == 2:
                    self.line, self.sh = old_sh & 1, old_sh >> 1
                elif op == 3:
                    self.line, self.sh = old_sh >> 7, (old_sh << 1) & 0xFF
                elif op == 4:
                    self.rxr = ((old_rx << 1) | level_in) & 0xFF
                elif op in (12, 13) and valid:
                    self.rxr = ((old_rx << 1) | bit) & 0xFF
                elif op in (8, 9):
                    self.line = level
                    if refill:
                        self.sh, self.left = (tx_data << 1) & 0xFF, 7
                    else:
                        self.sh, self.left = (old_sh << 1) & 0xFF, (self.left - 1) & 15
                elif op in (10, 11):
                    self.line = level
                if f_ctr == 1:
                    self.c0 = f_cval
                elif f_ctr == 2 and not (op in (12, 13) and not valid):
                    self.c0 = (self.c0 - 1) & 15
                elif f_ctr == 3:
                    self.c0 = (self.c0 + 1) & 15
                if f_c1 == 1:
                    self.c1 = f_cval
                elif f_c1 == 2:
                    self.c1 = (self.c1 - 1) & 15
                elif f_c1 == 3:
                    self.c1 = (self.c1 + 1) & 15
                elif f_c1 == 4:
                    self.c1 = old_rx & 15
                elif f_c1 == 5:
                    self.c1 = old_sh & 15
        if resync:
            self.dwell = cur_half


class Config:
    def __init__(self, index):
        self.index = index
        self.reset()

    def reset(self):
        usb = self.index & 1
        self.ctrl, self.period, self.irq = 0, 1, 1
        self.long, self.timeout, self.mode = 255, 255, 0
        self.match, self.mask = 0x00, 0xFF
        self.stuff = 0x16 if usb else 0x05
        self.width, self.poly, self.init, self.residue, self.invert = \
            (5, 0x0005, 0x001F, 0x000C, 1) if usb else (15, 0x4599, 0, 0, 0)
        self.line = self.sck = self.cs = self.in1 = self.in2 = self.select = 31


# address -> (attribute, shift, bits) for the per-engine registers
PER_ENGINE = {0x03: ("ctrl", 0, 5), 0x04: ("period", 0, 8), 0x05: ("period", 8, 8), 0x0E: ("line", 0, 5),
              0x0F: ("sck", 0, 5), 0x10: ("cs", 0, 5), 0x11: ("in1", 0, 5), 0x17: ("in2", 0, 5),
              0x18: ("width", 0, 5), 0x19: ("poly", 0, 8), 0x1A: ("poly", 8, 8), 0x1B: ("init", 0, 8),
              0x1C: ("init", 8, 8), 0x1D: ("residue", 0, 8), 0x1E: ("residue", 8, 8), 0x1F: ("invert", 0, 1),
              0x20: ("stuff", 0, 5), 0x21: ("irq", 0, 4),
              0x22: ("long", 0, 8), 0x23: ("timeout", 0, 8), 0x24: ("mode", 0, 2),
              0x25: ("match", 0, 8), 0x26: ("mask", 0, 8), 0x27: ("select", 0, 5)}
PIN_REGS = (0x0E, 0x0F, 0x10, 0x11, 0x17, 0x27)


class Chip:
    def __init__(self, fifo_bug=False):
        self.cov = Coverage()
        self.engines = [Engine(e, self.cov, fifo_bug) for e in range(N)]
        self.cfg = [Config(e) for e in range(N)]
        self.rx_had = [False] * N
        self.sel = self.tbl_state = self.staging = 0
        # host SPI slave
        self.sck_s, self.csn_s, self.mosi_s = [0, 0, 0], [1, 1], [0, 0]
        self.bit_count = self.in_shift = self.out_shift = 0
        self.is_write = self.load_pending = self.miso = 0
        self.addr = self.wdata = self.wr = self.rd = 0
        self.auto = detector_model.Detector()
        self.gate = detector_model.Gate()
        self.auto_report = [0] * 8
        self.rst_sync = [0, 0]      # src/project.v: the two flip-flops the board's rst_n passes through

    def active(self, e):
        """Enabled, and its select pin (two flip-flops late) is not high."""
        return self.cfg[e].ctrl & 1 and not self.engines[e].deselect[1]

    def read_register(self, a):
        ok = self.sel < N
        if a == 0x00:
            return 0x5E
        if 0x28 <= a <= 0x2F:
            return self.auto_report[a - 0x28]
        if a == 0x01:
            return sum((self.active(e) and self.engines[e].state != 0) << e for e in range(N))
        if a == 0x02:
            return self.sel
        if a == 0x06:
            return self.tbl_state
        if 0x07 <= a <= 0x0C:
            return (self.staging >> (8 * (a - 0x07))) & 0xFF
        if a == 0x16:
            return (self.staging >> 48) & 0xFF
        if a in (0x13, 0x14):
            if ok:
                e = self.engines[self.sel]
                flags = e.rx.overflow << 4 | e.rx.full << 3 | e.rx.empty << 2 | e.tx.full << 1 | e.tx.empty
            else:
                flags = 0b00101
            if a == 0x14:
                return flags
            return 0 if flags & 4 else self.engines[self.sel].rx.head
        if a in PER_ENGINE:
            name, shift, bits = PER_ENGINE[a]
            if not ok:
                return 31 if a in PIN_REGS else 0
            return (getattr(self.cfg[self.sel], name) >> shift) & ((1 << bits) - 1)
        return 0

    def cycle(self, rst_n_pin, ui_in, uio_in):
        cov = self.cov
        # The chip sees the board's reset two clocks late (src/project.v, rst_n_sync); only the pad enables use it directly.
        rst_n = self.rst_sync[1]
        self.rst_sync = [rst_n_pin, self.rst_sync[0]]
        sck_i, csn_i, mosi_i = ui_in & 1, ui_in >> 1 & 1, ui_in >> 2 & 1

        # ---- pins (combinational) ----
        outs = []                                   # (engine, is cs, pin, value) in priority order
        for i, (c, e) in enumerate(zip(self.cfg, self.engines)):
            if self.active(i):
                for is_cs, pin, val in ((0, c.line, e.line), (0, c.sck, e.sck), (1, c.cs, e.cs)):
                    outs.append((i, is_cs, pin, val))
        mid, uio_out, uio_oe, seen = 0, 0, 0, set()
        for i, is_cs, pin, val in outs:
            if not 5 <= pin <= 18:
                continue
            if pin in seen:
                cov.hit("engine events", "pin conflict")
                continue
            seen.add(pin)
            od = (self.cfg[i].ctrl >> 3 & 1) and not is_cs
            if pin <= 10:
                mid |= val << (pin - 5)
            else:
                uio_out |= (val and not od) << (pin - 11)
                uio_oe |= (not (od and val)) << (pin - 11)
                if od and val:
                    cov.hit("engine events", "open drain releases a pin")
        pins = (ui_in >> 3) | (mid << 5) | (uio_in << 11)
        inputs = []
        for c in self.cfg:
            for sel in (c.in1, c.in2):
                inputs.append((pins >> sel) & 1 if sel <= 18 else 1)
                if 5 <= sel <= 10:
                    cov.hit("engine events", "read own chip output")
        deselected = [int(c.select <= 18 and (pins >> c.select) & 1) for c in self.cfg]
        for c, e in zip(self.cfg, self.engines):
            if c.ctrl & 1 and e.deselect[1]:
                cov.hit("engine events", "deselected")
        irq = int(any(c.irq and e.rx.level >= c.irq for c, e in zip(self.cfg, self.engines)))
        if irq:
            cov.hit("engine events", "irq raised")
        # the protocol detector: status pins, and the only way out for the two observed pins while it is on
        det, gate = self.auto, self.gate
        enable_pin = ui_in >> 5 & 1
        busy, active = det.bus_busy, det.active
        allowed = gate.allowed(det, enable_pin)
        request = uio_oe & ~uio_out & 3
        pads_out, pads_oe = uio_out & 3, uio_oe & 3
        if active:
            pads_out, pads_oe = 0, request & det.tx_pads() & (3 if allowed else 0)
        uio_out, uio_oe = uio_out & 0xFC | pads_out, uio_oe & 0xFC | pads_oe
        uo_mid = mid
        if active:
            uo_mid = mid & ~0b1110 | (det.lost << 3 | det.known << 2 | det.loaded << 1)
        out = (uo_mid << 2 | irq << 1 | self.miso, uio_out, uio_oe if rst_n_pin else 0)     # no pad driven while the button is held

        # ---- host SPI and register bus, values during this cycle ----
        spi_wr, spi_rd, spi_a, spi_d = self.wr, self.rd, self.addr, self.wdata
        self.auto_report = det.report(allowed)
        auto_wr, auto_a, auto_d = det.bus()
        wr, a, d = (auto_wr, auto_a, auto_d) if busy else (spi_wr, spi_a, spi_d)
        rd = spi_rd and not busy
        auto_write = rst_n and spi_wr and spi_a == 0x28
        takes_over = spi_wr and spi_a in (0x03, 0x0D)
        e0, e1 = self.engines
        rx_empty, rx_overflow, rx_head, tx_full = e0.rx.empty, e0.rx.overflow, e0.rx.head, e1.tx.full
        move, take, move_byte = det.bridge(rx_empty, rx_head, tx_full)
        if rst_n:
            state = ("boot", "off", "clear", "listen", "rates", "match", "choose", "load", "wait", "enable", "run")
            if det.state:
                cov.hit("detector state", state[det.state])
            if det.state == detector_model.S_CHOOSE:
                cov.hit("detector result", "matched" if det.matched else "inferred")
                if det.matched:
                    name = detector_model.ref.SIGNATURES[det.entry]["name"]
                    name = "SPI" if name.startswith("SPI") else name
                    if name in ("I2C", "CAN", "UART", "SPI", "PS/2", "WS2812", "USB low-speed", "Manchester"):
                        cov.hit("detector signature matched", name)
            for hit, event in ((auto_write and spi_d & 1, "host start"), (auto_write and not spi_d & 1, "host stop"),
                               (takes_over and det.loaded, "host takes over"), (move, "byte passed on"),
                               (take, "calibration byte"), (det.lost, "bytes lost"),
                               (det.known, "protocol known"), (det.measure.strikes == 15 and det.loaded, "receiver found wrong"),
                               (det.measure.break_seen and det.loaded, "break seen"),
                               (det.confirmed, "frames confirmed"), (allowed, "gate open"),
                               (active and pads_oe, "pad pulled low")):
                if hit:
                    cov.hit("detector events", event)
        ready = det.ready(request)
        gate.step(rst_n, det, enable_pin, ready)
        was_choose, was_state = det.state == detector_model.S_CHOOSE, det.state
        det.step(rst_n, (uio_in & 1, uio_in >> 1 & 1, ui_in >> 7 & 1, ui_in >> 6 & 1),
                 host_start=auto_write and spi_d & 1, host_stop=auto_write and not spi_d & 1, takes_over=takes_over,
                 rx_empty=rx_empty, rx_overflow=rx_overflow, rx_head=rx_head, tx_full=tx_full,
                 tx_request=request, tx_driving=pads_oe if active else 0)
        if rst_n and was_choose and det.state == detector_model.S_CLEAR:
            cov.hit("detector result", "nothing loadable")

        ok = self.sel < N
        rdata = self.read_register(spi_a)
        name, read_name = REGISTERS.get(a), REGISTERS.get(spi_a)
        if rst_n and wr:
            cov.hit("register write", "unmapped" if not name else name[0] if "w" in name[1] else "read-only")
            if not ok:
                cov.hit("register access, no engine selected", "write")
            if a == 0x0D and ok:
                cov.hit("table write", "refused: engine enabled" if self.cfg[self.sel].ctrl & 1 else "accepted")
        if rst_n and rd:
            cov.hit("register read", read_name[0] if read_name and "r" in read_name[1] else "unmapped")
            if not ok:
                cov.hit("register access, no engine selected", "read")

        # ---- engines ----
        had = self.rx_had                             # was there a byte when the host's value was taken?
        if self.load_pending:
            had = [not e.rx.empty and not busy for e in self.engines]
        if move or take:
            had = [False] + had[1:]
        for i, (c, e) in enumerate(zip(self.cfg, self.engines)):
            mine = ok and self.sel == i
            e.step(rst_n, c, inputs[2 * i], inputs[2 * i + 1], deselected[i],
                   tbl_we=wr and mine and a == 0x0D and not c.ctrl & 1, waddr=self.tbl_state,
                   wdata=self.staging & ((1 << W) - 1),
                   tx_push=(wr and mine and a == 0x12) or (i == 1 and move),
                   tx_byte=move_byte if i == 1 and move else d,
                   rx_pop=(rd and mine and spi_a == 0x13 and self.rx_had[i]) or (i == 0 and (move or take)),
                   clear=wr and mine and a == 0x15)
        det.measure.receive(*self.engines[0].received)

        self.rx_had = had

        # ---- registers ----
        if not rst_n:
            self.sel = self.tbl_state = self.staging = 0
            for c in self.cfg:
                c.reset()
        elif wr:
            if ok and a in PER_ENGINE:
                attr, shift, bits = PER_ENGINE[a]
                c = self.cfg[self.sel]
                m = ((1 << bits) - 1) << shift
                setattr(c, attr, (getattr(c, attr) & ~m) | ((d << shift) & m))
            if a == 0x02:
                self.sel = d
            elif a == 0x06:
                self.tbl_state = d & (NS - 1)
            elif 0x07 <= a <= 0x0C or a == 0x16:
                k = 6 if a == 0x16 else a - 0x07
                self.staging = (self.staging & ~(0xFF << (8 * k))) | (d << (8 * k))

        # ---- SPI slave ----
        active = not self.csn_s[1]
        rise = self.sck_s[1] and not self.sck_s[2]
        fall = not self.sck_s[1] and self.sck_s[2]
        mosi = self.mosi_s[1]
        self.wr = self.rd = 0
        if not rst_n or not active:
            self.bit_count = self.load_pending = self.miso = self.is_write = self.out_shift = 0
        else:
            count, loading, shift_out, is_write = self.bit_count, self.load_pending, self.out_shift, self.is_write
            byte_in = ((self.in_shift << 1) | mosi) & 0xFF
            if rise:
                self.in_shift = byte_in
                self.bit_count = (count + 1) & 15
                if count == 7:
                    self.is_write = byte_in >> 7
                    self.addr = byte_in & 0x7F
                    self.load_pending = int(not byte_in >> 7)
                if count == 15 and is_write:
                    self.wdata = byte_in
                    self.wr = 1
                if count == 15 and not is_write:
                    self.rd = 1
            if loading:
                self.out_shift = rdata
                self.load_pending = 0
            if fall and count >= 8:
                self.miso = shift_out >> 7
                self.out_shift = (shift_out << 1) & 0xFF
        self.sck_s = [sck_i] + self.sck_s[:2]
        self.csn_s = [csn_i, self.csn_s[0]]
        self.mosi_s = [mosi_i, self.mosi_s[0]]
        return out
