package ParlioRxTop;

/*
 * Verilog wrapper around mkParlioRx with a fixed configuration taken from
 * preprocessor macros, which the Makefile sets:
 *
 *   LANE_WIDTH      PARLIO data lines
 *   BEAT_WIDTH      M_AXIS tdata width, a multiple of LANE_WIDTH
 *   SAMPLE_FALLING  sample the data pins on the falling PARLIO edge (otherwise the rising one)
 *   FIFO_DEPTH      async FIFO depth
 *   SYS_MHZ         ACLK frequency for the session timer
 *   SESSION_SYNC    beat in front of the payload of every session, hex digits from the Makefile
 *
 * The ESP32 drives the PARLIO clock. mkParlioRxClocking builds the receiver and
 * its resets and is shared with the technology tops. mkParlioRxTop takes the
 * bare lane, for technologies without an adapter.
 */

import Clocks :: *;

import Parlio :: *;

`ifndef LANE_WIDTH
`define LANE_WIDTH 8
`endif
`ifndef BEAT_WIDTH
`define BEAT_WIDTH 8
`endif
`ifndef FIFO_DEPTH
`define FIFO_DEPTH 16
`endif
`ifndef SYS_MHZ
`define SYS_MHZ 50
`endif
`ifndef SESSION_SYNC
`define SESSION_SYNC 'h51
`endif

typedef `LANE_WIDTH RxTopLaneWidth;
typedef `BEAT_WIDTH RxTopBeatWidth;

function ParlioRxCfg_t#(RxTopBeatWidth) rx_top_cfg;
    ParlioRxCfg_t#(RxTopBeatWidth) cfg = parlio_rx_cfg(`SESSION_SYNC);
    cfg.fifo_depth = `FIFO_DEPTH;
`ifdef SAMPLE_FALLING
    cfg.sample = Falling;
`endif
    return cfg;
endfunction

interface ParlioRxClocking_ifc;
    interface ParlioRx_ifc#(RxTopBeatWidth, RxTopLaneWidth) rx;
    //reset of the M_AXIS side, pulses at every session start
    interface Reset                                         rst_sink;
    //reset of the PARLIO clock domain
    interface Reset                                         rst_pclk;
    method Bool                                             session_stopped;
endinterface

/*
 * The current clock reads M_AXIS and must run without interruption, because
 * the session reset counts its cycles while pclk is stopped: a stop longer than
 * 40 us starts a new session after a 2 us reset. The PARLIO-domain reset
 * follows through a 2-stage synchronizer, so the receiver misses the first two
 * lane words after a restart. The sender's idle words before the session sync
 * cover them.
 */
module mkParlioRxClocking#(Clock pclk)(ParlioRxClocking_ifc);
    ClockStopReset_ifc i_session  <- mkClockStopReset(pclk, 40 * `SYS_MHZ, 2 * `SYS_MHZ);
    Reset              rst_parlio <- mkAsyncReset(2, i_session.rst, pclk);

    ParlioRx_ifc#(RxTopBeatWidth, RxTopLaneWidth) i_rx <- mkParlioRx(rx_top_cfg, pclk, rst_parlio, reset_by i_session.rst);

    interface rx       = i_rx;
    interface rst_sink = i_session.rst;
    interface rst_pclk = rst_parlio;
    method session_stopped = i_session.stopped;
endmodule

interface ParlioRxTop_ifc;
    //ACLK domain, tuser[0] marks the first beat of a session
    (* prefix = "M_AXIS" *)
    interface AxiStreamMaster_ifc#(RxTopBeatWidth, 1, 0, 0) m_axis;
    //PARLIO clock domain
    interface ParlioRxLane_ifc#(RxTopLaneWidth)             lane;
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
module mkParlioRxTop((* osc = "PCLK" *) Clock pclk, ParlioRxTop_ifc ifc);
    ParlioRxClocking_ifc i_rx <- mkParlioRxClocking(pclk);

    interface m_axis  = i_rx.rx.m_axis;
    interface lane    = i_rx.rx.lane;
    method overflows  = i_rx.rx.overflows;
    method locked     = i_rx.rx.locked;
    interface session = i_rx.rst_sink;
    method session_stopped = i_rx.session_stopped;
endmodule

endpackage
