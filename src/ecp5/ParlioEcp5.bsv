package ParlioEcp5;

import Clocks :: *;

import Parlio         :: *;
import Ecp5Primitives :: *;

interface ParlioDataPins_ifc#(numeric type lane_w);
    (* always_ready, result = "DATA" *)
    method Bit#(lane_w) data;
endinterface

interface ParlioPins_ifc#(numeric type lane_w);
    (* always_ready, result = "DATA" *)
    method Bit#(lane_w) data;
    (* always_ready, result = "CLK" *)
    method Bit#(1)      clk;
endinterface

/*
 * ECP5 pin adapters. All modules run on the PARLIO clock. Every transmitter
 * output bit leaves through an I/O-cell ODDRX1F with D0 = D1, so a pin holds its
 * value for a full clock period.
 */

//falling launch: the inverted-clock ODDR captures the lane word half a period after the lane register updates
module mkParlioEcp5DataFalling#(ParlioTxLane_ifc#(lane_w) lane)(ParlioDataPins_ifc#(lane_w));
    Clock                   clk_fall <- invertCurrentClock;
    Reset                   rst      <- exposeCurrentReset;
    Reset                   rst_fall <- mkAsyncReset(0, rst, clk_fall);
    ReadOnly#(Bit#(lane_w)) w_half   <- mkNullCrossingWire(clk_fall, lane.data);
    ODDRX1Fs_ifc#(lane_w)   i_data   <- mkODDRX1Fs(clocked_by clk_fall, reset_by rst_fall);

    rule r_launch;
        i_data.d(w_half, w_half);
    endrule

    method data = i_data.q;
endmodule

//rising launch: the ODDR captures the lane word at the next rising PARLIO edge
module mkParlioEcp5DataRising#(ParlioTxLane_ifc#(lane_w) lane)(ParlioDataPins_ifc#(lane_w));
    ODDRX1Fs_ifc#(lane_w) i_data <- mkODDRX1Fs;

    rule r_launch;
        i_data.d(lane.data, lane.data);
    endrule

    method data = i_data.q;
endmodule

module mkParlioEcp5Data#(ParlioLaunchEdge launch, ParlioTxLane_ifc#(lane_w) lane)(ParlioDataPins_ifc#(lane_w));
    ParlioDataPins_ifc#(lane_w) ifc;
    if(launch == Falling) ifc <- mkParlioEcp5DataFalling(lane);
    else                  ifc <- mkParlioEcp5DataRising(lane);
    return ifc;
endmodule

//forwarded clock: one high half-period per valid word, centered in the falling-launched data
module mkParlioEcp5ClockOut#(ParlioTxLane_ifc#(lane_w) lane)(ReadOnly#(Bit#(1)));
    ODDRX1F_ifc i_clock <- mkODDRX1F;

    rule r_forward;
        i_clock.d(pack(lane.valid), 0);
    endrule

    method _read = i_clock.q;
endmodule

//FpgaClock pins: falling-launched data plus the forwarded clock
module mkParlioEcp5Pins#(ParlioTxCfg_t#(beat_w) cfg, ParlioTxLane_ifc#(lane_w) lane)(ParlioPins_ifc#(lane_w));
    if(cfg.clock_source != FpgaClock) error("mkParlioEcp5Pins forwards a clock, use mkParlioEcp5Data for an ESP32 clock");
    if(cfg.launch != Falling)         error("a forwarded PARLIO clock samples on its rising edge, so launch must be Falling");

    ParlioDataPins_ifc#(lane_w) i_data  <- mkParlioEcp5Data(Falling, lane);
    ReadOnly#(Bit#(1))          i_clock <- mkParlioEcp5ClockOut(lane);

    method data = i_data.data;
    method clk  = i_clock;
endmodule

interface ParlioRxPins_ifc#(numeric type lane_w);
    (* always_ready, always_enabled, prefix = "" *)
    method Action pins((* port = "DATA" *) Bit#(lane_w) data);
endinterface

/*
 * Receiver pin adapter, runs on the PARLIO clock. Every input bit enters an
 * I/O-cell IDDRX1F, which samples it at both edges. The selected edge's sample
 * reaches the lane at the next rising edge, so all lines are sampled together.
 */
module mkParlioEcp5Lane#(ParlioSampleEdge sample, ParlioRxLane_ifc#(lane_w) lane)(ParlioRxPins_ifc#(lane_w));
    IDDRX1Fs_ifc#(lane_w) i_data <- mkIDDRX1Fs;

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_sample;
        lane.pdata(sample == Rising ? i_data.q0 : i_data.q1);
    endrule

    method Action pins(Bit#(lane_w) data) = i_data.d(data);
endmodule

endpackage
