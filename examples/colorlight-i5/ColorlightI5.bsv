package ColorlightI5;

/*
 * Example bitstream for a Colorlight i5 (ECP5-25F, 25 MHz oscillator on P3)
 * that streams a 16-bit Galois LFSR byte sequence over 8 PARLIO lines. It also
 * shows how a Bluespec design instantiates the transmitter. Configuration
 * macros from the Makefile:
 *
 *   PCLK_ESP        builds mkColorlightI5EspClock, where the ESP32 drives PCLK,
 *                   instead of mkColorlightI5FpgaClock
 *   CDC_ASYNC       the source runs on the system clock, not on the PARLIO clock
 *   LAUNCH_FALLING  ESP32 clock only
 *   RATE_MHZ        forwarded clock rate (FPGA clock) or PCLK constraint (ESP32 clock)
 */

import Clocks      :: *;
import Connectable :: *;
import GetPut      :: *;

import Parlio         :: *;
import ParlioEcp5     :: *;
import Ecp5Primitives :: *;

`ifndef RATE_MHZ
`define RATE_MHZ 10
`endif

`ifdef CDC_ASYNC
ParlioCdc cfg_cdc = Async;
`else
ParlioCdc cfg_cdc = Direct;
`endif

//the clock divider needs 240 MHz for 30 and 40 MHz, the ESP32-clock source runs at 50 MHz
Integer cfg_fpga_sys_mhz = `RATE_MHZ >= 30 ? 240 : 120;
Integer cfg_esp_sys_mhz  = 50;

//25 MHz in, 600 MHz VCO (50, 120) or 480 MHz VCO (240), dividers from ecppll
function EHXPLLLCfg_t sys_pll_cfg(Integer mhz);
    if(mhz != 50 && mhz != 120 && mhz != 240) return error("the system clock must be 50, 120 or 240 MHz");
    else return EHXPLLLCfg_t {
        clki_div:     mhz == 50 ? 1 : 5,
        clkfb_div:    mhz == 50 ? 2 : (mhz == 120 ? 24 : 48),
        clkop_div:    mhz == 50 ? 12 : (mhz == 120 ? 5 : 2),
        clkop_cphase: mhz == 50 ? 5 : (mhz == 120 ? 2 : 0)
    };
endfunction

interface SysClock_ifc;
    interface Clock clk;
    interface Reset rst;
endinterface

module mkSysClock#(Integer mhz)(SysClock_ifc);
    EHXPLLL_ifc i_pll   <- mkEHXPLLL(sys_pll_cfg(mhz));
    Reset       rst_pll <- mkAsyncReset(3, i_pll.lock_n, i_pll.clkop);

    interface clk = i_pll.clkop;
    interface rst = rst_pll;
endmodule

//x^16 + x^14 + x^13 + x^11 + 1, one byte per step
function Bit#(16) lfsr_next(Bit#(16) state) = (state >> 1) ^ (state[0] == 1 ? 16'hb400 : 0);

module mkLfsrSource(Get#(Bit#(8)));
    Reg#(Bit#(16)) rg_state <- mkReg(1);

    method ActionValue#(Bit#(8)) get;
        rg_state <= lfsr_next(rg_state);
        return truncate(rg_state);
    endmethod
endmodule

//LFSR source on the current clock feeding a transmitter towards pclk
module mkLfsrTx#(ParlioTxCfg_t#(8) cfg, Clock pclk, Reset pclk_rst)(ParlioTx_ifc#(8, 8));
    Get#(Bit#(8))                     i_source <- mkLfsrSource;
    AxiStreamMaster_ifc#(8, 0, 0, 0)  i_stream <- mkAxiStreamFromGet(i_source);
    ParlioTx_ifc#(8, 8)               i_tx     <- mkParlioTx(cfg, pclk, pclk_rst);
    mkConnection(i_stream, i_tx.s_axis);
    return i_tx;
endmodule

interface FpgaClockPins_ifc;
    (* always_ready, result = "DATA" *)
    method Bit#(8) data;
    (* always_ready, result = "CLK" *)
    method Bit#(1) clk;
endinterface

interface EspClockPins_ifc;
    (* always_ready, result = "DATA" *)
    method Bit#(8) data;
endinterface

`ifndef PCLK_ESP
/*
 * The FPGA forwards the PARLIO clock on CLK, divided from the system PLL. With
 * the direct transport the source runs on the PARLIO clock itself.
 */
(* synthesize, default_clock_osc = "CLK_25", no_default_reset *)
module mkColorlightI5FpgaClock(FpgaClockPins_ifc);
    Clock clk_25 <- exposeCurrentClock;

    SysClock_ifc     i_sys      <- mkSysClock(cfg_fpga_sys_mhz);
    ClockDividerIfc  i_div      <- mkClockDivider(cfg_fpga_sys_mhz / `RATE_MHZ, clocked_by i_sys.clk, reset_by i_sys.rst);
    Clock            clk_parlio =  i_div.slowClock;
    Reset            rst_parlio <- mkAsyncReset(3, i_sys.rst, clk_parlio);

    ParlioTxCfg_t#(8) cfg = parlio_tx_cfg(FpgaClock, cfg_cdc);
    ParlioTx_ifc#(8, 8) i_tx;
    if(cfg_cdc == Direct) i_tx <- mkLfsrTx(cfg, clk_parlio, rst_parlio, clocked_by clk_parlio, reset_by rst_parlio);
    else                  i_tx <- mkLfsrTx(cfg, clk_parlio, rst_parlio, clocked_by i_sys.clk,  reset_by i_sys.rst);
    ParlioPins_ifc#(8) i_pins <- mkParlioEcp5Pins(cfg, i_tx.lane, clocked_by clk_parlio, reset_by rst_parlio);

    ReadOnly#(Bit#(8)) w_data_pin  <- mkNullCrossingWire(clk_25, i_pins.data);
    ReadOnly#(Bit#(1)) w_clock_pin <- mkNullCrossingWire(clk_25, i_pins.clk);

    method data = w_data_pin;
    method clk  = w_clock_pin;
endmodule
`else

/*
 * The ESP32 drives PCLK. Stopping it for more than 40 us resets the source and
 * the transmitter during a 2 us pulse, so every restart begins a new session
 * with the first LFSR byte.
 */
(* synthesize, default_clock_osc = "CLK_25", no_default_reset *)
module mkColorlightI5EspClock((* osc = "PCLK" *) Clock pclk, EspClockPins_ifc ifc);
    if(cfg_cdc != Async) error("the ESP32 clock stops between sessions, so its source needs CDC_ASYNC");
    Clock clk_25 <- exposeCurrentClock;

    SysClock_ifc       i_sys      <- mkSysClock(cfg_esp_sys_mhz);
    Clock              clk_parlio <- mkDCCAClock(pclk);
    ClockStopReset_ifc i_session  <- mkClockStopReset(clk_parlio, 40 * cfg_esp_sys_mhz, 2 * cfg_esp_sys_mhz, clocked_by i_sys.clk, reset_by i_sys.rst);
    Reset              rst_parlio <- mkAsyncReset(3, i_session.rst, clk_parlio);

    ParlioTxCfg_t#(8) cfg = parlio_tx_cfg(EspClock, Async);
`ifdef LAUNCH_FALLING
    cfg.launch = Falling;
`endif
    ParlioTx_ifc#(8, 8)    i_tx   <- mkLfsrTx(cfg, clk_parlio, rst_parlio, clocked_by i_sys.clk, reset_by i_session.rst);
    ParlioDataPins_ifc#(8) i_pins <- mkParlioEcp5Data(cfg.launch, i_tx.lane, clocked_by clk_parlio, reset_by rst_parlio);

    ReadOnly#(Bit#(8)) w_data_pin <- mkNullCrossingWire(clk_25, i_pins.data);

    method data = w_data_pin;
endmodule
`endif

endpackage
