package ParlioRx;

import Clocks      :: *;
import Connectable :: *;

import AxiStream       :: *;
import ParlioTransport :: *;
import ParlioTx        :: *;

//PARLIO clock edge at which the technology adapter samples the data pins
typedef ParlioLaunchEdge ParlioSampleEdge;

typedef struct {
    ParlioSampleEdge         sample;
    ParlioCdc                cdc;
    Integer                  fifo_depth;    //Async transport only
    //beat the sender puts in front of the payload of every session. The receiver
    //hunts for it after each reset, and the lane word after it starts the first beat
    Bit#(beat_w)             session_sync;
} ParlioRxCfg_t#(numeric type beat_w);

/*
 * Defaults for an ESP32 PARLIO TX that drives the clock: it launches data on the
 * falling edge for a rising-edge sampler, the clock stops between sessions, so
 * the stream crosses into the current clock through the async transport.
 */
function ParlioRxCfg_t#(beat_w) parlio_rx_cfg(Bit#(beat_w) session_sync) =
    ParlioRxCfg_t {
        sample:       Rising,
        cdc:          Async,
        fifo_depth:   16,
        session_sync: session_sync
    };

//the lane word sampled in every PARLIO clock cycle, technology adapters only fill it from pins
(* always_ready, always_enabled *)
interface ParlioRxLane_ifc#(numeric type lane_w);
    (* prefix = "" *) method Action pdata((* port = "data" *) Bit#(lane_w) data);
endinterface

interface ParlioRxCore_ifc#(numeric type beat_w, numeric type lane_w);
    interface ParlioRxLane_ifc#(lane_w)               lane;
    //tuser[0] marks the first beat of a session
    (* prefix = "M_AXIS" *)
    interface AxiStreamMaster_ifc#(beat_w, 1, 0, 0)   m_axis;
    //completed beats that found the output full, saturating
    (* always_ready *)
    method UInt#(32) overflows;
    //the session sync was found, every lane word since carries payload
    (* always_ready *)
    method Bool      locked;
endinterface

/*
 * Runs on the PARLIO clock, the mirror of mkParlioTxCore. After reset it compares
 * the last beat_w / lane_w lane words with the session sync in every cycle. Once
 * they match, every following lane word is payload and each beat_w / lane_w of
 * them form a beat, least significant word first. The sender cannot be held off,
 * so a beat that finds the one-beat output register still full is dropped and
 * counted. tuser marks the first beat delivered in a session.
 */
module mkParlioRxCore#(Bit#(beat_w) session_sync)(ParlioRxCore_ifc#(beat_w, lane_w))
    provisos(
        Mul#(lane_w, ratio, beat_w),
        Add#(lane_w, d__, beat_w)
    );
    Integer cfg_ratio = valueOf(ratio);
    if(cfg_ratio > 256) error("a beat may span at most 256 lane words");

    Wire#(Bit#(lane_w))   w_word       <- mkDWire(0);
    Wire#(Bool)           w_ready      <- mkDWire(False);
    //the last ratio lane words, the newest in the most significant word
    Reg#(Bit#(beat_w))    rg_window    <- mkReg(0);
    Reg#(Bool)            rg_locked    <- mkReg(False);
    Reg#(UInt#(8))        rg_count     <- mkReg(0);
    Reg#(Bool)            rg_first     <- mkReg(True);
    Reg#(Bool)            rg_out_valid <- mkReg(False);
    Reg#(Bit#(beat_w))    rg_out_data  <- mkReg(0);
    Reg#(Bool)            rg_out_first <- mkReg(False);
    Reg#(UInt#(32))       rg_overflows <- mkReg(0);

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_word;
        Bit#(beat_w) window   = cfg_ratio == 1 ? zeroExtend(w_word) : (zeroExtend(w_word) << (valueOf(beat_w) - valueOf(lane_w))) | (rg_window >> valueOf(lane_w));
        Bool         complete = rg_locked && rg_count == fromInteger(cfg_ratio - 1);
        Bool         taken    = rg_out_valid && w_ready;
        rg_window <= window;

        if(!rg_locked) begin
            if(window == session_sync) rg_locked <= True;
        end
        else rg_count <= complete ? 0 : rg_count + 1;

        if(complete && rg_out_valid && !taken) begin
            if(rg_overflows != maxBound) rg_overflows <= rg_overflows + 1;
        end
        else if(complete) begin
            rg_out_valid <= True;
            rg_out_data  <= window;
            rg_out_first <= rg_first;
            rg_first     <= False;
        end
        else if(taken) rg_out_valid <= False;
    endrule

    interface ParlioRxLane_ifc lane;
        method Action pdata(Bit#(lane_w) data) = w_word._write(data);
    endinterface

    interface AxiStreamMaster_ifc m_axis;
        method tvalid = rg_out_valid;
        method Action ptready(Bool ready) = w_ready._write(ready);
        method tdata  = rg_out_data;
        method tkeep  = '1;
        method tuser  = pack(rg_out_first);
        method tid    = 0;
        method tdest  = 0;
        method tlast  = False;
    endinterface

    method overflows = rg_overflows;
    method locked    = rg_locked;
endmodule

interface ParlioRx_ifc#(numeric type beat_w, numeric type lane_w);
    //PARLIO clock
    interface ParlioRxLane_ifc#(lane_w)               lane;
    //current clock, tuser[0] marks the first beat of a session
    (* prefix = "M_AXIS" *)
    interface AxiStreamMaster_ifc#(beat_w, 1, 0, 0)   m_axis;
    //PARLIO clock
    (* always_ready *)
    method UInt#(32) overflows;
    (* always_ready *)
    method Bool      locked;
endinterface

/*
 * Device-agnostic receiver, the mirror of mkParlioTx: a technology adapter
 * samples the pins into the lane, the core on pclk finds the session sync and
 * builds beats, and the transport carries them into the current clock. The
 * first-beat flag travels as the top bit of the transport word.
 */
module mkParlioRx#(ParlioRxCfg_t#(beat_w) cfg, Clock pclk, Reset pclk_rst)(ParlioRx_ifc#(beat_w, lane_w))
    provisos(
        Mul#(lane_w, ratio, beat_w),
        Add#(lane_w, d__, beat_w),
        NumAlias#(TAdd#(beat_w, 1), word_w)
    );
    ParlioRxCore_ifc#(beat_w, lane_w)  i_core      <- mkParlioRxCore(cfg.session_sync, clocked_by pclk, reset_by pclk_rst);
    ParlioTransport_ifc#(word_w)       i_transport <- mkParlioTransportRx(cfg.cdc, cfg.fifo_depth, pclk, pclk_rst);

    rule r_forward;
        i_transport.s_axis.ptvalid(i_core.m_axis.tvalid);
        i_transport.s_axis.ptdata({i_core.m_axis.tuser, i_core.m_axis.tdata});
        i_transport.s_axis.ptkeep('1);
        i_transport.s_axis.ptuser(0);
        i_transport.s_axis.ptid(0);
        i_transport.s_axis.ptdest(0);
        i_transport.s_axis.ptlast(False);
    endrule

    rule r_ready;
        i_core.m_axis.ptready(i_transport.s_axis.tready);
    endrule

    Bit#(word_w) word = i_transport.m_axis.tdata;

    interface lane = i_core.lane;

    interface AxiStreamMaster_ifc m_axis;
        method tvalid = i_transport.m_axis.tvalid;
        method Action ptready(Bool ready) = i_transport.m_axis.ptready(ready);
        method tdata  = truncate(word);
        method tkeep  = '1;
        method tuser  = word[valueOf(beat_w)];
        method tid    = 0;
        method tdest  = 0;
        method tlast  = False;
    endinterface

    method overflows = i_core.overflows;
    method locked    = i_core.locked;
endmodule

endpackage
