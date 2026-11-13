package TbEspClock;

import Clocks :: *;

import Parlio     :: *;
import ParlioEcp5 :: *;

interface TbEspClock_ifc;
    method Bool done;
endinterface

//32-bit Galois LFSR for random stimulus, shared with TbParlio
function Bit#(32) lfsr32_next(Bit#(32) state) = (state >> 1) ^ (state[0] == 1 ? 32'h80200003 : 0);

typedef 3000 SourceBeats;

/*
 * ESP32-style clocking: a free-running PARLIO clock unrelated to the source
 * clock, the async transport, 16-bit beats on an 8-bit lane, idle fill in whole
 * beats and the rising-launch ECP5 pins. The source runs 5/3 faster than the
 * PARLIO clock. A continuous phase checks backpressure and a sparse random
 * phase checks underflow fill. The PARLIO clock then stops twice. Each restart
 * must start a new session from the first beat, and the first payload byte
 * must reach the pins the same number of PARLIO edges after each restart.
 */
module mkTbEspClock(TbEspClock_ifc);
    //control-clock cycles: two pauses of the PARLIO clock, a session check before each and at the end
    Integer cfg_pause_1   = 260000;
    Integer cfg_resume_1  = 266000;
    Integer cfg_pause_2   = 530000;
    Integer cfg_resume_2  = 536000;
    Integer cfg_check_1   = 255000;
    Integer cfg_check_2   = 520000;
    Integer cfg_check_end = 790000;

    Clock                  clk_control     <- exposeCurrentClock;
    MakeClockIfc#(Bit#(1)) i_sys_clock     <- mkUngatedClock(0);
    MakeClockIfc#(Bit#(1)) i_parlio_clock  <- mkUngatedClock(0);
    Reg#(UInt#(3))         rg_sys_phase    <- mkReg(0);
    Reg#(UInt#(4))         rg_parlio_phase <- mkReg(0);
    //own counter: the checker reads the clock phase, so this rule must not read anything the checker writes
    Reg#(UInt#(32))        rg_clock_cycle  <- mkReg(0);

    Bool parlio_paused = (rg_clock_cycle >= fromInteger(cfg_pause_1) && rg_clock_cycle < fromInteger(cfg_resume_1)) ||
                         (rg_clock_cycle >= fromInteger(cfg_pause_2) && rg_clock_cycle < fromInteger(cfg_resume_2));

    rule r_clocks;
        rg_clock_cycle <= rg_clock_cycle + 1;
        i_sys_clock.setClockValue(pack(rg_sys_phase >= 3));
        rg_sys_phase <= rg_sys_phase == 5 ? 0 : rg_sys_phase + 1;
        if(!parlio_paused) begin
            i_parlio_clock.setClockValue(pack(rg_parlio_phase >= 5));
            rg_parlio_phase <= rg_parlio_phase == 9 ? 0 : rg_parlio_phase + 1;
        end
    endrule

    Clock              clk_sys     =  i_sys_clock.new_clk;
    Clock              clk_parlio  =  i_parlio_clock.new_clk;
    MakeResetIfc       i_sys_reset <- mkReset(2, True, clk_sys);
    //200 system cycles = 120 PARLIO periods without activity, 20-cycle pulse
    ClockStopReset_ifc i_session   <- mkClockStopReset(clk_parlio, 200, 20, clocked_by clk_sys, reset_by i_sys_reset.new_rst);
    Reset              rst_sys     =  i_session.rst;
    Reset              rst_parlio  <- mkAsyncReset(2, rst_sys, clk_parlio);

    ParlioTxCfg_t#(16)     cfg    =  parlio_tx_cfg(EspClock, Async);
    ParlioTx_ifc#(16, 8)   i_tx   <- mkParlioTx(cfg, clk_parlio, rst_parlio, clocked_by clk_sys, reset_by rst_sys);
    ParlioDataPins_ifc#(8) i_pins <- mkParlioEcp5Data(cfg.launch, i_tx.lane, clocked_by clk_parlio, reset_by rst_parlio);

    //source on the system clock, payload beats count from 1 and the idle beat is 0
    Reg#(UInt#(16)) rg_sent         <- mkReg(0,            clocked_by clk_sys, reset_by rst_sys);
    Reg#(Bit#(32))  rg_random       <- mkReg(32'h1d872b41, clocked_by clk_sys, reset_by rst_sys);
    Reg#(Bool)      rg_backpressure <- mkReg(False,        clocked_by clk_sys, reset_by rst_sys);

    rule r_source;
        Bool dense = rg_sent < 1000;
        Bool valid = rg_sent < fromInteger(valueOf(SourceBeats)) && (dense || rg_random[2:0] == 0);
        axis_drive(i_tx.s_axis, pack(rg_sent + 1), valid);
        if(valid && i_tx.s_axis.tready)  rg_sent <= rg_sent + 1;
        if(valid && !i_tx.s_axis.tready) rg_backpressure <= True;
        rg_random <= lfsr32_next(rg_random);
    endrule

    //checker on the PARLIO clock: beat order, low byte first, idle beats as two zero bytes,
    //then the pin word, which the rising-launch ODDR presents one cycle after the lane
    Reg#(UInt#(16)) rg_received      <- mkReg(0,     clocked_by clk_parlio, reset_by rst_parlio);
    Reg#(Bool)      rg_high          <- mkReg(False, clocked_by clk_parlio, reset_by rst_parlio);
    Reg#(Bool)      rg_beat_valid    <- mkReg(False, clocked_by clk_parlio, reset_by rst_parlio);
    Reg#(Bit#(8))   rg_lane_previous <- mkReg(0,     clocked_by clk_parlio, reset_by rst_parlio);
    Reg#(Bool)      rg_armed         <- mkReg(False, clocked_by clk_parlio, reset_by rst_parlio);

    rule r_arm (!rg_armed);
        rg_armed <= True;
    endrule

    rule r_check (rg_armed);
        Bit#(16) expected = pack(rg_received + 1);
        if(!rg_high) begin
            if(i_tx.lane.valid && i_tx.lane.data != expected[7:0]) begin
                $display("ERROR esp-clock: low byte expected=%h actual=%h", expected[7:0], i_tx.lane.data);
                $finish(1);
            end
            rg_beat_valid <= i_tx.lane.valid;
        end
        else begin
            if(i_tx.lane.valid != rg_beat_valid) begin
                $display("ERROR esp-clock: beat split across payload and idle");
                $finish(1);
            end
            if(i_tx.lane.valid) begin
                if(i_tx.lane.data != expected[15:8]) begin
                    $display("ERROR esp-clock: high byte expected=%h actual=%h", expected[15:8], i_tx.lane.data);
                    $finish(1);
                end
                rg_received <= rg_received + 1;
            end
        end
        if(!i_tx.lane.valid && i_tx.lane.data != 0) begin
            $display("ERROR esp-clock: idle byte carried %h", i_tx.lane.data);
            $finish(1);
        end
        rg_high <= !rg_high;
        if(i_pins.data != rg_lane_previous) begin
            $display("ERROR esp-clock: pins expected=%h actual=%h", rg_lane_previous, i_pins.data);
            $finish(1);
        end
        rg_lane_previous <= i_tx.lane.data;
    endrule

    //supervisor on the control clock
    ReadOnly#(UInt#(16)) w_sent          <- mkNullCrossingWire(clk_control, rg_sent);
    ReadOnly#(Bool)      w_backpressure  <- mkNullCrossingWire(clk_control, rg_backpressure);
    ReadOnly#(UInt#(16)) w_received      <- mkNullCrossingWire(clk_control, rg_received);
    ReadOnly#(UInt#(32)) w_underflows    <- mkNullCrossingWire(clk_control, i_tx.underflows);
    ReadOnly#(Bool)      w_stopped       <- mkNullCrossingWire(clk_control, i_session.stopped);
    ReadOnly#(Bit#(8))   w_pin_data      <- mkNullCrossingWire(clk_control, i_pins.data);
    Reg#(UInt#(32))      rg_cycle        <- mkReg(0);
    Reg#(UInt#(4))       rg_sessions     <- mkReg(0);
    Reg#(Bool)           rg_last_stopped <- mkReg(True);
    //PARLIO rising edges from each restart until payload is on the pins
    Reg#(UInt#(16))      rg_edges        <- mkReg(0);
    Reg#(Bool)           rg_counting     <- mkReg(False);
    Reg#(UInt#(16))      rg_first_edges  <- mkReg(0);
    Reg#(Bool)           rg_seen_first   <- mkReg(False);
    Reg#(Bool)           rg_done         <- mkReg(False);

    function Action check_session(Integer session) =
        action
            if(w_sent != fromInteger(valueOf(SourceBeats)) || w_received != w_sent || !w_backpressure ||
               w_underflows < 1000 || w_stopped || rg_sessions != fromInteger(session - 1)) begin
                $display("ERROR esp-clock session %0d: sent=%0d received=%0d backpressure=%0d underflows=%0d restarts=%0d",
                    session, w_sent, w_received, w_backpressure, w_underflows, rg_sessions);
                $finish(1);
            end
        endaction;

    rule r_supervise (!rg_done);
        rg_cycle        <= rg_cycle + 1;
        rg_last_stopped <= w_stopped;
        //restarts after the first session, ignores pre-reset register contents
        if(rg_cycle > 100000 && rg_last_stopped && !w_stopped) rg_sessions <= rg_sessions + 1;

        if(rg_cycle == fromInteger(cfg_resume_1) || rg_cycle == fromInteger(cfg_resume_2)) begin
            rg_counting <= True;
            rg_edges    <= 0;
        end
        else if(rg_counting) begin
            //rising edge of the generated PARLIO clock, then the first payload byte (beat 1, low byte 0x01) on the pins
            if(rg_parlio_phase == 5) rg_edges <= rg_edges + 1;
            if(w_pin_data == 8'h01) begin
                rg_counting <= False;
                if(!rg_seen_first) begin
                    rg_seen_first  <= True;
                    rg_first_edges <= rg_edges;
                end
                else if(rg_edges != rg_first_edges) begin
                    $display("ERROR esp-clock: restart latency %0d edges, earlier %0d", rg_edges, rg_first_edges);
                    $finish(1);
                end
            end
        end

        if(rg_cycle == fromInteger(cfg_check_1)) check_session(1);
        if(rg_cycle == fromInteger(cfg_check_2)) check_session(2);
        if(rg_cycle == fromInteger(cfg_check_end)) begin
            check_session(3);
            if(rg_counting || !rg_seen_first) begin
                $display("ERROR esp-clock: restart latency not measured twice");
                $finish(1);
            end
            $display("PASS esp-clock: async transport, 16-bit beats on 8-bit lane, idle fill, rising launch, clock-stop restart at a fixed %0d edges, underflows=%0d",
                rg_first_edges, w_underflows);
            rg_done <= True;
        end
    endrule

    method done = rg_done;
endmodule

endpackage
