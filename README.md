# parlio_fpga

Bluespec SystemVerilog cores for the ESP32 PARLIO peripheral. The transmitter drives
an AXI4-Stream onto a source-synchronous parallel bus for ESP32 PARLIO RX. The
receiver takes the bus from an ESP32 PARLIO TX and outputs an AXI4-Stream. Both
cores are device-agnostic. An ECP5 I/O adapter is included.

![Typical application](docs/typical-application.drawio.svg)

- [Transmitter](docs/transmitter.md)
- [Receiver](docs/receiver.md)

## Build

```sh
make verilog                                    # transmitter: mkParlioTxTop, mkParlioEcp5Top in build/verilog/
make verilog-rx SESSION_SYNC=5051 BEAT_WIDTH=16 # receiver: mkParlioRxTop, mkParlioEcp5RxTop in build/verilog-rx/
make test                                       # Icarus Verilog testbench
```

Each output directory holds the top modules and the bsc library modules they use.
From Bluespec, add `src/` to the search path and `import Parlio :: *;`.
`make verilog` needs `bsc`, `make test` also Icarus Verilog. `nix develop` provides
both and the ECP5 toolchain.

## Layout

```
src/                     device-agnostic Bluespec, Parlio.bsv is the single import
src/ParlioTop.bsv        Verilog top mkParlioTxTop
src/ParlioRxTop.bsv      Verilog top mkParlioRxTop
src/ecp5/                ECP5 primitives, pin adapters, mkParlioEcp5Top and mkParlioEcp5RxTop
test/                    testbench, ODDRX1F and IDDRX1F simulation models
examples/                Colorlight i5 bitstreams (DIR=tx or rx) and an ESP32-C5 receiver project
docs/                    transmitter and receiver pages, diagrams editable in draw.io
build/                   generated, ignored by git
```
