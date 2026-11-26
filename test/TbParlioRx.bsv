package TbParlioRx;

import Clocks :: *;

import Parlio     :: *;
import ParlioEcp5 :: *;

interface TbParlioRx_ifc;
    method Bool done;
endinterface

typedef 3   RxSessions;
typedef 600 RxBeats;

//idle lane words before the session sync, one per session, odd and even counts
function UInt#(16) rx_idle(UInt#(2) session);
    case(session)
        0:       return 6;
        1:       return 9;
        default: return 13;
    endcase
endfunction

/*
 * ESP32 PARLIO TX as a sender: a PARLIO clock that runs only during a session,
 * 8 data lines that change at the edge opposite to the sampling edge, idle zero
 * words, the session sync 0x5051 (bytes 51 50), RxBeats 16-bit beats counting
 * from 1, then three bytes before the clock stops: one stray byte and two pad
 * words that stay in the input registers when the clock stops. Session 2 sends an extra 51
 * before the sync. The sink on the system clock stalls during session 1, so the
 * receiver must drop and count beats there. Each session must deliver beats in
 * order, with tuser on its first beat only, received plus dropped equal to the
 * beats sent, and every beat in sessions 0 and 2. The stray byte must never
 * reach a beat.
 */
module mkTbParlioRx#(ParlioSampleEdge sample)(TbParlioRx_ifc);
    //control-clock cycles: lead-in before the first session, pause between sessions, check after a session ends
    Integer cfg_lead  = 3000;
    Integer cfg_pause = 6000;
    Integer cfg_check = 600;

    Clock                  clk_control     <- exposeCurrentClock;
    MakeClockIfc#(Bit#(1)) i_sys_clock     <- mkUngatedClock(0);
    MakeClockIfc#(Bit#(1)) i_parlio_clock  <- mkUngatedClock(0);
    Reg#(UInt#(3))         rg_sys_phase    <- mkReg(0);
    Reg#(UInt#(4))         rg_parlio_phase <- mkReg(0);

    //sender state on the control clock
    Reg#(Bool)             rg_running      <- mkReg(False);
    Reg#(UInt#(32))        rg_wait         <- mkReg(fromInteger(cfg_lead));
    Reg#(UInt#(2))         rg_session      <- mkReg(0);
    Reg#(UInt#(16))        rg_word         <- mkReg(0);
    Reg#(Bit#(8))          rg_pin          <- mkReg(0);
    Reg#(Bool)             rg_started      <- mkReg(False);
    Reg#(Bool)             rg_stall        <- mkReg(False);
    //supervisor state, the sender never reads it
    Reg#(Bool)             rg_was_running  <- mkReg(False);
    Reg#(UInt#(32))        rg_check        <- mkReg(0);
    Reg#(Bool)             rg_done         <- mkReg(False);

    UInt#(16) idle     = rx_idle(rg_session);
    Bool      extra    = rg_session == 2;
    UInt#(16) sync_at  = idle + (extra ? 1 : 0);
    UInt#(16) tail     = sync_at + 2 + 2 * fromInteger(valueOf(RxBeats));
    UInt#(16) words    = tail + 3;

    //lane word w of the current session
    function Bit#(8) sender_word(UInt#(16) w);
        UInt#(16) beat = (w - sync_at - 2) / 2 + 1;
        Bit#(16)  b    = pack(beat);
        if(w < idle)                                         return 0;
        else if(w < sync_at)                                 return 8'h51;
        else if(w == sync_at)                                return 8'h51;
        else if(w == sync_at + 1)                            return 8'h50;
        else if(w < tail)                                    return ((w - sync_at) % 2 == 0) ? b[7:0] : b[15:8];
        else                                                 return 8'hc3;
    endfunction

    //the data lines change at the edge opposite to the sampling edge: phase 0 is falling, phase 5 is rising
    Integer cfg_launch_phase = sample == Rising ? 0 : 5;

    rule r_clocks;
        i_sys_clock.setClockValue(pack(rg_sys_phase >= 3));
        rg_sys_phase <= rg_sys_phase == 5 ? 0 : rg_sys_phase + 1;
        if(rg_running) begin
            UInt#(4) next = rg_parlio_phase == 9 ? 0 : rg_parlio_phase + 1;
            i_parlio_clock.setClockValue(pack(next >= 5));
            rg_parlio_phase <= next;
            if(next == fromInteger(cfg_launch_phase)) begin
                rg_pin  <= sender_word(rg_word);
                rg_word <= rg_word + 1;
                //the clock stops at the launch edge after the last word
                if(rg_word == words) begin
                    rg_running <= False;
                    rg_wait    <= fromInteger(cfg_pause);
                end
            end
        end
        else if(rg_wait != 0) begin
            rg_wait <= rg_wait - 1;
            Bool last = rg_session == fromInteger(valueOf(RxSessions) - 1);
            if(rg_wait == 1 && !(rg_started && last)) begin
                rg_running <= True;
                rg_started <= True;
                rg_word    <= 0;
                rg_pin     <= 0;
                if(rg_started) rg_session <= rg_session + 1;
            end
        end
    endrule

    Clock              clk_sys     =  i_sys_clock.new_clk;
    Clock              clk_parlio  =  i_parlio_clock.new_clk;
    MakeResetIfc       i_sys_reset <- mkReset(2, True, clk_sys);
    //200 system cycles = 120 PARLIO periods without activity, 20-cycle pulse
    ClockStopReset_ifc i_session   <- mkClockStopReset(clk_parlio, 200, 20, clocked_by clk_sys, reset_by i_sys_reset.new_rst);
    Reset              rst_sys     =  i_session.rst;
    Reset              rst_parlio  <- mkAsyncReset(2, rst_sys, clk_parlio);

    ParlioRxCfg_t#(16)   cfg    =  parlio_rx_cfg('h5051);
    ParlioRxCfg_t#(16)   cfg_s  =  cfg;
    cfg_s.sample = sample;
    ParlioRx_ifc#(16, 8) i_rx   <- mkParlioRx(cfg_s, clk_parlio, rst_parlio, clocked_by clk_sys, reset_by rst_sys);
    ParlioRxPins_ifc#(8) i_pins <- mkParlioEcp5Lane(sample, i_rx.lane, clocked_by clk_parlio, reset_by rst_parlio);

    ReadOnly#(Bit#(8))   w_pin  <- mkNullCrossingWire(clk_parlio, rg_pin);
    ReadOnly#(Bool)      w_hold <- mkNullCrossingWire(clk_sys, rg_stall);

    rule r_pins;
        i_pins.pins(w_pin);
    endrule

    //sink on the system clock, its counters restart with every session
    Reg#(UInt#(16)) rg_received <- mkReg(0,     clocked_by clk_sys, reset_by rst_sys);
    Reg#(UInt#(16)) rg_last     <- mkReg(0,     clocked_by clk_sys, reset_by rst_sys);
    Reg#(UInt#(16)) rg_firsts   <- mkReg(0,     clocked_by clk_sys, reset_by rst_sys);
    Reg#(Bool)      rg_gap      <- mkReg(False, clocked_by clk_sys, reset_by rst_sys);

    rule r_sink;
        Bool ready = !w_hold;
        i_rx.m_axis.ptready(ready);
        if(ready && i_rx.m_axis.tvalid) begin
            UInt#(16) v     = unpack(i_rx.m_axis.tdata);
            Bool      first = i_rx.m_axis.tuser == 1;
            if(v <= rg_last || v > fromInteger(valueOf(RxBeats)) || first != (rg_received == 0)) begin
                $display("ERROR rx sample=%s: beat %0d after %0d, first=%0d, received=%0d", sample == Rising ? "rising" : "falling", v, rg_last, first, rg_received);
                $finish(1);
            end
            if(v != rg_last + 1) rg_gap <= True;
            rg_received <= rg_received + 1;
            rg_last     <= v;
            if(first) rg_firsts <= rg_firsts + 1;
        end
    endrule

    //supervisor on the control clock, checks each session after its data has drained and before the session reset
    ReadOnly#(UInt#(16)) w_received  <- mkNullCrossingWire(clk_control, rg_received);
    ReadOnly#(UInt#(16)) w_last      <- mkNullCrossingWire(clk_control, rg_last);
    ReadOnly#(UInt#(16)) w_firsts    <- mkNullCrossingWire(clk_control, rg_firsts);
    ReadOnly#(Bool)      w_gap       <- mkNullCrossingWire(clk_control, rg_gap);
    ReadOnly#(UInt#(32)) w_overflows <- mkNullCrossingWire(clk_control, i_rx.overflows);
    ReadOnly#(Bool)      w_locked    <- mkNullCrossingWire(clk_control, i_rx.locked);
    Reg#(UInt#(32))      rg_dropped  <- mkReg(0);

    rule r_stall;
        rg_stall <= rg_running && rg_session == 1 && rg_word >= 300 && rg_word < 900;
    endrule

    rule r_supervise (!rg_done);
        rg_was_running <= rg_running;
        if(rg_was_running && !rg_running) rg_check <= fromInteger(cfg_check);
        else if(rg_check != 0)            rg_check <= rg_check - 1;
        if(rg_check == 1) begin
            UInt#(32) beats = fromInteger(valueOf(RxBeats));
            Bool      clean = rg_session != 1;
            if(!w_locked || w_firsts != 1 || w_last != fromInteger(valueOf(RxBeats)) ||
               zeroExtend(w_received) + w_overflows != beats ||
               (clean && (w_overflows != 0 || w_gap)) || (!clean && w_overflows == 0)) begin
                $display("ERROR rx sample=%s session %0d: received=%0d last=%0d firsts=%0d overflows=%0d locked=%0d",
                    sample == Rising ? "rising" : "falling", rg_session, w_received, w_last, w_firsts, w_overflows, w_locked);
                $finish(1);
            end
            if(!clean) rg_dropped <= w_overflows;
            if(rg_session == fromInteger(valueOf(RxSessions) - 1)) begin
                $display("PASS rx sample=%s: %0d sessions with idle prefixes 6, 9, 13 and a partial sync, %0d beats dropped and counted during a stall",
                    sample == Rising ? "rising" : "falling", valueOf(RxSessions), rg_dropped);
                rg_done <= True;
            end
        end
    endrule

    method done = rg_done;
endmodule

endpackage
