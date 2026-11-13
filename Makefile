# AXI4-Stream to ESP32 PARLIO transmitter
#
#   make verilog   build/verilog: mkParlioTxTop, mkParlioEcp5Top and the bsc library modules they use
#   make test      run the testbench in Icarus Verilog
#   make clean
#
# The Colorlight i5 example has its own Makefile in examples/colorlight-i5.

LANE_WIDTH   ?= 8
BEAT_WIDTH   ?= 8
PCLK         ?= fpga
CDC          ?= $(if $(filter esp,$(PCLK)),async,direct)
LAUNCH       ?= $(if $(filter esp,$(PCLK)),rising,falling)
FIFO_DEPTH   ?= 16
SYS_MHZ      ?= 50
SESSION_SYNC ?=

ifeq ($(filter $(PCLK),fpga esp),)
$(error PCLK must be fpga or esp)
endif
ifeq ($(filter $(CDC),direct async),)
$(error CDC must be direct or async)
endif
ifeq ($(filter $(LAUNCH),rising falling),)
$(error LAUNCH must be rising or falling)
endif
ifeq ($(PCLK)$(CDC),espdirect)
$(error the ESP32 clock stops between sessions, so PCLK=esp needs CDC=async)
endif
ifeq ($(PCLK)$(LAUNCH),fpgarising)
$(error a forwarded FPGA clock needs LAUNCH=falling)
endif

BSC         ?= bsc
BSC_VERILOG ?= $(abspath $(dir $(shell command -v $(BSC)))/../lib/Verilog)

DEFINES := -D LANE_WIDTH=$(LANE_WIDTH) -D BEAT_WIDTH=$(BEAT_WIDTH) -D FIFO_DEPTH=$(FIFO_DEPTH) -D SYS_MHZ=$(SYS_MHZ)
DEFINES += $(if $(filter esp,$(PCLK)),-D PCLK_ESP)
DEFINES += $(if $(filter async,$(CDC)),-D CDC_ASYNC)
DEFINES += $(if $(filter espfalling,$(PCLK)$(LAUNCH)),-D LAUNCH_FALLING)
DEFINES += $(if $(SESSION_SYNC),-D "SESSION_SYNC='h$(SESSION_SYNC)")

# bsc -u does not notice changed macros, so a new configuration starts from scratch
CONFIG := $(LANE_WIDTH) $(BEAT_WIDTH) $(PCLK) $(CDC) $(LAUNCH) $(FIFO_DEPTH) $(SYS_MHZ) $(SESSION_SYNC)
$(shell mkdir -p build; echo '$(CONFIG)' | cmp -s - build/config || { rm -rf build/bsc build/verilog; echo '$(CONFIG)' > build/config; })

# G0046: the lane and pin outputs have no reset port because the PARLIO-domain reset is internal
BSCFLAGS := -u -verilog -aggressive-conditions -show-module-use -suppress-warnings G0046 \
            -bdir build/bsc -info-dir build/bsc -vdir build/verilog -p src:src/ecp5:+ $(DEFINES)

.PHONY: verilog test clean

verilog:
	@mkdir -p build/bsc build/verilog
	$(BSC) $(BSCFLAGS) -g mkParlioTxTop src/ParlioTop.bsv
	$(BSC) $(BSCFLAGS) -g mkParlioEcp5Top src/ecp5/ParlioEcp5Top.bsv
	@# each .use file lists the instantiated modules, the ones from the bsc library are copied
	@for m in $$(sort -u build/verilog/*.use); do \
	    if [ -f $(BSC_VERILOG)/$$m.v ]; then cp $(BSC_VERILOG)/$$m.v build/verilog/; fi; \
	done
	@echo "Verilog for '$(CONFIG)' in build/verilog"

test:
	@mkdir -p build/test
	$(BSC) -u -verilog -bdir build/test -info-dir build/test -vdir build/test -p src:src/ecp5:test:+ \
	    -D BSV_TIMESCALE=1ns/1ps -g mkTbParlio test/TbParlio.bsv
	$(BSC) -verilog -vsim iverilog -bdir build/test -vdir build/test -vsearch +:test/models \
	    -e mkTbParlio -o build/test/tb build/test/mkTbParlio.v
	cd build/test && ./tb

clean:
	rm -rf build
