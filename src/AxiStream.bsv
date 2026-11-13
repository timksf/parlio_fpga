package AxiStream;

import Connectable :: *;
import FIFOF       :: *;
import GetPut      :: *;

typedef struct {
    Bit#(data_w)           data;
    Bit#(TDiv#(data_w, 8)) keep;
    Bit#(user_w)           user;
    Bit#(id_w)             id;
    Bit#(dest_w)           dest;
    Bool                   last;
} AxiStreamPayload_t#(
    numeric type data_w,
    numeric type user_w,
    numeric type id_w,
    numeric type dest_w
) deriving(Bits, Eq, FShow);

/*
 * Fabric input port. The signal methods are unguarded so the generated RTL
 * presents a conventional AXI4-Stream slave with tvalid, tdata, ... and tready.
 */
(* always_ready, always_enabled *)
interface AxiStreamSlave_ifc#(
    numeric type data_w,
    numeric type user_w,
    numeric type id_w,
    numeric type dest_w
);
    method Bool tready;
    (* prefix = "" *) method Action ptvalid((* port = "tvalid" *) Bool valid);
    (* prefix = "" *) method Action ptdata( (* port = "tdata"  *) Bit#(data_w) data);
    (* prefix = "" *) method Action ptkeep( (* port = "tkeep"  *) Bit#(TDiv#(data_w, 8)) keep);
    (* prefix = "" *) method Action ptuser( (* port = "tuser"  *) Bit#(user_w) user);
    (* prefix = "" *) method Action ptid(   (* port = "tid"    *) Bit#(id_w) id);
    (* prefix = "" *) method Action ptdest( (* port = "tdest"  *) Bit#(dest_w) dest);
    (* prefix = "" *) method Action ptlast( (* port = "tlast"  *) Bool last);
endinterface

/*
 * Fabric output port, the counterpart of AxiStreamSlave_ifc.
 */
(* always_ready, always_enabled *)
interface AxiStreamMaster_ifc#(
    numeric type data_w,
    numeric type user_w,
    numeric type id_w,
    numeric type dest_w
);
    method Bool tvalid;
    (* prefix = "" *) method Action ptready((* port = "tready" *) Bool ready);
    method Bit#(data_w)           tdata;
    method Bit#(TDiv#(data_w, 8)) tkeep;
    method Bit#(user_w)           tuser;
    method Bit#(id_w)             tid;
    method Bit#(dest_w)           tdest;
    method Bool                   tlast;
endinterface

instance Connectable#(
    AxiStreamMaster_ifc#(data_w, user_w, id_w, dest_w),
    AxiStreamSlave_ifc#(data_w, user_w, id_w, dest_w)
);
    module mkConnection#(
            AxiStreamMaster_ifc#(data_w, user_w, id_w, dest_w) master,
            AxiStreamSlave_ifc#(data_w, user_w, id_w, dest_w) slave
        )(Empty);

        rule r_forward;
            slave.ptvalid(master.tvalid);
            slave.ptdata(master.tdata);
            slave.ptkeep(master.tkeep);
            slave.ptuser(master.tuser);
            slave.ptid(master.tid);
            slave.ptdest(master.tdest);
            slave.ptlast(master.tlast);
        endrule

        rule r_ready;
            master.ptready(slave.tready);
        endrule
    endmodule
endinstance

instance Connectable#(
    AxiStreamSlave_ifc#(data_w, user_w, id_w, dest_w),
    AxiStreamMaster_ifc#(data_w, user_w, id_w, dest_w)
);
    module mkConnection#(
            AxiStreamSlave_ifc#(data_w, user_w, id_w, dest_w) slave,
            AxiStreamMaster_ifc#(data_w, user_w, id_w, dest_w) master
        )(Empty);

        mkConnection(master, slave);
    endmodule
endinstance

//drives every signal of a data-only slave port, call it from exactly one rule per cycle
function Action axis_drive(AxiStreamSlave_ifc#(data_w, 0, 0, 0) port, Bit#(data_w) data, Bool valid) =
    action
        port.ptvalid(valid);
        port.ptdata(data);
        port.ptkeep('1);
        port.ptuser(0);
        port.ptid(0);
        port.ptdest(0);
        port.ptlast(False);
    endaction;

//presents a Get source as a data-only AXI4-Stream master without bubbles
module mkAxiStreamFromGet#(Get#(Bit#(data_w)) source)(AxiStreamMaster_ifc#(data_w, 0, 0, 0));
    FIFOF#(Bit#(data_w)) f_data  <- mkUGFIFOF;
    Wire#(Bool)          w_ready <- mkDWire(False);

    rule r_fill (f_data.notFull);
        let data <- source.get;
        f_data.enq(data);
    endrule

    rule r_deq (f_data.notEmpty && w_ready);
        f_data.deq;
    endrule

    method tvalid = f_data.notEmpty;
    method Action ptready(Bool ready) = w_ready._write(ready);
    method tdata  = f_data.first;
    method tkeep  = '1;
    method tuser  = 0;
    method tid    = 0;
    method tdest  = 0;
    method tlast  = False;
endmodule

endpackage
