// autodetect: listen to two pins nobody has described, work out what is on them, load an engine that receives it and
// send the bytes out on a UART, with no host. Design: docs/autodetect.md; reference model: sw/model/autodetect.py.
//
//   listen -> rates -> match (one signature per clock) -> choose -> load from ROM -> wait for idle -> run (and watch)
//
// It configures the engines through the same register bus the SPI host uses, so it can do nothing the host cannot:
// engine 0 receives, engine 1 runs uart_tx on P5 (115200 8N1) and this block moves bytes between their FIFOs.
// Status: P6 a program is loaded and running, P7 the protocol is known, P8 received bytes were lost (sticky).
// A signature that matches is only a candidate. While its receiver runs, detect_measure judges every frame; the protocol is
// `known` while enough in a row were right and none was wrong since. If they keep going wrong, it listens again.
// Starts when P4 is high as reset is released, or when the host writes 1 to AUTO. P3 high: the next byte received is the
// calibration byte 0x01, which settles the bit order and is not passed on.
// Driving the observed bus (P11, P12) is decided by tx_gate.v alone; this block only tells it what it has seen.
`default_nettype none
module autodetect (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        pin_a,           // P11
    input  wire        pin_b,           // P12
    input  wire        pin_start,       // P4
    input  wire        pin_calibrate,   // P3
    // host control (register AUTO)
    input  wire        host_start,
    input  wire        host_stop,
    // register bus: while `bus_busy` the detector drives it instead of the host
    output wire        bus_busy,
    output reg  [6:0]  bus_addr,
    output reg  [7:0]  bus_wdata,
    output reg         bus_wr,
    input  wire        host_takes_over, // the host wrote an engine's CTRL or table: stop passing bytes on
    // transmit gate
    output wire [1:0]  tx_pads,         // pads the matched protocol may pull low
    output wire        confirmed,
    output wire        ready,           // the bus has been quiet
    input  wire [1:0]  tx_request,      // the engines want to pull these pads
    input  wire [1:0]  tx_driving,      // and these are being pulled
    // byte mover: engine 0's receive FIFO -> engine 1's transmit FIFO
    input  wire        rx_empty,
    input  wire        rx_overflow,
    input  wire [7:0]  rx_head,
    input  wire        tx_full,
    input  wire        rx_push,         // engine 0 receives a byte just now
    input  wire        rx_status,       // ... which is the verdict on a CAN frame
    input  wire [7:0]  rx_data,
    output wire        move,            // pop engine 0 and push `move_byte` into engine 1 in this clock
    output wire [7:0]  move_byte,
    output wire        take,            // pop engine 0 without passing the byte on (calibration)
    // report
    output wire        active,          // not off: P6..P8 are status pins
    output wire        loaded,
    output reg         matched,         // a signature matched
    output wire        known,           // and the frames received since prove it right
    output reg         lost,
    output reg  [3:0]  entry,           // signature that matched
    output reg  [15:0] features,
    output wire [19:0] unit,
    output reg  [3:0]  frame_length,
    output reg         odd,             // UART with parity: it is odd
    output wire        break_seen       // UART: the line was held low for longer than a frame (LIN, DMX512)
);
  localparam [3:0] S_BOOT = 0, S_OFF = 1, S_CLEAR = 2, S_LISTEN = 3, S_RATES = 4, S_MATCH = 5, S_CHOOSE = 6,
                   S_LOAD = 7, S_WAIT = 8, S_ENABLE = 9, S_RUN = 10;
  localparam [2:0] P_NONE = 0, P_CLOCKED = 1, P_CLOCKED9 = 2, P_CAN = 3, P_UART_RX = 4, P_UART_TX = 5, P_UART_PARITY = 6;

  // ---- inputs: two flip-flops, then the glitch filter: a new level counts once it has lasted 4 clocks ----
  reg [1:0] sync_a, sync_b, sync_s, sync_c;
  reg [5:0] held_a, held_b;                    // for how long the input has differed from the level believed
  // After an attempt that ends in "unknown" the next one asks for 64 clocks instead of 4, then 4 again, and so on:
  // spikes too long for the short filter do not get through the long one, and fast signals only through the short one.
  reg       slow;
  wire      full_a = slow ? held_a == 6'd63 : held_a >= 6'd3;
  wire      full_b = slow ? held_b == 6'd63 : held_b >= 6'd3;
  reg       a, b;
  always @(posedge clk) begin
    sync_a <= {sync_a[0], pin_a};
    sync_b <= {sync_b[0], pin_b};
    sync_s <= {sync_s[0], pin_start};
    sync_c <= {sync_c[0], pin_calibrate};
    held_a <= (sync_a[1] == a || full_a) ? 6'd0 : held_a + 6'd1;
    held_b <= (sync_b[1] == b || full_b) ? 6'd0 : held_b + 6'd1;
    if (sync_a[1] != a && full_a) a <= sync_a[1];
    if (sync_b[1] != b && full_b) b <= sync_b[1];
    if (!rst_n) begin
      a <= 1'b1;  b <= 1'b1;  held_a <= 6'd0;  held_b <= 6'd0;
    end
  end

`ifdef FILTER_PROOF
  `include "filter_proof.vh"
`endif

  reg [3:0] state;
  reg [4:0] step;                       // boot delay, rate window, or register write within a part of the load
  wire      decide, clocked, clock_is_b, idle_a, idle_b, changes_high, changes_low, data_falling, data_ge4;
  wire      nine_bits, on_grid, low_le9, can_shape, line_coded;
  wire      eleven_bits, runs_1_2, pulse_cells, two_wire, break_now;
  wire [19:0] clock_half;
  wire [2:0]  lead;
  wire        short_low;

  wire      line_idle, watch_start, judge;
  wire       parity_steady, parity_odd, good_enough, failed;
  reg  [2:0]  prog;                     // program of engine 0 (what was decided)
  reg  [15:0] period;
  reg         half;                     // and half a clock more per tick
  reg  [3:0]  data_bits;                // uart: data bits per frame
  wire [3:0] found_length;
  wire [3:0] watch_index = frame_length - 4'd7;
  detect_measure measure (
      .clk(clk), .clear(state == S_CLEAR || !rst_n), .run(state == S_LISTEN), .a(a), .b(b), .decide(decide),
      .watch_start(watch_start), .watch(state == S_RUN), .judge(judge), .prog(prog), .watch_frame(watch_index[2:0]),
      .data_bits(data_bits), .want_odd(odd), .load_unit({1'd0, period, half, 2'd0}),
      .got(rx_push), .got_status(rx_status), .got_byte(rx_data), .parity_steady(parity_steady), .parity_odd(parity_odd),
      .good_enough(good_enough), .confirmed(confirmed), .failed(failed), .line_idle(line_idle),
      .clocked(clocked), .clock_is_b(clock_is_b), .idle_a(idle_a), .idle_b(idle_b),
      .data_changes_high(changes_high), .data_changes_low(changes_low), .data_falling(data_falling),
      .data_edges_ge4(data_ge4), .nine_bits(nine_bits), .clock_half(clock_half), .unit(unit),
      .frame_length(found_length), .on_grid(on_grid), .low_le9(low_le9), .can_shape(can_shape),
      .line_coded(line_coded), .eleven_bits(eleven_bits), .runs_1_2(runs_1_2), .pulse_cells(pulse_cells),
      .two_wire(two_wire), .break_seen(break_now), .lead(lead), .short_low(short_low));
  // a 1-Wire presence counts only on a signal that also has very short lows
  wire [2:0] lead_ok = {lead[2] && short_low, lead[1:0]};

  // ---- the feature word ----
  reg uart_rate, can_rate;
  wire uart_frame = found_length == 4'd10 || (found_length == 4'd11 && parity_steady);
  wire idle_clock = clock_is_b ? idle_b : idle_a;
  // bits 2, 3, 4, 13 and 15 say different things with and without a clock
  wire [15:0] found = clocked ?
      {nine_bits, 1'b0, eleven_bits, 2'd0, lead_ok, 3'd0, changes_low, changes_high, idle_clock, 1'b0, 1'b1} :
      {break_now, line_coded, can_shape, uart_rate, can_rate, lead_ok, uart_frame, low_le9, on_grid,
       two_wire, runs_1_2, pulse_cells, line_idle, 1'b0};

  wire [19:0] rate_lowest, rate_highest;
  wire        rate_can, rate_half, rate_last;
  wire [15:0] rate_period;
  autodetect_rates rates (.index(step), .lowest(rate_lowest), .highest(rate_highest), .half(rate_half), .period(rate_period),
                          .is_can(rate_can), .last(rate_last));
  reg         standard_half;           // the timing for the standard rate that was found
  reg  [15:0] standard_period;
  wire in_window = unit >= rate_lowest && unit <= rate_highest;

  wire [15:0] sig_mask, sig_value;
  wire [2:0]  sig_prog;
  wire        sig_last;
  reg  [3:0]  index;
  autodetect_signatures signatures (.index(index), .mask(sig_mask), .value(sig_value), .prog(sig_prog), .last(sig_last));
  wire match = ((features ^ sig_value) & sig_mask) == 16'd0;           // the one comparison that checks every pattern

  // ---- what to load ----
  reg  [2:0]  matched_prog;
  // a clock whose data changes in both halves offers no edge to sample on: unknown
  wire [2:0]  inferred = (clocked && data_ge4 && !(changes_high && changes_low)) ? (features[15] ? P_CLOCKED9 : P_CLOCKED) :
                         (!clocked && on_grid && !line_coded && unit != 20'hFFFFF && unit >= 20'd16 &&
                          found_length >= 4'd7 && found_length <= 4'd10) ? P_UART_RX : P_NONE;
  wire        parity_frame = !clocked && found_length == 4'd11;
  wire [2:0]  wanted = !matched ? inferred : (matched_prog == P_UART_RX && parity_frame) ? P_UART_PARITY : matched_prog;
  // A matched UART or CAN gets the timing of the exact standard rate; without a match it is what was measured.
  // 8 ticks a bit: a tick is unit / 8 clocks, to the nearest half, and must give the bit time to within 3 %. The distance
  // from 8 ticks to the unit is that to the nearest multiple of 4.
  wire [20:0] unit_2   = {1'b0, unit} + 21'd2;
  wire [16:0] halves   = unit_2[18:2];                                    // half clocks per tick
  wire [2:0]  miss     = unit[1] ? 3'd4 - {1'b0, unit[1:0]} : {1'b0, unit[1:0]};
  wire        timed_ok = unit >= 20'd16 && {12'd0, miss} <= unit[19:5] && unit_2[20:19] == 2'd0;
  wire        clocked_prog = wanted == P_CLOCKED || wanted == P_CLOCKED9;
  wire        loadable = clocked_prog ? clock_half >= 20'd8 :
                         wanted == P_UART_RX ? matched || timed_ok :
                         wanted == P_CAN || wanted == P_UART_PARITY;

  reg         falling, inverted;        // sample the falling clock edge; the line idles low
  reg         data_is_b;

  // ---- the loader: a list of register writes in five parts ----
  localparam [2:0] L_STOP = 0, L_TABLE = 1, L_SETUP = 2, L_DONE = 3;
  reg [2:0] part;
  reg       which;                      // engine being loaded
  reg [4:0] row;                        // table word being written

  wire [2:0]  rom_prog = which ? P_UART_TX : prog;
  wire [55:0] rom_word;
  autodetect_programs programs (.prog(rom_prog), .state(row), .word(rom_word));
  wire [4:0] uart_wait_state;
  wire [3:0] at_i2c, at_can, at_uart;
  autodetect_constants constants (.uart_wait_state(uart_wait_state), .sig_i2c(at_i2c), .sig_can(at_can),
                                  .sig_uart(at_uart));

  // patches to the ROM word, as sw/model/autodetect.py does: swap a pair of condition codes, set the data-bit count
  localparam AB = 5, AW = 4 + AB;
  // `hi` is the condition's bit 4 (kept in the default arc's spare bits): codes 16..31 are never swapped
  function [3:0] swapped(input [3:0] c, input hi, input fall, input inv);
    if (!hi && fall && (c == 4'd11 || c == 4'd12))     swapped = c ^ 4'b0111;       // in2_low <-> in2_high
    else if (!hi && inv && (c == 4'd7 || c == 4'd8))   swapped = c ^ 4'b1111;       // in_low <-> in_high
    else                                               swapped = c;
  endfunction
  wire swap_in2 = !which && falling;
  wire swap_in  = !which && inverted;
  wire set_bits = !which && prog == P_UART_RX && row == uart_wait_state;
  reg [55:0] word;
  always @* begin
    word = rom_word;
    word[0*AW+AB +: 4] = swapped(rom_word[0*AW+AB +: 4], rom_word[2*AW+AB],     swap_in2, swap_in);
    word[1*AW+AB +: 4] = swapped(rom_word[1*AW+AB +: 4], rom_word[2*AW+AB + 1], swap_in2, swap_in);
    if (set_bits) word[3*AW+17 +: 4] = data_bits;
  end

  // table part: step 0 writes the state number, 1..7 the bytes, 8 commits
  wire [2:0] byte_no = step[2:0] - 3'd1;
  reg  [6:0] setup_addr;
  reg  [7:0] setup_data;
  wire       can  = prog == P_CAN;
  wire       par  = prog == P_UART_PARITY;                 // counts ones with a CRC of 1 bit, whose residue is the parity
  wire [7:0] pin_data  = data_is_b ? 8'd12 : 8'd11;
  wire [7:0] pin_clock = data_is_b ? 8'd11 : 8'd12;
  always @* begin
    case (step)
      5'd0:  begin setup_addr = 7'h04; setup_data = which ? 8'd65 : period[7:0];  end   // 60 MHz / 65 / 8 = 115385 baud
      5'd1:  begin setup_addr = 7'h05; setup_data = which ? 8'd0  : period[15:8]; end
      5'd2:  begin setup_addr = 7'h0E; setup_data = which ? 8'd5  : 8'd31; end          // uart_tx drives P5; rx drives nothing
      5'd3:  begin setup_addr = 7'h0F; setup_data = 8'd31; end
      5'd4:  begin setup_addr = 7'h10; setup_data = 8'd31; end
      5'd5:  begin setup_addr = 7'h11; setup_data = which ? 8'd31 : pin_data;  end
      5'd6:  begin setup_addr = 7'h17; setup_data = which ? 8'd31 : pin_clock; end
      5'd7:  begin setup_addr = 7'h20; setup_data = 8'h05; end                          // CAN stuffing and CRC
      5'd8:  begin setup_addr = 7'h18; setup_data = par ? 8'd1 : 8'd15; end
      5'd9:  begin setup_addr = 7'h19; setup_data = par ? 8'd1 : 8'h99; end
      5'd10: begin setup_addr = 7'h1A; setup_data = par ? 8'd0 : 8'h45; end
      5'd11: begin setup_addr = 7'h1B; setup_data = 8'd0; end
      5'd12: begin setup_addr = 7'h1C; setup_data = 8'd0; end
      5'd13: begin setup_addr = 7'h1D; setup_data = {7'd0, par && odd}; end
      5'd14: begin setup_addr = 7'h1E; setup_data = 8'd0; end
      5'd15: begin setup_addr = 7'h1F; setup_data = 8'd0; end
      5'd16: begin setup_addr = 7'h24; setup_data = {6'd0, half && !which, 1'b0}; end   // MODE: plain pin input
      5'd17: begin setup_addr = 7'h27; setup_data = 8'd31; end                          // no select pin
      default: begin setup_addr = 7'h15; setup_data = 8'd0; end                         // empty the FIFOs
    endcase
  end
  localparam [4:0] SETUP_LAST = 5'd18;

  always @* begin
    bus_wr = 1'b0; bus_addr = 7'h02; bus_wdata = {7'd0, which};
    if (state == S_LOAD) begin
      bus_wr = 1'b1;
      case (part)
        L_STOP: if (step != 0) begin bus_addr = 7'h03; bus_wdata = 8'd0; end          // SEL, then CTRL = 0
        L_TABLE:
          if (step == 0)      begin bus_addr = 7'h06; bus_wdata = {3'd0, row}; end
          else if (step == 8) begin bus_addr = 7'h0D; bus_wdata = 8'd0; end
          else begin
            bus_addr  = (byte_no == 3'd6) ? 7'h16 : 7'h07 + {4'd0, byte_no};
            bus_wdata = word[{byte_no, 3'b000} +: 8];
          end
        L_SETUP: begin
          bus_addr = setup_addr; bus_wdata = setup_data;
          // engine 1 only sends serial: its stuffing and CRC registers are left as they are
          if (which && step >= 5'd7 && step <= 5'd15) bus_wr = 1'b0;
        end
        default:                                                                       // start the transmitter
          if (step != 0) begin bus_addr = 7'h03; bus_wdata = 8'd1; end
      endcase
    end else if (state == S_ENABLE) begin
      bus_wr = 1'b1;
      if (step != 0) begin bus_addr = 7'h03; bus_wdata = can ? 8'h13 : 8'h01; end     // CAN: stuffing and resync
      else bus_wdata = 8'd0;                                                           // SEL = 0
    end
  end
  assign bus_busy = (state == S_LOAD) || (state == S_ENABLE);

  // ---- the bus has been quiet for 10 bit times (clocked: 4 half periods) ----
  // Before the receiver is enabled, so that it starts on a word boundary; after that, for the transmit gate, so that it
  // never opens in the middle of a frame (of another sender, or one an engine has already half sent into a shut gate).
  reg  [23:0] quiet;
  wire        clocked_loaded = prog == P_CLOCKED || prog == P_CLOCKED9;
  // A data line has no level of its own to wait for: it is enough that it holds still while the clock rests.
  reg         was_data;
  wire        data_now = clock_is_b ? a : b;
  wire        clock_rests = clock_is_b ? (b == idle_b) : (a == idle_a);
  wire        both_idle = clocked_loaded ? (clock_rests && data_now == was_data) : a == line_idle;
  always @(posedge clk) was_data <= data_now;
  wire        calm = both_idle && (state == S_WAIT || (tx_request & tx_pads) == 2'b00);
  // Registered: it is only used in S_WAIT and S_RUN, where the measurement has long stopped changing, and the choice of
  // clock input, the adder and the comparison with `quiet` are too long a path for one clock.
  reg  [23:0] needed;
  always @(posedge clk)
    needed <= clocked_loaded ? {2'd0, clock_half, 2'b00} : {1'b0, unit, 3'b000} + {3'b000, unit, 1'b0};
  assign ready = state == S_RUN && calm && quiet >= needed;

  // ---- what may send: only a signature match, and only on the pads that protocol's sender uses ----
  wire sig_i2c  = matched && entry == at_i2c;
  wire sig_can  = matched && entry == at_can;
  wire sig_uart = matched && entry == at_uart && prog == P_UART_RX;    // the reply goes on the other wire, P12, without parity
  assign tx_pads = state != S_RUN ? 2'b00 : {sig_uart || sig_i2c, sig_can || sig_i2c};

  // on a shared bus, what we send ourselves is not evidence about the others: do not judge until it is quiet again
  reg  sending;
  wire shared = sig_i2c || sig_can;
  always @(posedge clk)
    if (state != S_RUN || !shared) sending <= 1'b0;
    else if (tx_driving != 2'b00) sending <= 1'b1;
    else if (calm && quiet >= needed) sending <= 1'b0;
  assign judge = !sending && !(shared && tx_driving != 2'b00);
  assign watch_start = state == S_ENABLE && step == 5'd1;

  // ---- control ----
  reg bridging;                         // bytes are passed to engine 1 until the host takes an engine over
  always @(posedge clk) begin
    if (state == S_WAIT || state == S_RUN) begin
      if (!calm)              quiet <= 0;
      else if (quiet < needed) quiet <= quiet + 24'd1;
    end else quiet <= 0;
  end

  always @(posedge clk) begin
    if (!rst_n) begin
      state <= S_BOOT; step <= 0; matched <= 1'b0; lost <= 1'b0; entry <= 0; features <= 0; prog <= P_NONE;
      frame_length <= 0;  slow <= 1'b0;  odd <= 1'b0;
    end else if (host_stop) begin
      state <= S_OFF;
    end else if (host_start) begin
      state <= S_CLEAR; matched <= 1'b0; lost <= 1'b0; prog <= P_NONE; slow <= 1'b0;
    end else begin
      case (state)
        S_BOOT: begin                                    // wait for the synchronizers, then look at P4
          step <= step + 5'd1;
          if (step == 5'd7) state <= sync_s[1] ? S_CLEAR : S_OFF;
        end
        S_CLEAR: begin
          state <= S_LISTEN; step <= 0; uart_rate <= 1'b0; can_rate <= 1'b0;
        end
        S_LISTEN: if (decide) begin state <= S_RATES; step <= 0; end
        S_RATES: begin
          if (in_window) begin
            if (rate_can) can_rate <= 1'b1; else uart_rate <= 1'b1;
            standard_half <= rate_half;  standard_period <= rate_period;     // the same for 1 Mbit/s UART and CAN
          end
          step <= step + 5'd1;
          if (rate_last) begin state <= S_MATCH; step <= 0; end
        end
        S_MATCH: begin
          if (step == 0) begin                           // the rate flags are final: take the feature word
            features <= found; index <= 0; matched <= 1'b0; step <= 5'd1;
          end else if (match) begin
            matched <= 1'b1; entry <= index; matched_prog <= sig_prog; state <= S_CHOOSE;
          end else if (sig_last) state <= S_CHOOSE;
          else index <= index + 4'd1;
        end
        S_CHOOSE: begin
          step <= 0;
          frame_length <= found_length;
          if (loadable) begin
            state <= S_LOAD; part <= L_STOP; which <= 1'b0; row <= 0; prog <= wanted;
            period    <= clocked_prog ? 16'd1 : matched ? standard_period : halves[16:1];
            half      <= !clocked_prog && (matched ? standard_half : halves[0]);
            falling   <= clocked_prog && data_falling;
            inverted  <= wanted == P_UART_RX && !line_idle;
            data_is_b <= clocked_prog && !clock_is_b;
            data_bits <= found_length - (parity_frame ? 4'd3 : 4'd2);
            odd       <= wanted == P_UART_PARITY && parity_odd;
          end else begin                                 // unknown, or beyond the receivers: listen again
            state <= S_CLEAR;
            slow  <= !slow;
          end
        end
        S_LOAD: begin
          step <= step + 5'd1;
          case (part)
            L_STOP:  if (step == 5'd1) begin part <= L_TABLE; step <= 0; row <= 0; end
            L_TABLE: if (step == 5'd8) begin
                       step <= 0; row <= row + 5'd1;
                       if (row == 5'd31) part <= L_SETUP;
                     end
            L_SETUP: if (step == SETUP_LAST) begin
                       step <= 0;
                       if (which) part <= L_DONE;
                       else begin which <= 1'b1; part <= L_STOP; end
                     end
            default: if (step == 5'd1) begin state <= S_WAIT; step <= 0; end
          endcase
        end
        S_WAIT: begin
          if (calm && quiet >= needed) begin state <= S_ENABLE; step <= 0; end
        end
        S_ENABLE: begin
          step <= step + 5'd1;
          if (step == 5'd1) state <= S_RUN;
        end
        S_RUN: begin
          if (rx_overflow) lost <= 1'b1;
          // not what it was taken for: listen again. But once the host has taken over, its engines are left alone.
          if (failed && bridging && !host_takes_over) begin
            state <= S_CLEAR;  matched <= 1'b0;
            slow  <= !slow;
          end
        end
        default: ;
      endcase
    end
  end

  // ---- received bytes ----
  // A UART byte arrives mirrored, in the low `data_bits` bits: turn it round (which also drops the bits above).
  // With P3 high the first byte is the calibration byte 0x01: whichever way round gives 1 is the way to pass bytes on.
  reg        calibrated, mirror_set, mirror;
  wire [3:0] bits = (prog == P_UART_RX) ? data_bits : 4'd8;
  wire [3:0] drop = 4'd8 - bits;
  wire [7:0] as_is = rx_head & (8'hFF >> drop[2:0]);
  wire [7:0] turned = {rx_head[0], rx_head[1], rx_head[2], rx_head[3], rx_head[4], rx_head[5], rx_head[6], rx_head[7]}
                      >> drop[2:0];
  wire       waiting = sync_c[1] && !calibrated;
  wire       turn = mirror_set ? mirror : prog == P_UART_RX || prog == P_UART_PARITY;
  assign take      = (state == S_RUN) && bridging && !rx_empty && waiting;
  assign move      = (state == S_RUN) && bridging && !rx_empty && !tx_full && !waiting;
  assign move_byte = turn ? turned : as_is;

  always @(posedge clk) begin
    if (state != S_RUN) begin
      bridging <= 1'b1;  calibrated <= 1'b0;  mirror_set <= 1'b0;  mirror <= 1'b0;
    end else begin
      if (host_takes_over) bridging <= 1'b0;
      if (take) begin
        calibrated <= 1'b1;
        mirror_set <= as_is == 8'd1 || turned == 8'd1;
        mirror     <= turned == 8'd1;
      end
    end
  end

  assign active = state != S_BOOT && state != S_OFF;
  assign loaded = state == S_RUN;
  assign known  = loaded && matched && good_enough;
  assign break_seen = loaded && prog == P_UART_RX && break_now;
endmodule
