package ParlioTx;

import Clocks      :: *;
import Connectable :: *;

import AxiStream       :: *;
import ParlioTransport :: *;

//who drives the PARLIO clock
typedef enum {
    FpgaClock,  //the FPGA forwards a clock that pulses only for valid lane words
    EspClock    //the ESP32 drives a free-running clock and every cycle carries a lane word
} ParlioClockSource deriving(Bits, Eq, FShow);

//PARLIO clock edge at which the technology adapter changes the data pins
typedef enum {
    Falling,
    Rising
} ParlioLaunchEdge deriving(Bits, Eq, FShow);

typedef struct {
    ParlioClockSource        clock_source;
    ParlioLaunchEdge         launch;
    ParlioCdc                cdc;
    Integer                  fifo_depth;    //Async transport only
    //beat sent when no payload is available, Invalid holds the last lane word
    //and only makes sense with FpgaClock, whose idle cycles carry no clock edge
    Maybe#(Bit#(beat_w))     idle_beat;
    //beat sent once after reset before any payload, lets the receiver find the
    //beat alignment of a session in-band
    Maybe#(Bit#(beat_w))     session_sync;
} ParlioTxCfg_t#(numeric type beat_w);

/*
 * Defaults per clock source. With a forwarded FPGA clock the data launches on
 * the falling edge and idle cycles are clock-gated, so nothing is sent. With
 * the ESP32 clock the rising launch leaves the full period for the clock-in to
 * data-out round trip, and idle cycles carry zero beats.
 */
function ParlioTxCfg_t#(beat_w) parlio_tx_cfg(ParlioClockSource source, ParlioCdc cdc) =
    ParlioTxCfg_t {
        clock_source: source,
        launch:       source == FpgaClock ? Falling : Rising,
        cdc:          cdc,
        fifo_depth:   16,
        idle_beat:    source == FpgaClock ? tagged Invalid : tagged Valid 0,
        session_sync: tagged Invalid
    };

//one registered word per PARLIO clock cycle, technology adapters only map it to pins
(* always_ready *)
interface ParlioTxLane_ifc#(numeric type lane_w);
    method Bit#(lane_w) data;
    method Bool         valid;
endinterface

interface ParlioTxCore_ifc#(numeric type beat_w, numeric type lane_w);
    (* prefix = "S_AXIS" *)
    interface AxiStreamSlave_ifc#(beat_w, 0, 0, 0) s_axis;
    interface ParlioTxLane_ifc#(lane_w)            lane;
    //idle beats since the first payload beat, saturating
    (* always_ready *)
    method UInt#(32) underflows;
endinterface

/*
 * Runs on the PARLIO clock. A beat, e.g. one 16-bit I/Q pair, is sent as
 * beat_w / lane_w consecutive lane words, least significant word first. Idle
 * fill and the session sync also occupy whole beats, so a stall never shifts
 * the beat alignment seen by the receiver. tready is high on beat boundaries.
 */
module mkParlioTxCore#(Maybe#(Bit#(beat_w)) idle_beat, Maybe#(Bit#(beat_w)) session_sync)(ParlioTxCore_ifc#(beat_w, lane_w))
    provisos(
        Mul#(lane_w, ratio, beat_w),
        Add#(lane_w, d__, beat_w)
    );
    Integer cfg_ratio = valueOf(ratio);
    if(cfg_ratio > 256) error("a beat may span at most 256 lane words");

    Wire#(Bool)           w_valid         <- mkDWire(False);
    Wire#(Bit#(beat_w))   w_data          <- mkDWire(0);
    Reg#(Bit#(lane_w))    rg_data         <- mkReg(truncate(fromMaybe(0, idle_beat)));
    Reg#(Bool)            rg_valid        <- mkReg(False);
    //lane words of the current beat still to send, and whether it is payload
    Reg#(Bit#(beat_w))    rg_rest         <- mkReg(0);
    Reg#(UInt#(8))        rg_left         <- mkReg(0);
    Reg#(Bool)            rg_beat_valid   <- mkReg(False);
    Reg#(Bool)            rg_sync_pending <- mkReg(isValid(session_sync));
    Reg#(Bool)            rg_started      <- mkReg(False);
    Reg#(UInt#(32))       rg_underflows   <- mkReg(0);

    Bool boundary = cfg_ratio == 1 || rg_left == 0;
    Bool accept   = boundary && !rg_sync_pending;

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_lane;
        if(!boundary) begin
            rg_data  <= truncate(rg_rest);
            rg_rest  <= rg_rest >> valueOf(lane_w);
            rg_left  <= rg_left - 1;
            rg_valid <= rg_beat_valid;
        end
        else begin
            //next beat: session sync, payload, idle fill, or none to hold the last word
            Bool                 payload = accept && w_valid;
            Maybe#(Bit#(beat_w)) beat    = idle_beat;
            if(rg_sync_pending) beat = session_sync;
            else if(payload)    beat = tagged Valid w_data;

            if(beat matches tagged Valid .b) begin
                rg_data <= truncate(b);
                rg_rest <= b >> valueOf(lane_w);
                rg_left <= fromInteger(cfg_ratio - 1);
            end
            rg_valid        <= payload;
            rg_beat_valid   <= payload;
            rg_sync_pending <= False;
            if(payload) rg_started <= True;
            if(accept && !payload && rg_started && rg_underflows != maxBound) rg_underflows <= rg_underflows + 1;
        end
    endrule

    interface AxiStreamSlave_ifc s_axis;
        method tready = accept;
        method Action ptvalid(Bool valid)                 = w_valid._write(valid);
        method Action ptdata(Bit#(beat_w) data)           = w_data._write(data);
        method Action ptkeep(Bit#(TDiv#(beat_w, 8)) keep) = noAction;
        method Action ptuser(Bit#(0) user)                = noAction;
        method Action ptid(Bit#(0) id)                    = noAction;
        method Action ptdest(Bit#(0) dest)                = noAction;
        method Action ptlast(Bool last)                   = noAction;
    endinterface

    interface ParlioTxLane_ifc lane;
        method data  = rg_data;
        method valid = rg_valid;
    endinterface

    method underflows = rg_underflows;
endmodule

interface ParlioTx_ifc#(numeric type beat_w, numeric type lane_w);
    //current clock
    (* prefix = "S_AXIS" *)
    interface AxiStreamSlave_ifc#(beat_w, 0, 0, 0) s_axis;
    //PARLIO clock
    interface ParlioTxLane_ifc#(lane_w)            lane;
    (* always_ready *)
    method UInt#(32) underflows;
endinterface

/*
 * Device-agnostic transmitter: the transport carries the stream from the
 * current clock into pclk, where the core splits beats into lane words. A
 * technology adapter turns the lane into pins and, for FpgaClock, a clock.
 */
module mkParlioTx#(ParlioTxCfg_t#(beat_w) cfg, Clock pclk, Reset pclk_rst)(ParlioTx_ifc#(beat_w, lane_w))
    provisos(
        Mul#(lane_w, ratio, beat_w),
        Add#(lane_w, d__, beat_w)
    );
    ParlioTransport_ifc#(beat_w)       i_transport <- mkParlioTransport(cfg.cdc, cfg.fifo_depth, pclk);
    ParlioTxCore_ifc#(beat_w, lane_w)  i_core      <- mkParlioTxCore(cfg.idle_beat, cfg.session_sync, clocked_by pclk, reset_by pclk_rst);
    mkConnection(i_transport.m_axis, i_core.s_axis, clocked_by pclk, reset_by pclk_rst);

    interface s_axis = i_transport.s_axis;
    interface lane   = i_core.lane;
    method underflows = i_core.underflows;
endmodule

endpackage
