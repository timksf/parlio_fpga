package ParlioEcp5Top;

/*
 * Pin-level Verilog top for ECP5, configured like mkParlioTxTop. DATA (and CLK
 * with the FPGA clock) leave through I/O-cell ODDRX1F registers and connect
 * straight to package pins. With the ESP32 clock, PCLK may come from a general
 * I/O pin, because a DCCA places it on the global clock network.
 */

import Clocks :: *;

import Parlio         :: *;
import ParlioTop      :: *;
import ParlioEcp5     :: *;
import Ecp5Primitives :: *;

interface ParlioEcp5Top_ifc;
    //ACLK domain
    (* prefix = "S_AXIS" *)
    interface AxiStreamSlave_ifc#(TopBeatWidth, 0, 0, 0) s_axis;
    //package pins
    (* always_ready, result = "DATA" *)
    method Bit#(TopLaneWidth)                            data;
`ifndef PCLK_ESP
    (* always_ready, result = "CLK" *)
    method Bit#(1)                                       clk;
`endif
    //PARLIO clock domain, not synchronized to ACLK
    (* always_ready *)
    method UInt#(32)                                     underflows;
`ifdef PCLK_ESP
    //ACLK domain, asserted for 2 us at every session start, resets the S_AXIS side
    interface Reset                                      session;
    (* always_ready *)
    method Bool                                          session_stopped;
`endif
endinterface

`ifdef CDC_ASYNC
(* synthesize, default_clock_osc = "ACLK", default_reset = "ARESETN" *)
module mkParlioEcp5Top((* osc = "PCLK" *) Clock pclk_pin, ParlioEcp5Top_ifc ifc);
`ifdef PCLK_ESP
    Clock pclk <- mkDCCAClock(pclk_pin);
`else
    Clock pclk = pclk_pin;
`endif
`else
(* synthesize, default_clock_osc = "ACLK", default_reset = "ARESETN" *)
module mkParlioEcp5Top(ParlioEcp5Top_ifc);
    Clock pclk <- exposeCurrentClock;
`endif
    Clock aclk <- exposeCurrentClock;

    ParlioTxClocking_ifc i_tx <- mkParlioTxClocking(pclk);

    //the pins are physical outputs, so crossing them to ACLK only names a clock for the ports
`ifdef PCLK_ESP
    ParlioDataPins_ifc#(TopLaneWidth) i_pins     <- mkParlioEcp5Data(top_cfg.launch, i_tx.tx.lane, clocked_by pclk, reset_by i_tx.rst_pclk);
`else
    ParlioPins_ifc#(TopLaneWidth)     i_pins     <- mkParlioEcp5Pins(top_cfg, i_tx.tx.lane, clocked_by pclk, reset_by i_tx.rst_pclk);
    ReadOnly#(Bit#(1))                w_clk_pin  <- mkNullCrossingWire(aclk, i_pins.clk);
`endif
    ReadOnly#(Bit#(TopLaneWidth))     w_data_pin <- mkNullCrossingWire(aclk, i_pins.data);
    ReadOnly#(UInt#(32))              w_under    <- mkNullCrossingWire(aclk, i_tx.tx.underflows);

    interface s_axis = i_tx.tx.s_axis;
    method data = w_data_pin;
`ifndef PCLK_ESP
    method clk  = w_clk_pin;
`endif
    method underflows = w_under;
`ifdef PCLK_ESP
    interface session = i_tx.rst_source;
    method session_stopped = i_tx.session_stopped;
`endif
endmodule

endpackage
