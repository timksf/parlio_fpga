package ParlioSession;

import Clocks :: *;

interface ClockStopReset_ifc;
    //current clock, pulses once each time the monitored clock stops
    interface Reset rst;
    (* always_ready *)
    method Bool stopped;
endinterface

/*
 * Session reset for a receiver-supplied PARLIO clock. The receiver starts a
 * stream session by stopping its clock for longer than stop_cycles of the
 * current clock and then starting it again. When the stop is detected, rst
 * pulses for pulse_cycles while the monitored clock is still stopped. The
 * source refills its buffers during the pulse, and reset synchronizers in the
 * PARLIO domain release on a fixed edge count after the clock restarts. Every
 * session therefore starts at the same edge, and the receiver needs no in-band
 * sync to find the beat alignment.
 *
 * Activity is bit 3 of a counter on the monitored clock. It toggles slowly
 * enough for any monitored clock below 4x the current clock, and stop_cycles
 * must exceed 16 monitored-clock periods.
 */
module mkClockStopReset#(Clock monitored, Integer stop_cycles, Integer pulse_cycles)(ClockStopReset_ifc);
    if(stop_cycles >= 65535 || pulse_cycles >= 65535) error("ClockStopReset counts are 16 bits");
    UInt#(16) cfg_stop  = fromInteger(stop_cycles);
    UInt#(16) cfg_pulse = fromInteger(pulse_cycles);

    Clock clk <- exposeCurrentClock;

    Reg#(UInt#(4))     rg_activity <- mkReg(0, clocked_by monitored, reset_by noReset);
    ReadOnly#(Bit#(1)) i_activity  <- mkNullCrossingWire(clk, pack(rg_activity)[3]);

    Reg#(Bit#(1))      rg_sync_1   <- mkReg(0);
    Reg#(Bit#(1))      rg_sync_2   <- mkReg(0);
    Reg#(Bit#(1))      rg_last     <- mkReg(0);
    Reg#(UInt#(16))    rg_quiet    <- mkReg(0);
    Reg#(Bool)         rg_stopped  <- mkReg(True);
    Reg#(UInt#(16))    rg_pulse    <- mkReg(cfg_pulse);
    MakeResetIfc       i_reset     <- mkReset(2, True, clk);

    rule r_activity;
        rg_activity <= rg_activity + 1;
    endrule

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_watch;
        rg_sync_1 <= i_activity;
        rg_sync_2 <= rg_sync_1;
        rg_last   <= rg_sync_2;

        Bool toggled  = rg_sync_2 != rg_last;
        Bool quiet    = rg_quiet >= cfg_stop;
        Bool stop_now = !toggled && quiet && !rg_stopped;
        if(toggled) begin
            rg_quiet   <= 0;
            rg_stopped <= False;
        end
        else if(!quiet)   rg_quiet   <= rg_quiet + 1;
        else if(stop_now) rg_stopped <= True;

        if(stop_now)           rg_pulse <= cfg_pulse;
        else if(rg_pulse != 0) rg_pulse <= rg_pulse - 1;
    endrule

    rule r_reset (rg_pulse != 0);
        i_reset.assertReset;
    endrule

    interface rst = i_reset.new_rst;
    method stopped = rg_stopped;
endmodule

endpackage
