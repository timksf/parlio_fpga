package ParlioTop;

/*
 * Verilog wrapper around mkParlioTx with a fixed configuration taken from
 * preprocessor macros, which the Makefile sets:
 *
 *   LANE_WIDTH      PARLIO data lines
 *   BEAT_WIDTH      S_AXIS tdata width, a multiple of LANE_WIDTH
 *   PCLK_ESP        the ESP32 drives the PARLIO clock (otherwise the FPGA does)
 *   CDC_ASYNC       S_AXIS runs on its own clock (otherwise on the PARLIO clock)
 *   LAUNCH_FALLING  ESP32 clock only, launch data on the falling edge
 *   FIFO_DEPTH      async FIFO depth
 *   SYS_MHZ         ESP32 clock only, ACLK frequency for the session timer
 *   SESSION_SYNC    optional beat sent once at the start of each session, hex digits from the Makefile
 *
 * mkParlioTxClocking builds the transmitter and its resets and is shared with
 * the technology tops. mkParlioTxTop exports the bare lane, for technologies
 * without an adapter.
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

typedef `LANE_WIDTH TopLaneWidth;
typedef `BEAT_WIDTH TopBeatWidth;

`ifdef PCLK_ESP
ParlioClockSource cfg_clock_source = EspClock;
`else
ParlioClockSource cfg_clock_source = FpgaClock;
`endif

`ifdef CDC_ASYNC
ParlioCdc cfg_cdc = Async;
`else
ParlioCdc cfg_cdc = Direct;
`endif

function ParlioTxCfg_t#(TopBeatWidth) top_cfg;
    ParlioTxCfg_t#(TopBeatWidth) cfg = parlio_tx_cfg(cfg_clock_source, cfg_cdc);
    cfg.fifo_depth = `FIFO_DEPTH;
`ifdef LAUNCH_FALLING
    cfg.launch = Falling;
`endif
`ifdef SESSION_SYNC
    cfg.session_sync = tagged Valid `SESSION_SYNC;
`endif
    return cfg;
endfunction

interface ParlioTxClocking_ifc;
    interface ParlioTx_ifc#(TopBeatWidth, TopLaneWidth) tx;
    //reset of the S_AXIS side, pulses at every session start with the ESP32 clock
    interface Reset                                     rst_source;
    //reset of the PARLIO clock domain
    interface Reset                                     rst_pclk;
    method Bool                                         session_stopped;
endinterface

/*
 * The current clock feeds S_AXIS. With the ESP32 clock it must run without
 * interruption, because the session reset counts its cycles while pclk is
 * stopped: a stop longer than 40 us starts a new session after a 2 us reset.
 * The PARLIO-domain reset follows the source reset through a 3-stage
 * synchronizer, except for the direct transport where both share one clock.
 */
module mkParlioTxClocking#(Clock pclk)(ParlioTxClocking_ifc);
    if(cfg_clock_source == EspClock && cfg_cdc == Direct)
        error("the ESP32 clock stops between sessions, so its source needs the async transport");

    Reset rst_src <- exposeCurrentReset;
    Bool  stopped = False;
    if(cfg_clock_source == EspClock) begin
        ClockStopReset_ifc i_session <- mkClockStopReset(pclk, 40 * `SYS_MHZ, 2 * `SYS_MHZ);
        rst_src = i_session.rst;
        stopped = i_session.stopped;
    end

    Reset rst_parlio = rst_src;
    if(cfg_cdc == Async) rst_parlio <- mkAsyncReset(3, rst_src, pclk);

    ParlioTx_ifc#(TopBeatWidth, TopLaneWidth) i_tx <- mkParlioTx(top_cfg, pclk, rst_parlio, reset_by rst_src);

    interface tx         = i_tx;
    interface rst_source = rst_src;
    interface rst_pclk   = rst_parlio;
    method session_stopped = stopped;
endmodule

interface ParlioTxTop_ifc;
    //ACLK domain
    (* prefix = "S_AXIS" *)
    interface AxiStreamSlave_ifc#(TopBeatWidth, 0, 0, 0) s_axis;
    //PARLIO clock domain
    interface ParlioTxLane_ifc#(TopLaneWidth)            lane;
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
module mkParlioTxTop((* osc = "PCLK" *) Clock pclk, ParlioTxTop_ifc ifc);
`else
(* synthesize, default_clock_osc = "ACLK", default_reset = "ARESETN" *)
module mkParlioTxTop(ParlioTxTop_ifc);
    Clock pclk <- exposeCurrentClock;
`endif
    ParlioTxClocking_ifc i_tx <- mkParlioTxClocking(pclk);

    method underflows = i_tx.tx.underflows;

    interface s_axis = i_tx.tx.s_axis;
    interface lane   = i_tx.tx.lane;
`ifdef PCLK_ESP
    method session_stopped = i_tx.session_stopped;
    
    interface session = i_tx.rst_source;
`endif
endmodule

endpackage
