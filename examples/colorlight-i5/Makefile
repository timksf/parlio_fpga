# Colorlight i5 example: LFSR bytes on 8 PARLIO lines
#
#   make            build/<top>.bit
#   make program    load it into FPGA SRAM
#   make clean
#
#   PCLK=fpga|esp, CDC=direct|async, LAUNCH=rising|falling (esp only), RATE=1|5|10|15|20|30|40 MHz

PCLK   ?= fpga
CDC    ?= $(if $(filter esp,$(PCLK)),async,direct)
LAUNCH ?= $(if $(filter esp,$(PCLK)),rising,falling)
RATE   ?= 10

ifeq ($(filter $(PCLK),fpga esp),)
$(error PCLK must be fpga or esp)
endif
ifeq ($(PCLK)$(CDC),espdirect)
$(error PCLK=esp needs CDC=async)
endif
ifeq ($(filter $(RATE),1 5 10 15 20 30 40),)
$(error RATE must be one of 1, 5, 10, 15, 20, 30, 40 MHz)
endif

BSC         ?= bsc
BSC_VERILOG ?= $(abspath $(dir $(shell command -v $(BSC)))/../lib/Verilog)

TOP     := $(if $(filter esp,$(PCLK)),mkColorlightI5EspClock,mkColorlightI5FpgaClock)
PLL_MHZ := $(if $(filter esp,$(PCLK)),50,$(if $(filter 30 40,$(RATE)),240,120))

DEFINES := -D RATE_MHZ=$(RATE)
DEFINES += $(if $(filter esp,$(PCLK)),-D PCLK_ESP)
DEFINES += $(if $(filter async,$(CDC)),-D CDC_ASYNC)
DEFINES += $(if $(filter espfalling,$(PCLK)$(LAUNCH)),-D LAUNCH_FALLING)

# bsc -u does not notice changed macros, so a new configuration starts from scratch
CONFIG := $(PCLK) $(CDC) $(LAUNCH) $(RATE)
$(shell mkdir -p build; echo '$(CONFIG)' | cmp -s - build/config || { rm -rf build/*; echo '$(CONFIG)' > build/config; })

ifeq ($(PCLK),esp)
CLOCK_PIN := LOCATE COMP "PCLK" SITE "E17";\nIOBUF PORT "PCLK" IO_TYPE=LVCMOS33 PULLMODE=DOWN HYSTERESIS=ON;\nFREQUENCY PORT "PCLK" $(RATE) MHZ;
else
CLOCK_PIN := LOCATE COMP "CLK" SITE "E17";\nIOBUF PORT "CLK" IO_TYPE=LVCMOS33 DRIVE=4 SLEWRATE=SLOW;\nFREQUENCY NET "i_div$$CLK_OUT" $(RATE) MHZ;
endif

.PHONY: bitstream program clean
.DELETE_ON_ERROR:

bitstream: build/$(TOP).bit

build/$(TOP).v: ColorlightI5.bsv $(wildcard ../../src/*.bsv ../../src/ecp5/*.bsv)
	@mkdir -p build/bsc
	$(BSC) -u -verilog -aggressive-conditions -show-module-use -bdir build/bsc -info-dir build/bsc -vdir build \
	    -p ../../src:../../src/ecp5:+ $(DEFINES) -g $(TOP) $<
	@for m in $$(sort -u build/*.use); do \
	    if [ -f $(BSC_VERILOG)/$$m.v ]; then cp $(BSC_VERILOG)/$$m.v build/; fi; \
	done

build/board.lpf: colorlight-i5.lpf
	{ cat $<; printf '$(CLOCK_PIN)\n'; } > $@

build/$(TOP).json: build/$(TOP).v ecp5-pll.ys
	yosys -q -l build/yosys.log -p "read_verilog -defer build/*.v; synth_ecp5 -top $(TOP); script ecp5-pll.ys; write_json $@"

build/$(TOP).config: build/$(TOP).json build/board.lpf
	nextpnr-ecp5 -q -l build/nextpnr.log --25k --package CABGA381 --speed 6 --freq $(PLL_MHZ) --seed 1 \
	    --lpf build/board.lpf --json $< --textcfg $@

build/$(TOP).bit: build/$(TOP).config
	ecppack $< $@

program: build/$(TOP).bit
	openFPGALoader -b colorlight-i5 --freq 1000000 -m $<

clean:
	rm -rf build
