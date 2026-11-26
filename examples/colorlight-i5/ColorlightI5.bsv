package ColorlightI5;

/*
 * Board parts the Colorlight i5 examples share (ColorlightI5Tx, ColorlightI5Rx):
 * the system clock from the 25 MHz oscillator and the LFSR both sides use.
 */

import Clocks :: *;

import Ecp5Primitives :: *;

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

endpackage
