package ColorlightI5Rx;

/*
 * Receiver example for a Colorlight i5: an ESP32 PARLIO TX drives PCLK and 8
 * data lines and sends, in every session, idle zeros, the session sync 0x5051
 * (bytes 51 50), the 16-bit Galois LFSR byte sequence of the transmitter example
 * from state 1 and a few pad bytes (firmware-fpga-rx in the esp32_test project).
 * The FPGA checks the beats and, when the ESP32 stops its clock, prints one line
 * per session on the UART (115200 8N1, hex fields):
 *
 *   S <session> B <beats> E <beat errors> F <first bad beat or FFFFFFFF> O <overflows>
 *
 * The LED blinks while beats arrive and stays on after a bad beat until the next
 * session. Configuration macros from the Makefile:
 *
 *   SAMPLE_FALLING  sample the data lines on the falling PCLK edge
 *   RATE_MHZ        PCLK constraint only
 */

import Clocks      :: *;
import Vector      :: *;
import BuildVector :: *;

import Parlio         :: *;
import ParlioEcp5     :: *;
import Ecp5Primitives :: *;
import ColorlightI5   :: *;

Integer cfg_rx_sys_mhz = 50;
Integer cfg_baud       = 115200;

typedef 52 ReportLength;

(* always_ready *)
interface UartTx_ifc;
    method Action  put(Bit#(8) data);
    method Bool    idle;
    method Bit#(1) line;
endinterface

//8N1 transmitter, one bit every divider cycles. put only passes the byte to the shift rule, so a caller that runs every cycle never blocks it
module mkUartTx#(Integer divider)(UartTx_ifc);
    Reg#(Bit#(10))  rg_shift <- mkReg('1);
    Reg#(UInt#(4))  rg_bits  <- mkReg(0);
    Reg#(UInt#(16)) rg_count <- mkReg(0);
    RWire#(Bit#(8)) w_load   <- mkRWire;

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_shift;
        if(w_load.wget matches tagged Valid .data) begin
            rg_shift <= {1'b1, data, 1'b0};
            rg_bits  <= 10;
            rg_count <= 0;
        end
        else if(rg_bits != 0) begin
            if(rg_count == fromInteger(divider - 1)) begin
                rg_count <= 0;
                rg_shift <= {1'b1, rg_shift[9:1]};
                rg_bits  <= rg_bits - 1;
            end
            else rg_count <= rg_count + 1;
        end
    endrule

    method Action put(Bit#(8) data) if(rg_bits == 0);
        w_load.wset(data);
    endmethod

    method idle = rg_bits == 0;
    method line = rg_shift[0];
endmodule

function Bit#(8) hex_digit(Bit#(4) n) = n < 10 ? 48 + zeroExtend(n) : 55 + zeroExtend(n);

function Vector#(n, Bit#(8)) hex(Bit#(TMul#(n, 4)) v);
    Vector#(n, Bit#(4)) nibbles = reverse(unpack(v));
    return map(hex_digit, nibbles);
endfunction

//"S ssss B bbbbbbbb E eeeeeeee F ffffffff O oooooooo" and CR LF, as ASCII codes
function Vector#(ReportLength, Bit#(8)) report_line(UInt#(16) session, UInt#(32) beats, UInt#(32) errors, UInt#(32) first, UInt#(32) overflows);
    Vector#(4, Bit#(8)) s = hex(pack(session));
    Vector#(8, Bit#(8)) b = hex(pack(beats));
    Vector#(8, Bit#(8)) e = hex(pack(errors));
    Vector#(8, Bit#(8)) f = hex(pack(first));
    Vector#(8, Bit#(8)) o = hex(pack(overflows));
    return vec(83, 32,     s[0], s[1], s[2], s[3],
               32, 66, 32, b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
               32, 69, 32, e[0], e[1], e[2], e[3], e[4], e[5], e[6], e[7],
               32, 70, 32, f[0], f[1], f[2], f[3], f[4], f[5], f[6], f[7],
               32, 79, 32, o[0], o[1], o[2], o[3], o[4], o[5], o[6], o[7],
               13, 10);
endfunction

interface ColorlightI5Rx_ifc;
    (* always_ready, always_enabled, prefix = "" *)
    method Action  pins((* port = "DATA" *) Bit#(8) data);
    (* always_ready, result = "UART_TX" *)
    method Bit#(1) uart_tx;
    (* always_ready, result = "LED" *)
    method Bit#(1) led;
endinterface

(* synthesize, default_clock_osc = "CLK_25", no_default_reset *)
module mkColorlightI5Rx((* osc = "PCLK" *) Clock pclk, ColorlightI5Rx_ifc ifc);
    Clock              clk_25     <- exposeCurrentClock;
    SysClock_ifc       i_sys      <- mkSysClock(cfg_rx_sys_mhz);
    Clock              clk_parlio <- mkDCCAClock(pclk);
    ClockStopReset_ifc i_session  <- mkClockStopReset(clk_parlio, 40 * cfg_rx_sys_mhz, 2 * cfg_rx_sys_mhz, clocked_by i_sys.clk, reset_by i_sys.rst);
    Reset              rst_parlio <- mkAsyncReset(2, i_session.rst, clk_parlio);

    ParlioRxCfg_t#(16) cfg = parlio_rx_cfg('h5051);
`ifdef SAMPLE_FALLING
    cfg.sample = Falling;
`endif
    ParlioRx_ifc#(16, 8)  i_rx   <- mkParlioRx(cfg, clk_parlio, rst_parlio, clocked_by i_sys.clk, reset_by i_session.rst);
    ParlioRxPins_ifc#(8)  i_pins <- mkParlioEcp5Lane(cfg.sample, i_rx.lane, clocked_by clk_parlio, reset_by rst_parlio);
    //read while the session runs, before its reset clears the counter, a torn read only garbles the report
    ReadOnly#(UInt#(32))  w_over <- mkNullCrossingWire(i_sys.clk, i_rx.overflows);

    //checker and report on the system clock, reset at power-up only
    UartTx_ifc                            i_uart       <- mkUartTx(cfg_rx_sys_mhz * 1000000 / cfg_baud, clocked_by i_sys.clk, reset_by i_sys.rst);
    Reg#(Bit#(16))                        rg_state     <- mkReg(1,        clocked_by i_sys.clk, reset_by i_sys.rst);
    Reg#(UInt#(32))                       rg_beats     <- mkReg(0,        clocked_by i_sys.clk, reset_by i_sys.rst);
    Reg#(UInt#(32))                       rg_errors    <- mkReg(0,        clocked_by i_sys.clk, reset_by i_sys.rst);
    Reg#(UInt#(32))                       rg_first_bad <- mkReg(maxBound, clocked_by i_sys.clk, reset_by i_sys.rst);
    Reg#(UInt#(32))                       rg_over      <- mkReg(0,        clocked_by i_sys.clk, reset_by i_sys.rst);
    Reg#(UInt#(16))                       rg_session   <- mkReg(0,        clocked_by i_sys.clk, reset_by i_sys.rst);
    Reg#(Bool)                            rg_stopped   <- mkReg(True,     clocked_by i_sys.clk, reset_by i_sys.rst);
    Reg#(Vector#(ReportLength, Bit#(8)))  rg_report    <- mkReg(replicate(0), clocked_by i_sys.clk, reset_by i_sys.rst);
    Reg#(UInt#(6))                        rg_char      <- mkReg(0,        clocked_by i_sys.clk, reset_by i_sys.rst);

    //a beat is two LFSR steps, the first byte in the low half, and every session restarts the sequence from state 1.
    //A session end latches the report, which then leaves on the UART one character at a time
    rule r_check;
        i_rx.m_axis.ptready(True);
        Bool session_end = !rg_stopped && i_session.stopped;
        rg_stopped <= i_session.stopped;
        if(!i_session.stopped) rg_over <= w_over;

        if(session_end) begin
            rg_report    <= report_line(rg_session, rg_beats, rg_errors, rg_first_bad, rg_over);
            rg_char      <= fromInteger(valueOf(ReportLength));
            rg_session   <= rg_session + 1;
            rg_beats     <= 0;
            rg_errors    <= 0;
            rg_first_bad <= maxBound;
        end
        else begin
            if(rg_char != 0 && i_uart.idle) begin
                i_uart.put(rg_report[fromInteger(valueOf(ReportLength)) - rg_char]);
                rg_char <= rg_char - 1;
            end
            if(i_rx.m_axis.tvalid) begin
                Bit#(16) state  = i_rx.m_axis.tuser == 1 ? 1 : rg_state;
                Bit#(16) second = lfsr_next(state);
                Bit#(16) beat   = {second[7:0], state[7:0]};
                rg_state <= lfsr_next(second);
                rg_beats <= rg_beats + 1;
                if(i_rx.m_axis.tdata != beat) begin
                    rg_errors <= rg_errors + 1;
                    if(rg_first_bad == maxBound) rg_first_bad <= rg_beats;
                end
            end
        end
    endrule

    ReadOnly#(Bit#(1)) w_uart <- mkNullCrossingWire(clk_25, i_uart.line);
    //active low, on after a bad beat, otherwise toggles every 2^22 beats
    ReadOnly#(Bit#(1)) w_led  <- mkNullCrossingWire(clk_25, ~((rg_errors != 0 ? 1 : 0) | pack(rg_beats)[22]));

    method Action pins(Bit#(8) data) = i_pins.pins(data);
    method uart_tx = w_uart;
    method led     = w_led;
endmodule

endpackage
