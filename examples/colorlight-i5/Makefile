# Colorlight i5 examples: LFSR bytes on 8 PARLIO lines, sent (DIR=tx) or received and checked (DIR=rx)
#
#   make            build/<top>.bit
#   make program    load it into FPGA SRAM
#   make clean
#
#   DIR=tx|rx, RATE=1|5|10|15|20|30|40 MHz
#   tx: PCLK=fpga|esp, CDC=direct|async, LAUNCH=rising|falling (esp only)
#   rx: SAMPLE=rising|falling, the ESP32 always drives PCLK

DIR    ?= tx
PCLK   ?= fpga
CDC    ?= $(if $(filter esp,$(PCLK)),async,direct)
LAUNCH ?= $(if $(filter esp,$(PCLK)),rising,falling)
SAMPLE ?= rising
RATE   ?= 10

ifeq ($(filter $(DIR),tx rx),)
$(error DIR must be tx or rx)
endif
ifeq ($(filter $(SAMPLE),rising falling),)
$(error SAMPLE must be rising or falling)
endif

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

ifeq ($(DIR),rx)
TOP     := mkColorlightI5Rx
SOURCE  := ColorlightI5Rx.bsv
PINS    := colorlight-i5-rx.lpf
PLL_MHZ := 50
else
TOP     := $(if $(filter esp,$(PCLK)),mkColorlightI5TxEspClock,mkColorlightI5TxFpgaClock)
SOURCE  := ColorlightI5Tx.bsv
PINS    := colorlight-i5-tx.lpf
PLL_MHZ := $(if $(filter esp,$(PCLK)),50,$(if $(filter 30 40,$(RATE)),240,120))
endif

DEFINES := -D RATE_MHZ=$(RATE)
ifeq ($(DIR),rx)
DEFINES += $(if $(filter falling,$(SAMPLE)),-D SAMPLE_FALLING)
else
DEFINES += $(if $(filter esp,$(PCLK)),-D PCLK_ESP)
DEFINES += $(if $(filter async,$(CDC)),-D CDC_ASYNC)
DEFINES += $(if $(filter espfalling,$(PCLK)$(LAUNCH)),-D LAUNCH_FALLING)
endif

# bsc -u does not notice changed macros, so a new configuration starts from scratch
CONFIG := $(DIR) $(PCLK) $(CDC) $(LAUNCH) $(SAMPLE) $(RATE)
$(shell mkdir -p build; echo '$(CONFIG)' | cmp -s - build/config || { rm -rf build/*; echo '$(CONFIG)' > build/config; })

ifneq ($(DIR)$(PCLK),txfpga)
CLOCK_PIN := LOCATE COMP "PCLK" SITE "E17";\nIOBUF PORT "PCLK" IO_TYPE=LVCMOS33 PULLMODE=DOWN HYSTERESIS=ON;\nFREQUENCY PORT "PCLK" $(RATE) MHZ;
else
CLOCK_PIN := LOCATE COMP "CLK" SITE "E17";\nIOBUF PORT "CLK" IO_TYPE=LVCMOS33 DRIVE=4 SLEWRATE=SLOW;\nFREQUENCY NET "i_div$$CLK_OUT" $(RATE) MHZ;
endif

.PHONY: bitstream program clean
.DELETE_ON_ERROR:

bitstream: build/$(TOP).bit

build/$(TOP).v: $(SOURCE) ColorlightI5.bsv $(wildcard ../../src/*.bsv ../../src/ecp5/*.bsv)
	@mkdir -p build/bsc
	$(BSC) -u -verilog -aggressive-conditions -show-module-use -bdir build/bsc -info-dir build/bsc -vdir build \
	    -p .:../../src:../../src/ecp5:+ $(DEFINES) -g $(TOP) $<
	@for m in $$(sort -u build/*.use); do \
	    if [ -f $(BSC_VERILOG)/$$m.v ]; then install -m 644 $(BSC_VERILOG)/$$m.v build/; fi; \
	done

build/board.lpf: $(PINS)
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
