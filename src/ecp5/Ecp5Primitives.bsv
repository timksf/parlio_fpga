package Ecp5Primitives;

import Clocks :: *;
import Vector :: *;

//D0 drives Q while SCLK is high, D1 while SCLK is low, both are captured at the rising edge
(* always_ready *)
interface ODDRX1F_ifc;
    (* always_enabled *)
    method Action d(Bit#(1) d0, Bit#(1) d1);
    method Bit#(1) q;
endinterface

(* always_ready *)
interface ODDRX1Fs_ifc#(numeric type n);
    (* always_enabled *)
    method Action d(Bit#(n) d0, Bit#(n) d1);
    method Bit#(n) q;
endinterface

//RST is active high, the caller passes an inverted reset
import "BVI" ODDRX1F =
module vMkODDRX1F(ODDRX1F_ifc);
    parameter GSR = "DISABLED";

    default_clock clk(SCLK, (*unused*) clk_gate);
    default_reset rst(RST);

    method d(D0, D1) enable((*inhigh*) EN_d) reset_by(no_reset);
    method Q q reset_by(no_reset);

    schedule d C d;
    schedule q CF (q, d);
endmodule

module mkODDRX1F(ODDRX1F_ifc);
    Reset rst_high <- invertCurrentReset;
    ODDRX1F_ifc i_oddr <- vMkODDRX1F(reset_by rst_high);
    return i_oddr;
endmodule

module mkODDRX1Fs(ODDRX1Fs_ifc#(n));
    Reset                      rst_high <- invertCurrentReset;
    Vector#(n, ODDRX1F_ifc)    i_oddrs  <- replicateM(vMkODDRX1F(reset_by rst_high));

    method Action d(Bit#(n) d0, Bit#(n) d1);
        for(Integer i = 0; i < valueOf(n); i = i + 1) i_oddrs[i].d(d0[i], d1[i]);
    endmethod

    method Bit#(n) q;
        Bit#(n) r = 0;
        for(Integer i = 0; i < valueOf(n); i = i + 1) r[i] = i_oddrs[i].q;
        return r;
    endmethod
endmodule

//Q0 is D at the rising SCLK edge, Q1 at the falling edge before the next rising one, both change at that rising edge
(* always_ready *)
interface IDDRX1F_ifc;
    (* always_enabled *)
    method Action d(Bit#(1) data);
    method Bit#(1) q0;
    method Bit#(1) q1;
endinterface

(* always_ready *)
interface IDDRX1Fs_ifc#(numeric type n);
    (* always_enabled *)
    method Action d(Bit#(n) data);
    method Bit#(n) q0;
    method Bit#(n) q1;
endinterface

//RST is active high, the caller passes an inverted reset
import "BVI" IDDRX1F =
module vMkIDDRX1F(IDDRX1F_ifc);
    parameter GSR = "DISABLED";

    default_clock clk(SCLK, (*unused*) clk_gate);
    default_reset rst(RST);

    method d(D) enable((*inhigh*) EN_d) reset_by(no_reset);
    method Q0 q0 reset_by(no_reset);
    method Q1 q1 reset_by(no_reset);

    schedule d C d;
    schedule (q0, q1) CF (q0, q1, d);
endmodule

module mkIDDRX1Fs(IDDRX1Fs_ifc#(n));
    Reset                      rst_high <- invertCurrentReset;
    Vector#(n, IDDRX1F_ifc)    i_iddrs  <- replicateM(vMkIDDRX1F(reset_by rst_high));

    method Action d(Bit#(n) data);
        for(Integer i = 0; i < valueOf(n); i = i + 1) i_iddrs[i].d(data[i]);
    endmethod

    method Bit#(n) q0;
        Bit#(n) r = 0;
        for(Integer i = 0; i < valueOf(n); i = i + 1) r[i] = i_iddrs[i].q0;
        return r;
    endmethod

    method Bit#(n) q1;
        Bit#(n) r = 0;
        for(Integer i = 0; i < valueOf(n); i = i + 1) r[i] = i_iddrs[i].q1;
        return r;
    endmethod
endmodule

interface DCCA_ifc;
    interface Clock clk_o;
endinterface

//global clock buffer, places a clock from a general I/O pin on the clock network
import "BVI" DCCA =
module vMkDCCA#(Clock clk_i)(DCCA_ifc);
    default_clock no_clock;
    default_reset no_reset;

    input_clock clk_i(CLKI) = clk_i;
    port CE clocked_by(clk_i) reset_by(no_reset) = True;
    output_clock clk_o(CLKO);
    ancestor(clk_o, clk_i);

    path(CLKI, CLKO);
    path(CE, CLKO);
endmodule

module mkDCCAClock#(Clock clk_i)(Clock);
    DCCA_ifc i_dcca <- vMkDCCA(clk_i);
    return i_dcca.clk_o;
endmodule

//static PLL configuration with CLKOP only, use ecppll to find legal dividers
typedef struct {
    Integer clki_div;
    Integer clkfb_div;
    Integer clkop_div;
    Integer clkop_cphase;
} EHXPLLLCfg_t;

interface EHXPLLL_ifc;
    interface Clock clkop;
    //asserted until LOCK, not synchronized to clkop
    interface Reset lock_n;
endinterface

interface EHXPLLLRaw_ifc;
    interface Clock clkop;
    interface Reset lock_n;
    method Bit#(1) feedback;
    method Action  feedback_in(Bit#(1) value);
endinterface

//internal CLKOP feedback, the wrapper loops CLKINTFB to CLKFB
import "BVI" EHXPLLL =
module vMkEHXPLLL#(EHXPLLLCfg_t cfg)(EHXPLLLRaw_ifc);
    parameter CLKI_DIV       = cfg.clki_div;
    parameter CLKFB_DIV      = cfg.clkfb_div;
    parameter CLKOP_DIV      = cfg.clkop_div;
    parameter CLKOP_ENABLE   = "ENABLED";
    parameter CLKOP_CPHASE   = cfg.clkop_cphase;
    parameter CLKOP_FPHASE   = 0;
    parameter CLKOS_ENABLE   = "DISABLED";
    parameter CLKOS2_ENABLE  = "DISABLED";
    parameter CLKOS3_ENABLE  = "DISABLED";
    parameter FEEDBK_PATH    = "INT_OP";
    parameter PLLRST_ENA     = "DISABLED";

    default_clock clki(CLKI, (*unused*) clki_gate);
    default_reset no_reset;

    output_clock clkop(CLKOP);
    output_reset lock_n(LOCK) clocked_by(no_clock);

    port RST          = Bit#(1)'(0);
    port PHASESEL0    = Bit#(1)'(0);
    port PHASESEL1    = Bit#(1)'(0);
    port PHASEDIR     = Bit#(1)'(0);
    port PHASESTEP    = Bit#(1)'(0);
    port PHASELOADREG = Bit#(1)'(0);
    port STDBY        = Bit#(1)'(0);
    port PLLWAKESYNC  = Bit#(1)'(0);
    port ENCLKOP      = Bit#(1)'(0);
    port ENCLKOS      = Bit#(1)'(0);
    port ENCLKOS2     = Bit#(1)'(0);
    port ENCLKOS3     = Bit#(1)'(0);

    method CLKINTFB feedback clocked_by(no_clock) reset_by(no_reset);
    method feedback_in(CLKFB) enable((*inhigh*) EN_feedback_in) reset_by(no_reset);

    schedule feedback CF (feedback, feedback_in);
    schedule feedback_in C feedback_in;
endmodule

//PLL on the current clock
module mkEHXPLLL#(EHXPLLLCfg_t cfg)(EHXPLLL_ifc);
    EHXPLLLRaw_ifc i_pll <- vMkEHXPLLL(cfg);

    rule r_feedback;
        i_pll.feedback_in(i_pll.feedback);
    endrule

    interface clkop  = i_pll.clkop;
    interface lock_n = i_pll.lock_n;
endmodule

endpackage
