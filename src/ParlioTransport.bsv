package ParlioTransport;

import Clocks :: *;

import AxiStream          :: *;
import AxiStreamAsyncFifo :: *;

//how the stream crosses between the PARLIO clock domain and the current clock
typedef enum {
    Direct,     //the other side already runs on the PARLIO clock, combinational pass-through
    Async       //dual-clock FIFO, any clock ratio
} ParlioCdc deriving(Bits, Eq, FShow);

interface ParlioTransport_ifc#(numeric type data_w);
    (* prefix = "S_AXIS" *)
    interface AxiStreamSlave_ifc#(data_w, 0, 0, 0)  s_axis;
    (* prefix = "M_AXIS" *)
    interface AxiStreamMaster_ifc#(data_w, 0, 0, 0) m_axis;
endinterface

/*
 * Carries a data-only stream from the current clock into pclk. Direct requires
 * the current clock to be pclk itself and adds no storage or latency. Async
 * uses a dual-clock FIFO of the given depth.
 */
module mkParlioTransport#(ParlioCdc cdc, Integer depth, Clock pclk)(ParlioTransport_ifc#(data_w));
    ParlioTransport_ifc#(data_w) ifc;
    if(cdc == Async) ifc <- mkParlioTransportAsync(depth, pclk);
    else             ifc <- mkParlioTransportDirect(pclk);
    return ifc;
endmodule

module mkParlioTransportAsync#(Integer depth, Clock pclk)(ParlioTransport_ifc#(data_w));
    if(depth < 2) error("the async PARLIO transport needs a FIFO depth of at least 2");
    Clock clk <- exposeCurrentClock;
    Reset rst <- exposeCurrentReset;
    AxiStreamAsyncFifo_ifc#(data_w, 0, 0, 0) i_fifo <- mkAxiStreamAsyncFifo(depth, clk, rst, pclk);

    interface s_axis = i_fifo.s_axis;
    interface m_axis = i_fifo.m_axis;
endmodule

module mkParlioTransportDirect#(Clock pclk)(ParlioTransport_ifc#(data_w));
    Clock clk <- exposeCurrentClock;
    if(!sameFamily(clk, pclk)) error("the direct PARLIO transport requires the source to run on the PARLIO clock");

    Wire#(Bool)         w_valid <- mkDWire(False);
    Wire#(Bit#(data_w)) w_data  <- mkDWire(0);
    Wire#(Bool)         w_last  <- mkDWire(False);
    Wire#(Bool)         w_ready <- mkDWire(False);

    interface AxiStreamSlave_ifc s_axis;
        method tready = w_ready;
        method Action ptvalid(Bool valid)                 = w_valid._write(valid);
        method Action ptdata(Bit#(data_w) data)           = w_data._write(data);
        method Action ptkeep(Bit#(TDiv#(data_w, 8)) keep) = noAction;
        method Action ptuser(Bit#(0) user)                = noAction;
        method Action ptid(Bit#(0) id)                    = noAction;
        method Action ptdest(Bit#(0) dest)                = noAction;
        method Action ptlast(Bool last)                   = w_last._write(last);
    endinterface

    interface AxiStreamMaster_ifc m_axis;
        method tvalid = w_valid;
        method Action ptready(Bool ready) = w_ready._write(ready);
        method tdata  = w_data;
        method tkeep  = '1;
        method tuser  = 0;
        method tid    = 0;
        method tdest  = 0;
        method tlast  = w_last;
    endinterface
endmodule

/*
 * The receive direction: carries a data-only stream from pclk into the current
 * clock. Async resets the FIFO from the PARLIO side with pclk_rst.
 */
module mkParlioTransportRx#(ParlioCdc cdc, Integer depth, Clock pclk, Reset pclk_rst)(ParlioTransport_ifc#(data_w));
    ParlioTransport_ifc#(data_w) ifc;
    if(cdc == Async) ifc <- mkParlioTransportRxAsync(depth, pclk, pclk_rst);
    else             ifc <- mkParlioTransportDirect(pclk);
    return ifc;
endmodule

module mkParlioTransportRxAsync#(Integer depth, Clock pclk, Reset pclk_rst)(ParlioTransport_ifc#(data_w));
    if(depth < 2) error("the async PARLIO transport needs a FIFO depth of at least 2");
    Clock clk <- exposeCurrentClock;
    AxiStreamAsyncFifo_ifc#(data_w, 0, 0, 0) i_fifo <- mkAxiStreamAsyncFifo(depth, pclk, pclk_rst, clk);

    interface s_axis = i_fifo.s_axis;
    interface m_axis = i_fifo.m_axis;
endmodule

endpackage
