# Cycle-accurate model of the protocol detector (src/detect_measure.v, src/autodetect.v, src/tx_gate.v), for the chip
# scoreboard (chip_model.py). Written with the RTL at hand, register for register, so agreement shows that the two
# descriptions match, not that the intention is right. Signatures, bit rates and the loaded programs come from the
# sources the ROM is generated from (sw/model/autodetect.py, the .sm files).
#
# Every `step` reads the registers as they were before the clock edge and then updates them.
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "sw", "model"))
import autodetect as ref  # noqa: E402

SAT = 0xFFFFF
CLOCK = 60000000
PROGRAMS = ("clocked_rx", "clocked_rx9", "can_frame_rx_var", "uart_rx", "uart_tx", "uart_rx_parity")     # program numbers 1..6
P_NONE, P_CLOCKED, P_CLOCKED9, P_CAN, P_UART_RX, P_UART_TX, P_PARITY = range(7)

ROM = {}                                        # (program, state) -> 56-bit word
for number, name in enumerate(PROGRAMS, 1):
    order, states = ref.rom_states(name)
    for i, word in enumerate(ref.smc.encode(order, states, 5)[1]):
        ROM[number, i] = word
    if name == "uart_rx":
        UART_WAIT = order.index("WAIT")
SIGNATURES = [(s["mask"], s["value"], PROGRAMS.index(s["program"]) + 1 if s["program"] else 0)
              for s in ref.SIGNATURES]
AT = {s["name"]: i for i, s in enumerate(ref.SIGNATURES)}
RATES = ref.RATE_WINDOWS                         # (lowest, highest, is CAN, tick period, bit rate)


def inc(v, limit):
    return v if v >= limit else v + 1


class Pin:
    def __init__(self):
        self.level = self.idle = self.gapped = self.not8 = self.not9 = self.pending = 0
        self.width = self.shortest = self.edges = self.stretched = self.ch_high = self.ch_low = 0
        self.burst = self.burst18 = self.start_seen = 0
        self.eleven = self.not11 = 0


def nines(pin):
    return pin["burst18"] == 2 and pin["burst"] != 2


class Frame:
    def __init__(self):
        self.running = self.bits = self.streak = self.held = 0


class Measure:
    """detect_measure.v. The registers start at 0, as test/tb_vectors.v sets the ones reset does not touch."""

    def __init__(self):
        self.pins = [Pin(), Pin()]
        self.lead = self.release_ok = self.wide_low = self.short_low = 0
        self.unit = self.sub = self.units = self.measured = self.off_grid = 0
        self.max_low = self.max_high = self.burst_run = self.burst_units = 0
        self.ones_total = self.ones = self.can_shape = 0
        self.line_idle = self.best = self.best_index = self.has10 = self.has11 = 0
        self.frames = [Frame() for _ in range(6)]
        self.odd = self.parity_odd = self.same_parity = 0
        self.got_r = self.byte_r = self.got_now = self.status_now = self.stopped = self.same = 0
        self.bad = self.late = self.count = self.strikes = 0
        self.high = self.cells = self.bad_cell = self.short_high = self.long_high = 0
        self.stable = self.swaps = self.both_high = self.last_state = self.end_seen = self.both_low = 0
        self.idle_sure = self.idle_3_5 = self.break_seen = 0
        self.after_2 = self.some_1 = self.odd_1 = self.broken = self.good_2 = 0

    # ---- outputs that depend on registers only ----
    def clock_choice(self):
        p, q = self.pins
        c0 = p.edges >= 16 and p.stretched != 3 and q.edges >= 2
        c1 = q.edges >= 16 and q.stretched != 3 and p.edges >= 2
        return int(c0 or c1), int(c1 and (not c0 or q.edges > p.edges))

    def silent(self):
        return self.pins[0].width == SAT and self.pins[1].width == SAT

    def decide(self):
        total = self.pins[0].edges + self.pins[1].edges
        return 255 in (self.pins[0].edges, self.pins[1].edges) or (self.silent() and total >= 8)

    def frame_length(self):
        length = 11 if self.has11 and not self.has10 else self.best_index + 7
        return length if self.best >= 12 else 0

    def on_grid(self):
        return int(self.measured >= 8 and self.off_grid <= self.measured >> 5)

    def parity_steady(self):
        return int(self.same_parity >= 12)

    def good_enough(self, prog):
        return self.count >= (15 if prog in (P_UART_RX, P_PARITY) else 4)

    def line_coded(self):
        return int(self.measured >= 32 and (self.max_low if self.line_idle else self.max_high) <= 2)

    def runs_1_2(self):
        longest = self.max_low if self.line_idle else self.max_high
        return int(self.line_coded() and longest == 2 and self.good_2 == 3 and not self.broken and not self.idle_3_5 and
                   self.best < 12)

    def pulse_cells(self):
        return int(self.cells >= 20 and not self.bad_cell and self.short_high and self.long_high)

    def two_wire(self):
        return int(self.swaps >= 24 and self.both_high <= 1 and self.end_seen and 38 <= self.unit <= 42)

    def receive(self, byte, status):
        """What engine 0 receives in this clock (byte None: nothing). Only registered; called after `step`."""
        self.got_now, self.status_now = int(byte is not None), int(status)
        if byte is not None:
            self.got_r = byte

    def step(self, clear, run, watch_start, watch, judge, prog, watch_frame, data_bits, want_odd, load_unit, a, b):
        decide = self.decide()
        listen = run and not decide
        step = listen or watch
        judging = listen or (watch and judge)
        old = [vars(p).copy() for p in self.pins]
        was_silent = self.silent()
        in_ = (a, b)
        chg = [in_[i] ^ old[i]["level"] for i in (0, 1)]
        long_pulse = [old[i]["width"] >= old[i]["shortest"] * 4 for i in (0, 1)]
        much_shorter = [old[i]["width"] < old[i]["shortest"] - (old[i]["shortest"] >> 2) for i in (0, 1)]
        clocked, clock_is_b = self.clock_choice()

        # ---- the unit of input A and the pulses counted in it ----
        level0, edges0, wa = old[0]["level"], old[0]["edges"], old[0]["width"]
        unit_r, sub, units = self.unit, self.sub, self.units
        edge_a_now = step and chg[0]
        pulse_a = listen and chg[0] and edges0 != 0
        learn = pulse_a and edges0 <= 12
        restart = pulse_a and not learn and wa < unit_r - (unit_r >> 2)
        measure = pulse_a and not learn and not restart
        to_next = (unit_r - sub) & SAT
        half_up = sub >= to_next
        rounded = units + int(half_up)
        remainder = to_next if half_up else sub
        pause = rounded >= 11
        single = rounded == 1 and remainder <= unit_r >> 2
        refine = measure and single and self.ones == 7
        refined = ((self.ones_total + wa + 4) & 0x7FFFFF) >> 3
        unit_meas = refined if refine else unit_r
        off = not pause and rounded <= 15 and remainder > unit_r >> 2
        run_len = 15 if rounded > 15 else rounded
        bu_sum = self.burst_units + rounded
        unit1 = wa if (learn and wa < unit_r) or restart else unit_meas
        sub1 = 0 if edge_a_now else sub
        units1 = 0 if edge_a_now else units
        counting = unit1 != SAT
        sub_inc = (sub1 + 1) & SAT
        unit_done = sub_inc == unit1
        sub2 = sub1 if not counting else 0 if unit_done else sub_inc
        units2 = units1 + 1 if counting and unit_done and units1 != 63 else units1
        stuffed = self.burst_units >= 30 and self.burst_run <= 5
        is_uart, is_sync = prog in (P_UART_RX, P_PARITY), prog in (P_CLOCKED, P_CLOCKED9)

        line_idle = self.line_idle
        strobe = counting and step and sub2 == unit1 >> 1
        flip = measure and pause and level0 != line_idle and not self.idle_sure and self.best < 12
        idle_now = level0 if flip else line_idle
        forget = clear or restart or flip or watch_start
        frames = [(f.running, f.bits, f.streak) for f in self.frames]
        at_end = [bool(frames[f][0] and judging and strobe and frames[f][1] == f + 6) for f in range(6)]
        stop_good = level0 == line_idle

        bits_add, bits_end = measure and not pause, measure and pause
        long_quiet = self.silent() and unit_r <= 95325
        settles, highs, lows = [], [], []

        # ---- breaks: a frame that is one long pulse up to its stop bit is held back until the pulse ends ----
        held = [f.held for f in self.frames]
        is_break = rounded >= 12
        watched = watch_frame if watch else 3
        break_now = (measure or (watch and judge and chg[0])) and watched < 6 and held[watched] and is_break
        if clear or restart:
            self.break_seen = 0
        elif break_now:
            self.break_seen = 1

        # ---- WS2812: high pulses of pin A and the lows after them ----
        if clear:
            self.high = self.cells = self.bad_cell = self.short_high = self.long_high = 0
        elif pulse_a:
            if level0:
                self.high = min(wa, 127)
            elif self.high and wa < 600:
                if wa < 128 and 60 <= self.high + wa <= 90 and 10 <= self.high <= 66:
                    self.cells = inc(self.cells, 31)
                else:
                    self.bad_cell = 1
                if self.high <= 30:
                    self.short_high = 1
                if self.high >= 34:
                    self.long_high = 1

        # ---- USB: the two wires together, 5 clocks after an edge ----
        if clear:
            self.stable, self.last_state = 7, a
            self.swaps = self.both_high = self.both_low = self.end_seen = 0
        elif listen:
            both_low = int(not a and not b)
            if chg[0] or chg[1]:
                self.stable = 1
                if 60 <= self.both_low <= 100:
                    self.end_seen = 1
                self.both_low = both_low
            else:
                if self.stable == 4:
                    if a != b:
                        if a != self.last_state:
                            self.swaps = inc(self.swaps, 31)
                        self.last_state = a
                    elif a:
                        self.both_high = inc(self.both_high, 3)
                self.stable = inc(self.stable, 7)
                if both_low:
                    self.both_low = inc(self.both_low, 127)

        # ---- which pulses at the idle level occur ----
        if clear or restart:
            self.idle_sure = self.idle_3_5 = self.after_2 = self.broken = self.good_2 = 0
        elif measure:
            if pause and level0 == line_idle:
                self.idle_sure = 1
            if flip:
                self.idle_3_5 = 0
            elif level0 == line_idle and 3 <= rounded <= 5:
                self.idle_3_5 = 1
            # ---- Manchester: an even number of 1-unit pulses between two of 2 units ----
            if rounded >= 3:
                self.after_2 = 0
            elif rounded == 2:
                if self.after_2 and self.odd_1:
                    self.broken = 1
                elif self.after_2 and self.some_1:
                    self.good_2 = inc(self.good_2, 3)
                self.after_2 = 1
            self.some_1, self.odd_1 = int(rounded != 2), int(rounded != 2 and not self.odd_1)

        # ---- watching ----
        w = watch_frame
        w_running, w_bits, _ = frames[w] if w < 6 else (0, 0, 0)
        all_read = not w_running or w_bits > data_bits
        edge_w = watch and judge and is_uart and chg[0]
        off_grid_w = edge_w and (rounded == 0 or (not pause and remainder > unit_r >> 2))
        start_w = edge_w and not w_running and in_[0] != line_idle
        end_w = watch and is_uart and at_end[w]
        end_good = stop_good and (prog != P_PARITY or self.odd == want_odd)
        ci, d = clock_is_b, 1 - clock_is_b
        nine = prog == P_CLOCKED9
        edge_c = watch and judge and is_sync and chg[ci]
        ck = old[ci]
        restarts = nine and ck["start_seen"] and nines(ck)
        whole = nines(ck) if nine else ck["burst"] & 15 == 0
        burst_end = edge_c and long_pulse[ci] and ck["burst"] != 0 and not self.bad
        breaks = edge_c and not long_pulse[ci] and (much_shorter[ci] or (self.late and not restarts))
        can_end = watch and judge and prog == P_CAN and self.got_now and self.status_now
        can_good = self.got_r & 3 == 1
        passed = (start_w and self.stopped and self.same and not off_grid_w) or (burst_end and whole) or \
            (can_end and can_good)
        hold_w = prog == P_UART_RX and not stop_good and units == watch_frame + 6
        no_break = edge_w and prog == P_UART_RX and w < 6 and held[w] and not is_break
        failed = off_grid_w or no_break or (start_w and self.stopped and not self.same) or \
            (end_w and not end_good and not hold_w) or \
            (burst_end and not whole) or (breaks and not self.bad) or (can_end and not can_good)
        strike = failed and not (burst_end and not nine)
        falling = old[d]["ch_high"] > old[d]["ch_low"]
        first_bit = w_bits == 0

        # ---- the two pins ----
        for p in (0, 1):
            r, s = old[p], self.pins[p]
            o = 1 - p
            w = r["width"]
            w_next = 1 if chg[p] else inc(w, SAT)
            quarter = old[o]["shortest"] >> 2 if old[o]["edges"] >= 3 else 0
            settle = (r["pending"] or chg[p]) and step and (chg[o] or w_next >= quarter)
            stale = r["pending"] and chg[p] and step
            was_other = in_[0] if (p == 1 and chg[0]) else old[o]["level"]
            add_high = (stale and was_other) or (settle and in_[o])
            add_low = (stale and not was_other) or (settle and not in_[o])
            settles.append(settle)
            highs.append(add_high)
            lows.append(add_low)
            shorter = w < r["shortest"]
            new_short = w if shorter and not watch else r["shortest"]
            gap = long_pulse[p]
            odd_len = w > 2 * r["shortest"] - (r["shortest"] >> 3)
            gap_seen = chg[p] and judging and (watch or r["edges"] != 0) and gap
            end_cut = run and decide and long_pulse[p]
            ended = (gap_seen or end_cut) and r["burst"] != 0
            this_level = 2 if r["level"] else 1
            if clear:
                s.level = s.idle = in_[p]
                s.width = s.gapped = s.edges = s.stretched = s.ch_high = s.ch_low = 0
                s.burst = s.burst18 = s.not8 = s.not9 = s.pending = 0
                s.start_seen = s.eleven = s.not11 = 0
                s.shortest = SAT
            elif watch_start:
                s.level, s.width, s.burst, s.burst18, s.pending, s.start_seen = in_[p], 0, 0, 0, 0, 0
            else:
                if ended:
                    if r["gapped"]:
                        s.not8 = int(r["not8"] or r["burst"] & 15 != 0)
                        s.not9 = int(r["not9"] or not nines(r))
                        if r["burst"] == 22:
                            s.eleven = 1
                        else:
                            s.not11 = 1
                    s.burst = s.burst18 = 0
                if step:
                    s.width = w_next
                    if chg[p]:
                        s.level = in_[p]
                if chg[p] and judging:
                    if ended:
                        s.burst = s.burst18 = 1
                    else:
                        s.burst = 48 if r["burst"] == 63 else r["burst"] + 1
                        s.burst18 = 1 if r["start_seen"] and nines(r) else (r["burst18"] + 1) % 18
                if chg[p] and listen:
                    if r["edges"] != 0:
                        s.shortest = new_short
                        if much_shorter[p]:
                            s.stretched = 0 if r["edges"] < 3 else this_level
                        elif odd_len:
                            s.stretched = r["stretched"] | this_level
                            s.idle = r["level"]
                            if gap:
                                s.gapped = 1
                    s.edges = inc(r["edges"], 255)
                if step:
                    s.pending = int((r["pending"] or chg[p]) and not settle)
                if listen:
                    if add_high:
                        s.ch_high = inc(r["ch_high"], 255)
                    if add_low:
                        s.ch_low = inc(r["ch_low"], 255)

        if not clear and not watch_start:
            for p in (0, 1):
                o = 1 - p
                if chg[p] and step:
                    self.pins[p].start_seen = 0
                elif settles[o] and not in_[o] and not chg[p] and in_[p]:
                    self.pins[p].start_seen = 1

        # ---- the long low pulses of input A ----
        if clear:
            self.lead = self.release_ok = self.wide_low = self.short_low = 0
        elif pulse_a:
            lead = self.lead
            if not level0 and wa < 900:
                self.short_low = 1
            if level0:
                self.release_ok = int(600 <= wa <= 4200)
            elif not lead & 1 and 14400 < wa < 26400:
                self.wide_low, self.lead = 1, 0
            elif not lead & 5:
                if lead & 2 and 3600 <= wa <= 14400 and self.release_ok:
                    self.lead = 6
                elif 480000 <= wa <= 600000:
                    self.lead = 1
                elif 26400 <= wa <= 57600 and not self.wide_low:
                    self.lead = 2
                else:
                    self.lead = 0

        # ---- bit time ----
        if clear:
            self.unit = SAT
        elif listen:
            self.unit = unit1
        elif watch_start and not is_sync:
            self.unit = load_unit
        if clear or restart or bits_end:
            self.burst_units = self.burst_run = 0
        elif bits_add:
            self.burst_units = 63 if bu_sum > 63 else bu_sum
            if run_len > self.burst_run:
                self.burst_run = run_len
        if clear or restart or watch_start:
            self.sub = self.units = 0
        if not clear and not watch_start and step:
            self.sub, self.units = sub2, units2
        if clear or restart:
            self.measured = self.off_grid = self.max_low = self.max_high = self.ones_total = self.ones = 0
        elif measure:
            self.measured = inc(self.measured, 255)
            if single:
                if self.ones == 7:
                    self.ones_total = self.ones = 0
                else:
                    self.ones_total, self.ones = self.ones_total + wa, self.ones + 1
            if off:
                self.off_grid = inc(self.off_grid, 15)
            if not pause:
                if level0:
                    self.max_high = max(self.max_high, run_len)
                else:
                    self.max_low = max(self.max_low, run_len)
        if clear or restart:
            self.can_shape = 0
        elif (measure and pause and stuffed) or (run and decide and stuffed and long_quiet):
            self.can_shape = 1

        # ---- parity of the 11-bit trial ----
        odd = self.odd
        if chg[0]:
            if not frames[4][0] or restart or flip:
                self.odd = 0
        elif strobe:
            self.odd = odd ^ level0
        if forget:
            self.same_parity = 0
        elif listen and at_end[4]:
            self.same_parity = 0 if not stop_good else 1 if odd != self.parity_odd or self.same_parity == 0 else \
                inc(self.same_parity, 15)
            self.parity_odd = odd

        # ---- frame trials ----
        best, best_index = self.best, self.best_index
        if clear:
            self.line_idle = 1
        elif flip:
            self.line_idle = level0
        beats, ties, reaches = [], [], []
        for f in range(6):
            running, bits, streak = frames[f]
            s = self.frames[f]
            start = chg[0] and judging and (not running or restart or flip) and in_[0] != idle_now
            more = inc(streak, 15)
            good = at_end[f] and stop_good
            if good and streak == best and best != 15:
                beats.append(f)
            if good and more == best:
                reaches.append(f)
                if f < best_index:
                    ties.append(f)
            if clear or watch_start:
                s.running = s.bits = s.streak = s.held = 0
            else:
                if chg[0] and step:
                    s.held = 0
                    if held[f] and not is_break:
                        s.streak = 0
                if restart or flip:
                    s.running = s.bits = s.streak = 0
                if at_end[f]:
                    s.running = s.bits = 0
                    if not stop_good and units == f + 6:
                        s.held = 1
                    else:
                        s.streak = more if stop_good else 0
                elif running and judging and strobe and not restart and not flip:
                    s.bits = bits + 1
                if start:
                    s.running, s.bits = 1, 0
        if forget:
            if not watch_start:
                self.best = self.best_index = self.has10 = self.has11 = 0
        elif listen:
            if beats:
                self.best, self.best_index = best + 1, beats[0]
                self.has10, self.has11 = int(3 in beats), int(4 in beats)
            else:
                if ties:
                    self.best_index = ties[0]
                self.has10 |= int(3 in reaches)
                self.has11 |= int(4 in reaches)

        # ---- is every frame what the loaded receiver takes it for? ----
        differs = (self.got_r ^ self.byte_r) & (0xFF >> ((8 - data_bits) & 15))
        if strobe and not first_bit and not all_read:
            self.byte_r = (self.byte_r << 1 | level0) & 0xFF
        if watch_start or start_w:
            self.stopped = self.same = 0
        else:
            if end_w:
                self.stopped = int(end_good)
            if self.got_now:
                self.same = int(differs == 0 and all_read)
        if watch_start:
            self.bad, self.late = 1, 0
        else:
            if edge_c and long_pulse[ci]:
                self.bad = 0
            elif breaks:
                self.bad = 1
            moved = highs[d] if nine or not falling else lows[d]
            self.late = int(bool((self.late and not chg[ci]) or moved))
        enough = 15 if is_uart else 4
        if clear or watch_start:
            self.count = self.strikes = 0
        elif failed:
            self.count = 0
            if strike:
                self.strikes = inc(self.strikes, 15)
        elif passed:
            self.count = one_more = inc(self.count, 31)
            if one_more >= enough:
                self.strikes = 0
        elif was_silent and self.count > enough:
            self.count = enough


(S_BOOT, S_OFF, S_CLEAR, S_LISTEN, S_RATES, S_MATCH, S_CHOOSE, S_LOAD, S_WAIT, S_ENABLE, S_RUN) = range(11)
L_STOP, L_TABLE, L_SETUP, L_DONE = range(4)


class Detector:
    """autodetect.v."""

    def __init__(self):
        self.measure = Measure()
        self.sync = [[0, 0] for _ in range(4)]          # pin_a, pin_b, pin_start, pin_calibrate
        self.held = [0, 0]
        self.slow = 0
        self.ab = [0, 0]
        self.state = S_BOOT
        self.step_n = self.matched = self.lost = self.entry = self.features = self.prog = self.frame_length = 0
        self.uart_rate = self.can_rate = self.index = self.matched_prog = 0
        self.standard_period = self.period_half = self.odd = 0
        self.period = self.falling = self.inverted = self.data_is_b = self.data_bits = 0
        self.part = self.which = self.row = 0
        self.quiet = self.was_data = self.sending = 0
        self.bridging = self.calibrated = self.mirror_set = self.mirror = 0

    # ---- outputs that depend on registers only ----
    active = property(lambda s: s.state not in (S_BOOT, S_OFF))
    loaded = property(lambda s: s.state == S_RUN)
    bus_busy = property(lambda s: s.state in (S_LOAD, S_ENABLE))
    confirmed = property(lambda s: s.loaded and s.measure.count == 31)
    known = property(lambda s: int(s.loaded and s.matched and s.measure.good_enough(s.prog)))

    def sig(self, name):
        return self.matched and self.entry == AT[name] and self.prog != P_PARITY

    def tx_pads(self):
        if self.state != S_RUN:
            return 0
        i2c = self.sig("I2C")
        return int(bool(self.sig("UART") or i2c)) << 1 | int(bool(self.sig("CAN") or i2c))

    def clocked_loaded(self):
        return self.prog in (P_CLOCKED, P_CLOCKED9)

    def quiet_state(self, tx_request):
        """(calm, needed)"""
        m = self.measure
        a, b = self.ab
        clocked, clock_is_b = m.clock_choice()
        data_now = a if clock_is_b else b
        rests = b == m.pins[1].idle if clock_is_b else a == m.pins[0].idle
        both_idle = (rests and data_now == self.was_data) if self.clocked_loaded() else a == m.line_idle
        calm = both_idle and (self.state == S_WAIT or tx_request & self.tx_pads() == 0)
        needed = (m.pins[clock_is_b].shortest << 2) if self.clocked_loaded() else m.unit * 10
        return calm, needed & 0xFFFFFF

    def ready(self, tx_request):
        calm, needed = self.quiet_state(tx_request)
        return self.state == S_RUN and calm and self.quiet >= needed

    def report(self, allowed):
        """The bytes of registers 0x28..0x2F."""
        unit = self.measure.unit
        seen_break = int(self.loaded and self.prog == P_UART_RX and self.measure.break_seen)
        return [seen_break << 7 | self.odd << 6 | self.matched << 5 | allowed << 4 | self.lost << 3 | self.known << 2 | int(self.loaded) << 1 | int(self.active),
                self.entry, self.features & 0xFF, self.features >> 8, unit & 0xFF, unit >> 8 & 0xFF, unit >> 16,
                self.frame_length]

    def bus(self):
        """(wr, addr, wdata) as the detector drives them."""
        wr, addr, data = 0, 0x02, self.which
        if self.state == S_LOAD:
            wr, n = 1, self.step_n
            if self.part == L_STOP:
                if n:
                    addr, data = 0x03, 0
            elif self.part == L_TABLE:
                if n == 0:
                    addr, data = 0x06, self.row
                elif n == 8:
                    addr, data = 0x0D, 0
                else:
                    k = (n - 1) & 7
                    addr = 0x16 if k == 6 else 0x07 + k
                    data = self.word() >> (8 * k) & 0xFF
            elif self.part == L_SETUP:
                addr, data = self.setup(n)
                if self.which and 7 <= n <= 15:        # engine 1 keeps its stuffing and CRC registers
                    wr = 0
            elif n:
                addr, data = 0x03, 1
        elif self.state == S_ENABLE:
            wr = 1
            if self.step_n:
                addr, data = 0x03, 0x13 if self.prog == P_CAN else 0x01
            else:
                data = 0
        return wr, addr, data

    def word(self):
        rom_prog = P_UART_TX if self.which else self.prog
        word = ROM.get((rom_prog, self.row), 0)
        for i in (0, 1):
            lo = i * 9 + 5
            c = new = word >> lo & 15
            hi = word >> (2 * 9 + 5 + i) & 1          # condition bit 4: codes 16..31 are never swapped
            if hi:
                pass
            elif not self.which and self.falling and c in (11, 12):
                new = c ^ 7
            elif not self.which and self.inverted and c in (7, 8):
                new = c ^ 15
            word ^= (c ^ new) << lo
        if not self.which and self.prog == P_UART_RX and self.row == UART_WAIT:
            word = word & ~(15 << 44) | self.data_bits << 44
        return word

    def setup(self, n):
        w, par = self.which, self.prog == P_PARITY
        data_pin = 12 if self.data_is_b else 11
        clock_pin = 11 if self.data_is_b else 12
        table = [(0x04, 65 if w else self.period & 0xFF), (0x05, 0 if w else self.period >> 8),
                 (0x0E, 5 if w else 31), (0x0F, 31), (0x10, 31), (0x11, 31 if w else data_pin),
                 (0x17, 31 if w else clock_pin), (0x20, 0x05), (0x18, 1 if par else 15),
                 (0x19, 1 if par else 0x99), (0x1A, 0 if par else 0x45), (0x1B, 0), (0x1C, 0), (0x1D, int(par and self.odd)), (0x1E, 0), (0x1F, 0), (0x24, 0 if w else self.period_half << 1), (0x27, 31)]
        return table[n] if n < len(table) else (0x15, 0)

    def bridge(self, rx_empty, rx_head, tx_full):
        """(move, take, move_byte)"""
        bits = self.data_bits if self.prog == P_UART_RX else 8
        drop = (8 - bits) & 7
        as_is = rx_head & (0xFF >> drop)
        turned = int(format(rx_head, "08b")[::-1], 2) >> drop
        waiting = self.sync[3][1] and not self.calibrated
        turn = self.mirror if self.mirror_set else self.prog in (P_UART_RX, P_PARITY)
        run = self.state == S_RUN and self.bridging and not rx_empty
        return int(bool(run and not tx_full and not waiting)), int(bool(run and waiting)), turned if turn else as_is

    def step(self, rst_n, pins, host_start, host_stop, takes_over, rx_empty, rx_overflow, rx_head, tx_full,
             tx_request, tx_driving):
        """One clock. `pins` = (pin_a, pin_b, pin_start, pin_calibrate) as they are at the pads."""
        m = self.measure
        a, b = self.ab
        state, n = self.state, self.step_n
        move, take, _ = self.bridge(rx_empty, rx_head, tx_full)
        calm, needed = self.quiet_state(tx_request)
        shared = self.sig("I2C") or self.sig("CAN")
        judge = not self.sending and not (shared and tx_driving)
        watch_start = state == S_ENABLE and n == 1
        clocked, clock_is_b = m.clock_choice()
        unit, decide, found_length = m.unit, m.decide(), m.frame_length()
        d = 0 if clock_is_b else 1
        data_pin, clock_pin = m.pins[d], m.pins[clock_is_b]
        changes_high, changes_low = data_pin.ch_high != 0, data_pin.ch_low != 0
        data_falling = data_pin.ch_high > data_pin.ch_low
        nine_bits = int(not clock_pin.not9 and clock_pin.not8)
        clock_half = clock_pin.shortest
        slow = self.slow
        watch_frame = (self.frame_length - 7) & 7
        failed = m.strikes == 15
        sync_start = self.sync[2][1]

        if clocked:
            found = nine_bits << 15 | (clock_pin.eleven and not clock_pin.not11) << 13 | (m.lead if m.short_low else m.lead & 3) << 8 | changes_low << 4 | changes_high << 3 | \
                m.pins[1 if clock_is_b else 0].idle << 2 | 1
        else:
            found = m.break_seen << 15 | m.two_wire() << 4 | m.runs_1_2() << 3 | m.pulse_cells() << 2 | m.line_coded() << 14 | m.can_shape << 13 | self.uart_rate << 12 | self.can_rate << 11 | \
                (m.lead if m.short_low else m.lead & 3) << 8 | (found_length == 10 or (found_length == 11 and m.parity_steady())) << 7 | \
                (0 < m.max_low <= (10 if found_length == 11 else 9)) << 6 | \
                m.on_grid() << 5 | m.line_idle << 1
        line_idle, line_coded, on_grid = m.line_idle, m.line_coded(), m.on_grid()
        mask, value, sig_prog = SIGNATURES[self.index] if self.index < len(SIGNATURES) else (0, 0, 0)
        match = (self.features ^ value) & mask == 0
        inferred = P_NONE
        if clocked and data_pin.edges >= 4 and not (changes_high and changes_low):
            inferred = P_CLOCKED9 if self.features >> 15 else P_CLOCKED
        elif not clocked and on_grid and not line_coded and unit != SAT and unit >= 16 and 7 <= found_length <= 10:
            inferred = P_UART_RX
        parity_frame = not clocked and found_length == 11
        wanted = inferred if not self.matched else P_PARITY if self.matched_prog == P_UART_RX and parity_frame else self.matched_prog
        miss = 4 - (unit & 3) if unit & 2 else unit & 3
        timed_ok = unit >= 16 and miss <= unit >> 5 and (unit + 2) >> 19 == 0
        clocked_prog = wanted in (P_CLOCKED, P_CLOCKED9)
        loadable = clock_half >= 8 if clocked_prog else (self.matched or timed_ok) if wanted == P_UART_RX else \
            wanted == P_CAN or wanted == P_PARITY
        parity_odd = m.parity_odd

        # ---- the measurement ----
        m.step(state == S_CLEAR or not rst_n, state == S_LISTEN, watch_start, state == S_RUN, judge, self.prog, watch_frame,
               self.data_bits, self.odd, self.period * 8 + self.period_half * 4, a, b)

        # ---- quiet, sending ----
        if state != S_RUN or not shared:
            self.sending = 0
        elif tx_driving:
            self.sending = 1
        elif calm and self.quiet >= needed:
            self.sending = 0
        if state in (S_WAIT, S_RUN):
            if not calm:
                calm_count = 0
            else:
                calm_count = self.quiet + 1 if self.quiet < needed else self.quiet
        else:
            calm_count = 0
        was_quiet = calm and self.quiet >= needed
        self.quiet = calm_count
        self.was_data = a if clock_is_b else b

        # ---- received bytes ----
        bridging = self.bridging
        if state != S_RUN:
            self.bridging, self.calibrated, self.mirror_set, self.mirror = 1, 0, 0, 0
        else:
            bits = self.data_bits if self.prog == P_UART_RX else 8
            drop = (8 - bits) & 7
            as_is = rx_head & (0xFF >> drop)
            turned = int(format(rx_head, "08b")[::-1], 2) >> drop
            if takes_over:
                self.bridging = 0
            if take:
                self.calibrated = 1
                self.mirror_set = int(as_is == 1 or turned == 1)
                self.mirror = int(turned == 1)

        # ---- control ----
        if not rst_n:
            self.state, self.step_n, self.matched, self.lost, self.odd = S_BOOT, 0, 0, 0, 0
            self.entry = self.features = self.prog = self.frame_length = self.slow = 0
        elif host_stop:
            self.state = S_OFF
        elif host_start:
            self.state, self.matched, self.lost, self.prog, self.slow = S_CLEAR, 0, 0, P_NONE, 0
        elif state == S_BOOT:
            self.step_n = (n + 1) & 31
            if n == 7:
                self.state = S_CLEAR if sync_start else S_OFF
        elif state == S_CLEAR:
            self.state, self.step_n, self.uart_rate, self.can_rate = S_LISTEN, 0, 0, 0
        elif state == S_LISTEN:
            if decide:
                self.state, self.step_n = S_RATES, 0
        elif state == S_RATES:
            low, high, can, period, _ = RATES[n]
            if low <= unit <= high:
                if can:
                    self.can_rate = 1
                else:
                    self.uart_rate = 1
                self.standard_period = period
            self.step_n = (n + 1) & 31
            if n == len(RATES) - 1:
                self.state, self.step_n = S_MATCH, 0
        elif state == S_MATCH:
            if n == 0:
                self.features, self.index, self.matched, self.step_n = found, 0, 0, 1
            elif match:
                self.matched, self.entry, self.matched_prog, self.state = 1, self.index, sig_prog, S_CHOOSE
            elif self.index == len(SIGNATURES) - 1:
                self.state = S_CHOOSE
            else:
                self.index += 1
        elif state == S_CHOOSE:
            self.step_n, self.frame_length = 0, found_length
            if loadable:
                self.state, self.part, self.which, self.row, self.prog = S_LOAD, L_STOP, 0, 0, wanted
                halves = 2 if clocked_prog else int(2 * self.standard_period) if self.matched else (unit + 2 >> 2) & 0x1FFFF
                self.period, self.period_half = halves >> 1, halves & 1
                self.falling = int(clocked_prog and data_falling)
                self.inverted = int(wanted == P_UART_RX and not line_idle)
                self.data_is_b = int(clocked_prog and not clock_is_b)
                self.data_bits = (found_length - (3 if parity_frame else 2)) & 15
                self.odd = int(wanted == P_PARITY and parity_odd)
            else:
                self.state, self.slow = S_CLEAR, slow ^ 1
        elif state == S_LOAD:
            self.step_n = (n + 1) & 31
            if self.part == L_STOP:
                if n == 1:
                    self.part, self.step_n, self.row = L_TABLE, 0, 0
            elif self.part == L_TABLE:
                if n == 8:
                    self.step_n = 0
                    if self.row == 31:
                        self.part = L_SETUP
                    self.row = (self.row + 1) & 31
            elif self.part == L_SETUP:
                if n == 18:
                    self.step_n = 0
                    if self.which:
                        self.part = L_DONE
                    else:
                        self.which, self.part = 1, L_STOP
            elif n == 1:
                self.state, self.step_n = S_WAIT, 0
        elif state == S_WAIT:
            if was_quiet:
                self.state, self.step_n = S_ENABLE, 0
        elif state == S_ENABLE:
            self.step_n = (n + 1) & 31
            if n == 1:
                self.state = S_RUN
        elif state == S_RUN:
            if rx_overflow:
                self.lost = 1
            if failed and bridging and not takes_over:
                self.state, self.matched, self.slow = S_CLEAR, 0, slow ^ 1

        # ---- synchronizers and glitch filter ----
        for i in (0, 1):
            level = self.sync[i][1]
            differs = level != self.ab[i]
            held = self.held[i]
            self.held[i] = held + 1 if differs and held < (63 if slow else 3) else 0
            if differs and held >= (63 if slow else 3):
                self.ab[i] = level
            if not rst_n:
                self.ab[i], self.held[i] = 1, 0
        for i in range(4):
            self.sync[i] = [pins[i], self.sync[i][0]]


class Gate:
    """tx_gate.v."""

    def __init__(self):
        self.enable_sync = [0, 0]
        self.seen_low = self.open = 0

    def may(self, det, enable_pin):
        return bool(det.tx_pads() and det.confirmed and self.seen_low and self.enable_sync[1] and enable_pin)

    def allowed(self, det, enable_pin):
        return int(det.active and self.open and self.may(det, enable_pin))

    def step(self, rst_n, det, enable_pin, ready):
        may = self.may(det, enable_pin)
        if not rst_n:
            self.enable_sync, self.seen_low, self.open = [1, 1], 0, 0
            return
        if not self.enable_sync[1]:
            self.seen_low = 1
        self.enable_sync = [enable_pin, self.enable_sync[0]]
        if not may:
            self.open = 0
        elif ready:
            self.open = 1
