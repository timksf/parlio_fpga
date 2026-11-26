package TbParlio;

import Clocks :: *;

import Parlio     :: *;
import ParlioEcp5 :: *;
import TbEspClock :: *;
import TbParlioRx :: *;

interface TbPhy_ifc#(numeric type width);
    method Bool done;
endinterface

//DUT cycles: idle start, dense and random phases, a gap around the reset, idle end
function Bool source_valid(UInt#(16) cycle, Bit#(32) random);
    if(cycle < 32 || (cycle >= 12080 && cycle < 12088) || cycle >= 16200) return False;
    else if(cycle < 2080 || (cycle >= 12088 && cycle < 12104))            return True;
    else                                                                  return unpack(random[0] | random[7]);
endfunction

/*
 * FPGA clock at every lane width: random tvalid bubbles must suppress whole
 * clock pulses, data must change only at falling edges and be stable at the
 * rising sampling edge, and a reset in mid-stream must drop nothing accepted.
 * The DUT clock has 8 control-clock phases, low in 0..3 and high in 4..7.
 */
module mkTbPhy(TbPhy_ifc#(width))
    provisos(
        Add#(width, d__, 32),
        Add#(1, e__, width)
    );
    //DUT cycles: the reset is asserted after an accepted beat, the run ends after the source has drained
    Integer cfg_reset_cycle = 12097;
    Integer cfg_end_cycle   = 16216;

    Clock                  clk_control  <- exposeCurrentClock;
    MakeClockIfc#(Bit#(1)) i_clock      <- mkUngatedClock(0);
    MakeResetIfc           i_reset      <- mkReset(2, True, i_clock.new_clk);
    Clock                  clk_dut      =  i_clock.new_clk;
    Reset                  rst_dut      =  i_reset.new_rst;
    Reg#(UInt#(3))         rg_phase     <- mkReg(0);
    Reg#(Bool)             rg_restarted <- mkReg(False);
    Reg#(Bool)             rg_done      <- mkReg(False);

    rule r_clock;
        i_clock.setClockValue(pack(rg_phase >= 4));
        rg_phase <= rg_phase + 1;
    endrule

    //FPGA-forwarded clock: direct transport, core and ECP5 pins on one clock
    ParlioTxCfg_t#(width)       cfg    =  parlio_tx_cfg(FpgaClock, Direct);
    ParlioTx_ifc#(width, width) i_tx   <- mkParlioTx(cfg, clk_dut, rst_dut, clocked_by clk_dut, reset_by rst_dut);
    ParlioPins_ifc#(width)      i_pins <- mkParlioEcp5Pins(cfg, i_tx.lane, clocked_by clk_dut, reset_by rst_dut);

    //source on the DUT clock, records what the transmitter accepted
    Reg#(UInt#(16))   rg_cycle          <- mkReg(0,            clocked_by clk_dut, reset_by rst_dut);
    Reg#(Bit#(32))    rg_random         <- mkReg(32'h8a27b391, clocked_by clk_dut, reset_by rst_dut);
    Reg#(Bit#(width)) rg_accepted_data  <- mkReg(0,            clocked_by clk_dut, reset_by rst_dut);
    Reg#(Bool)        rg_accepted_valid <- mkReg(False,        clocked_by clk_dut, reset_by rst_dut);
    Reg#(UInt#(16))   rg_accepted_count <- mkReg(0,            clocked_by clk_dut, reset_by rst_dut);

    rule r_source;
        Bool        valid  = source_valid(rg_cycle, rg_random);
        Bit#(width) data   = truncate(rg_random);
        Bool        accept = valid && i_tx.s_axis.tready;
        axis_drive(i_tx.s_axis, data, valid);
        if(!i_tx.s_axis.tready) begin
            $display("ERROR width=%0d: unexpected backpressure", valueOf(width));
            $finish(1);
        end
        rg_accepted_valid <= accept;
        if(accept) begin
            rg_accepted_data  <= data;
            rg_accepted_count <= rg_accepted_count + 1;
        end
        rg_random <= lfsr32_next(rg_random);
        if(rg_cycle < fromInteger(cfg_end_cycle)) rg_cycle <= rg_cycle + 1;
    endrule

    //observer on the control clock
    ReadOnly#(Bool)        i_reset_status   <- isResetAssertedDirect(clocked_by clk_dut, reset_by rst_dut);
    ReadOnly#(Bool)        w_in_reset       <- mkNullCrossingWire(clk_control, i_reset_status._read);
    ReadOnly#(UInt#(16))   w_cycle          <- mkNullCrossingWire(clk_control, rg_cycle);
    ReadOnly#(Bit#(width)) w_accepted_data  <- mkNullCrossingWire(clk_control, rg_accepted_data);
    ReadOnly#(Bool)        w_accepted_valid <- mkNullCrossingWire(clk_control, rg_accepted_valid);
    ReadOnly#(UInt#(16))   w_accepted_count <- mkNullCrossingWire(clk_control, rg_accepted_count);
    ReadOnly#(Bit#(width)) w_data           <- mkNullCrossingWire(clk_control, i_pins.data);
    ReadOnly#(Bit#(1))     w_pclk           <- mkNullCrossingWire(clk_control, i_pins.clk);
    Reg#(Bit#(width))      rg_sample_data   <- mkReg(0);
    Reg#(Bool)             rg_sample_valid  <- mkReg(False);
    Reg#(UInt#(16))        rg_sample_count  <- mkReg(0);
    Reg#(UInt#(16))        rg_sampled       <- mkReg(0);
    Reg#(Bit#(width))      rg_previous_data <- mkReg(0);
    Reg#(UInt#(32))        rg_total_samples <- mkReg(0);
    Reg#(UInt#(32))        rg_total_gaps    <- mkReg(0);

    //observe between DUT edges: phase 1 follows falling, phase 5 follows rising
    rule r_observe (!rg_done);
        if(w_in_reset) begin
            rg_sample_data   <= 0;
            rg_sample_valid  <= False;
            rg_sample_count  <= 0;
            rg_sampled       <= 0;
            rg_previous_data <= 0;
        end
        else begin
            if(rg_phase == 1) begin
                if(w_data != w_accepted_data) begin
                    $display("ERROR width=%0d: falling launch expected=%h actual=%h", valueOf(width), w_accepted_data, w_data);
                    $finish(1);
                end
                rg_sample_data  <= w_accepted_data;
                rg_sample_valid <= w_accepted_valid;
                rg_sample_count <= w_accepted_count;
            end
            if(rg_phase != 0 && rg_phase != 1 && w_data != rg_previous_data) begin
                $display("ERROR width=%0d: data changed away from falling edge", valueOf(width));
                $finish(1);
            end
            if(rg_phase >= 1 && rg_phase <= 3 && w_pclk != 0) begin
                $display("ERROR width=%0d: clock did not fall", valueOf(width));
                $finish(1);
            end
            if(rg_phase >= 5 && w_pclk != pack(rg_sample_valid)) begin
                $display("ERROR width=%0d: missing or extra sampling-clock pulse", valueOf(width));
                $finish(1);
            end
            if(rg_phase == 5) begin
                if(w_data != rg_sample_data || rg_sample_count != rg_sampled + (rg_sample_valid ? 1 : 0)) begin
                    $display("ERROR width=%0d: data order or accepted-beat count mismatch", valueOf(width));
                    $finish(1);
                end
                if(w_pclk == 1) begin
                    rg_sampled       <= rg_sampled + 1;
                    rg_total_samples <= rg_total_samples + 1;
                end
                else rg_total_gaps <= rg_total_gaps + 1;
            end
            rg_previous_data <= w_data;

            //assert reset after an accepted beat, before its falling-edge launch
            if(!rg_restarted && w_cycle == fromInteger(cfg_reset_cycle) && rg_phase == 6) begin
                i_reset.assertReset;
                rg_restarted <= True;
            end
            if(rg_restarted && w_cycle == fromInteger(cfg_end_cycle) && rg_phase == 7) begin
                if(rg_sampled != w_accepted_count || rg_sample_valid || rg_total_samples < 20000 || rg_total_gaps < 100) begin
                    $display("ERROR width=%0d: drain or coverage failed", valueOf(width));
                    $finish(1);
                end
                $display("PASS width=%0d sampled=%0d gaps=%0d reset_recovery=1", valueOf(width), rg_total_samples, rg_total_gaps);
                rg_done <= True;
            end
        end
    endrule

    method done = rg_done;
endmodule

(* synthesize *)
module mkTbParlio(Empty);
    TbPhy_ifc#(1)   i_width_1   <- mkTbPhy;
    TbPhy_ifc#(8)   i_width_8   <- mkTbPhy;
    TbPhy_ifc#(16)  i_width_16  <- mkTbPhy;
    TbPhy_ifc#(32)  i_width_32  <- mkTbPhy;
    TbEspClock_ifc  i_esp       <- mkTbEspClock;
    TbParlioRx_ifc  i_rx_rise   <- mkTbParlioRx(Rising);
    TbParlioRx_ifc  i_rx_fall   <- mkTbParlioRx(Falling);
    Reg#(UInt#(32)) rg_watchdog <- mkReg(0);

    rule r_watchdog;
        rg_watchdog <= rg_watchdog + 1;
        if(rg_watchdog == 1500000) begin
            $display("ERROR: testbench timeout");
            $finish(1);
        end
    endrule

    rule r_finish (i_width_1.done && i_width_8.done && i_width_16.done && i_width_32.done && i_esp.done && i_rx_rise.done && i_rx_fall.done);
        $display("PASS: all lane widths, reset recovery, ESP32 clock sessions and the receiver at both sample edges");
        $finish(0);
    endrule
endmodule

endpackage
