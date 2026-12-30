"""A fake SPI transport that behaves like the register side of the chip (src/host_regs.v, src/byte_fifo.v).

It does not run the engines: a test plays their part with `tx[e].pop(0)` and `receive(e, byte)`.
The addresses are written out again here, not imported from the library, so that a wrong address in the library shows.
"""


class FakeChip:
    def __init__(self):
        self.log = []                          # every transaction, as a tuple of bytes
        self.sel = 0
        self.tbl_state = 0
        self.staging = [0] * 7
        self.regs = [self._reset_regs(e) for e in range(2)]
        self.table = [{}, {}]                  # state -> 7 bytes
        self.tx = [[], []]
        self.rx = [[], []]
        self.overflow = [False, False]
        self.busy = 0
        self.has_detector = True
        self.auto = [0] * 8                    # registers 0x28..0x2F
        self.loading_reads = 0                 # this many reads return junk, as while the detector loads an engine

    @staticmethod
    def _reset_regs(engine):
        regs = {0x03: 0, 0x04: 1, 0x05: 0, 0x0E: 31, 0x0F: 31, 0x10: 31, 0x11: 31, 0x17: 31, 0x21: 1, 0x22: 255, 0x23: 255, 0x24: 0,
                0x25: 0x00, 0x26: 0xFF, 0x27: 31}
        if engine % 2 == 0:
            regs.update({0x18: 15, 0x19: 0x99, 0x1A: 0x45, 0x1B: 0, 0x1C: 0, 0x1D: 0, 0x1E: 0, 0x1F: 0, 0x20: 0x05})
        else:
            regs.update({0x18: 5, 0x19: 0x05, 0x1A: 0, 0x1B: 0x1F, 0x1C: 0, 0x1D: 0x0C, 0x1E: 0, 0x1F: 1, 0x20: 0x16})
        return regs

    def receive(self, engine, byte):
        """The engine hands a byte to the host."""
        if len(self.rx[engine]) == 16:
            self.overflow[engine] = True
        else:
            self.rx[engine].append(byte)

    def transfer(self, data):
        self.log.append(tuple(data))
        assert len(data) == 2, "the chip takes one register access per chip select"
        addr = data[0] & 0x7F
        if data[0] & 0x80:
            self._write(addr, data[1])
            return bytes(2)
        return bytes((0, self._read(addr)))

    def _write(self, addr, value):
        e = self.sel
        if addr == 0x28:
            if self.has_detector:
                self.auto[0] = value & 1
        elif addr == 0x02:
            self.sel = value
        elif addr == 0x06:
            self.tbl_state = value & 31
        elif 0x07 <= addr <= 0x0C:
            self.staging[addr - 0x07] = value
        elif addr == 0x16:
            self.staging[6] = value
        elif e >= 2:
            return
        elif addr == 0x0D:
            if not self.regs[e][0x03] & 1:             # ignored while enabled
                self.table[e][self.tbl_state] = list(self.staging)
        elif addr == 0x12:
            if len(self.tx[e]) < (2048, 8)[e]:
                self.tx[e].append(value)
        elif addr == 0x15:
            self.tx[e], self.rx[e], self.overflow[e] = [], [], False
        else:
            assert addr in self.regs[e], "write to unknown register 0x%02x" % addr
            self.regs[e][addr] = value

    def _read(self, addr):
        e = self.sel
        if 0x28 <= addr <= 0x2F:
            if self.loading_reads:
                self.loading_reads -= 1
                return self.loading_reads & 0xFF
            return self.auto[addr - 0x28] if self.has_detector else 0
        if addr == 0x00:
            return 0x5E
        if addr == 0x01:
            return self.busy
        if addr == 0x13:
            return self.rx[e].pop(0) if self.rx[e] else 0
        if addr == 0x14:
            tx, rx = self.tx[e], self.rx[e]
            return (not tx) | (len(tx) == (2048, 8)[e]) << 1 | (not rx) << 2 | (len(rx) == 16) << 3 | self.overflow[e] << 4
        return self.regs[e][addr]
