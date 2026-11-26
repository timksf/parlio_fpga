package ParlioEcp5RxTop;

/*
 * Pin-level Verilog receiver top for ECP5, configured like mkParlioRxTop. DATA
 * enters through I/O-cell IDDRX1F registers straight from package pins. PCLK
 * may come from a general I/O pin, because a DCCA places it on the global clock
 * network.
 */

import Clocks :: *;

import Parlio         :: *;
import ParlioRxTop    :: *;
import ParlioEcp5     :: *;
import Ecp5Primitives :: *;

interface ParlioEcp5RxTop_ifc;
    //ACLK domain, tuser[0] marks the first beat of a session
    (* prefix = "M_AXIS" *)
    interface AxiStreamMaster_ifc#(RxTopBeatWidth, 1, 0, 0) m_axis;
    //package pins, PARLIO clock domain
    (* always_ready, always_enabled, prefix = "" *)
    method Action                                           pins((* port = "DATA" *) Bit#(RxTopLaneWidth) data);
    //PARLIO clock domain, not synchronized to ACLK
    (* always_ready *)
    method UInt#(32)                                        overflows;
    (* always_ready *)
    method Bool                                             locked;
    //ACLK domain, asserted for 2 us at every session start, resets the M_AXIS side
    interface Reset                                         session;
    (* always_ready *)
    method Bool                                             session_stopped;
endinterface

(* synthesize, default_clock_osc = "ACLK", default_reset = "ARESETN" *)
module mkParlioEcp5RxTop((* osc = "PCLK" *) Clock pclk_pin, ParlioEcp5RxTop_ifc ifc);
    Clock pclk <- mkDCCAClock(pclk_pin);
    Clock aclk <- exposeCurrentClock;

    ParlioRxClocking_ifc               i_rx       <- mkParlioRxClocking(pclk);
    ParlioRxPins_ifc#(RxTopLaneWidth)  i_pins     <- mkParlioEcp5Lane(rx_top_cfg.sample, i_rx.rx.lane, clocked_by pclk, reset_by i_rx.rst_pclk);
    //status for software that tolerates a torn read, crossing only names a clock for the ports
    ReadOnly#(UInt#(32))               w_over     <- mkNullCrossingWire(aclk, i_rx.rx.overflows);
    ReadOnly#(Bool)                    w_locked   <- mkNullCrossingWire(aclk, i_rx.rx.locked);

    interface m_axis  = i_rx.rx.m_axis;
    method Action pins(Bit#(RxTopLaneWidth) data) = i_pins.pins(data);
    method overflows  = w_over;
    method locked     = w_locked;
    interface session = i_rx.rst_sink;
    method session_stopped = i_rx.session_stopped;
endmodule

endpackage
