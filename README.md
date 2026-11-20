# parlio_fpga

An FPGA transmitter for the ESP32 PARLIO receiver (parallel IO RX). It takes data
from an AXI4-Stream slave port and drives a source-synchronous parallel bus that
PARLIO RX samples straight into memory over DMA.

It is written in Bluespec SystemVerilog. You can use it two ways:

- **From Verilog/VHDL:** `make verilog` writes a self-contained set of Verilog
  files: the top module plus the few Bluespec library modules it instantiates.
- **From Bluespec:** add `src/` to the search path and `import Parlio :: *;`.

The transmitter itself is device-agnostic. An ECP5 adapter (I/O-cell DDR
registers, global clock buffer) and a Colorlight i5 example bitstream are included.

## How it works

![Functional block diagram](docs/block-diagram.drawio.svg)

`mkParlioTxTop` is device-agnostic. The I/O adapter is device-specific: it puts every
output in an I/O-cell DDR register and the ESP32 clock on a global clock buffer.
`mkParlioEcp5Top` includes it for ECP5. Dashed blocks and pins exist only in the
configuration named next to them.

| Signal | Verilog port | Dir | Clock domain | Present | Description |
|---|---|---|---|---|---|
| clock, reset | `ACLK`, `ARESETN` | in | | always | stream clock and active-low reset. With `CDC=direct` `ACLK` is also the PARLIO clock |
| axis | `S_AXIS_tvalid`, `S_AXIS_tdata`, `S_AXIS_tready` | in, in, out | ACLK | always | data-only AXI4-Stream slave, `BEAT_WIDTH` bits. `tready` is high on beat boundaries. `tkeep` and `tlast` exist but are ignored |
| underflows | `underflows` | out | PARLIO | always | 32-bit count of idle beats since the first payload beat, saturating, not synchronized to ACLK |
| session_stopped | `session_stopped` | out | ACLK | `PCLK=esp` | the ESP32 clock is stopped |
| rst_session | `RST_N_session` | out | ACLK | `PCLK=esp` | active-low, asserted for 2 µs at each session start. Reset your stream source with it |
| FpgaClock | `CLK` | out | PARLIO | `PCLK=fpga` | forwarded PARLIO clock, one pulse per valid lane word. Without a technology block, use `lane_valid` |
| EspClock | `PCLK` | in | | `PCLK=esp` | PARLIO clock from the ESP32. With `PCLK=fpga CDC=async` the same port takes your own PARLIO clock |
| data[n-1:0] | `DATA`, or `lane_data` and `lane_valid` | out | PARLIO | always | `n = LANE_WIDTH` lines. `mkParlioEcp5Top` drives pins, `mkParlioTxTop` outputs the registered lane |

With `PCLK=esp`, `ACLK` must keep running while the ESP32 clock is stopped,
because it times the session reset. Set `SYS_MHZ` to its frequency.

- **Beats and lanes.** A stream beat is `BEAT_WIDTH` bits wide. It is sent as
  `BEAT_WIDTH / LANE_WIDTH` consecutive lane words, least significant word first.
  Idle fill also covers whole beats, so a stall never shifts the word alignment.
  For example, a 16-bit I/Q pair on 8 lines sends I then Q.
- **Transport.** `Direct`: the stream source runs on the PARLIO clock and there is
  no storage. `Async`: a dual-clock FIFO (`FIFO_DEPTH`) lets the source run on any clock.
- **Underflows.** `underflows` counts the idle beats inserted after the first
  payload beat. It saturates at 2³²−1.

### Clock source

| | `PCLK=fpga` | `PCLK=esp` |
|---|---|---|
| Who drives the PARLIO clock | FPGA forwards it on `CLK` | ESP32 outputs its RX clock, FPGA receives it on `PCLK` |
| Data launch | falling edge | rising edge (default) or falling edge |
| When no payload is ready | the clock pulse is suppressed, nothing is sent | a zero beat is sent and counted as an underflow |
| Rate drift between ends | the FPGA oscillator sets the rate | none, both ends use the ESP32 crystal |
| Transport | `direct` (default) or `async` | `async` only |

![Typical application](docs/typical-application.drawio.svg)

With `PCLK=fpga`, the clock pulses only for valid words. Data launches on the falling
edge, so each rising `CLK` edge falls in the middle of its word:

![Timing with the FPGA clock](docs/timing-fpga-clock.drawio.svg)

With `PCLK=esp`, the receiver starts a **session** by stopping its clock for
more than 40 µs and then restarting it. The FPGA detects the stop and resets the
transmitter and, through the exported `session` reset, your stream source for 2 µs.
After the restart the first payload word appears on the pins a fixed number of
clock edges later, so every session has the same alignment. If you set
`SESSION_SYNC`, one known beat is also sent at the start of each session so the
receiver can find the alignment in-band.

![Session start with the ESP32 clock](docs/timing-esp-session.drawio.svg)

## Verilog use

```sh
make verilog                                    # FPGA clock, direct, 8-bit lane, 8-bit beats
make verilog PCLK=esp BEAT_WIDTH=16             # ESP32 clock, 16-bit beats on 8 lines
make verilog CDC=async LANE_WIDTH=4 BEAT_WIDTH=32
```

The output goes to `build/verilog/`. Add every `.v` file in that directory to
your project. A different configuration replaces it. Two top modules are generated,
both with the ports listed under [How it works](#how-it-works):

- `mkParlioTxTop`: device-agnostic. Outputs the registered lane, and you map it
  to pins (see [Other FPGA families](#other-fpga-families)).
- `mkParlioEcp5Top`: ECP5. Outputs pin-ready `DATA` (and `CLK`) from I/O DDR
  registers. Yosys `synth_ecp5` provides the `ODDRX1F` and `DCCA` primitives.

### Make variables

| Variable | Values | Default |
|---|---|---|
| `LANE_WIDTH` | number of data lines | `8` |
| `BEAT_WIDTH` | `tdata` width, a multiple of `LANE_WIDTH`, at most 256 lane words | `8` |
| `PCLK` | `fpga`, `esp` | `fpga` |
| `CDC` | `direct`, `async` | `direct` for `fpga`, `async` for `esp` |
| `LAUNCH` | `falling`, `rising` (`esp` only, `fpga` is always falling) | `rising` for `esp` |
| `FIFO_DEPTH` | async FIFO depth, at least 2 | `16` |
| `SYS_MHZ` | `ACLK` frequency in MHz, used for the session timer with `PCLK=esp` | `50` |
| `SESSION_SYNC` | session sync beat in hex digits, for example `5051`. Empty means none | empty |

### Other FPGA families

`mkParlioTxTop` gives you the lane in the PARLIO clock domain. To match the ECP5 adapter:

- **FPGA clock:** launch `lane_data` on the falling PARLIO edge, for example
  with an output DDR register that has both inputs tied to the word, clocked by the
  inverted clock. Forward the clock as `PCLK & lane_valid` through a DDR register
  (D0 = `lane_valid`, D1 = 0), so the receiver sees a rising edge mid-word only for
  valid words.
- **ESP32 clock:** put `PCLK` on a global clock buffer and register `lane_data`
  in an output DDR register on the rising edge (D0 = D1 = word).

Keep every output in an I/O-cell register so all lines switch together.

### Resource use

`mkParlioEcp5Top` after Yosys 0.55 `synth_ecp5`, default `FIFO_DEPTH=16`, no `SESSION_SYNC`:

| Configuration | LUT4 | FF | CCU2C | DPR16X4 | ODDRX1F | DCCA |
|---|---|---|---|---|---|---|
| `PCLK=fpga CDC=direct`, 8 / 8 | 16 | 42 | 16 | 0 | 9 | 0 |
| `PCLK=fpga CDC=async`, 8 / 8 | 52 | 99 | 16 | 3 | 9 | 0 |
| `PCLK=esp`, 8 / 8 | 95 | 142 | 38 | 3 | 8 | 1 |
| `PCLK=esp`, 8 / 16 | 128 | 166 | 42 | 5 | 8 | 1 |
| `PCLK=esp`, 16 / 32 | 129 | 198 | 42 | 9 | 16 | 1 |

Widths are `LANE_WIDTH` / `BEAT_WIDTH`. The FIFO maps to distributed RAM (DPR16X4).
The 32-bit `underflows` counter accounts for 32 FFs and 16 CCU2C in every
configuration. `PCLK=esp` adds the session timer.

## Bluespec use

```bsv
import Parlio :: *;

ParlioTxCfg_t#(16) cfg = parlio_tx_cfg(EspClock, Async);
cfg.session_sync = tagged Valid 16'h5051;

ParlioTx_ifc#(16, 8) i_tx <- mkParlioTx(cfg, clk_parlio, rst_parlio);
mkConnection(my_axis_master, i_tx.s_axis);
//i_tx.lane runs on clk_parlio, map it to pins with a technology adapter
```

`Parlio` re-exports:

| Package | Contents |
|---|---|
| `AxiStream` | `AxiStreamSlave_ifc`, `AxiStreamMaster_ifc`, `Connectable` instances, `axis_drive`, `mkAxiStreamFromGet` |
| `AxiStreamAsyncFifo` | `mkAxiStreamAsyncFifo` |
| `ParlioTransport` | `ParlioCdc`, `mkParlioTransport` and its `Direct` and `Async` implementations |
| `ParlioTx` | `ParlioTxCfg_t`, `parlio_tx_cfg`, `mkParlioTxCore`, `mkParlioTx` |
| `ParlioSession` | `mkClockStopReset`, the session reset for the ESP32 clock |

The ECP5 adapter is a separate import: `import ParlioEcp5 :: *;` (in `src/ecp5/`)
provides `mkParlioEcp5Pins` (FPGA clock) and `mkParlioEcp5Data` (ESP32 clock).
`examples/colorlight-i5/ColorlightI5.bsv` shows a complete design.

## ESP32 receiver settings

- Data width equal to `LANE_WIDTH` and sampling on the **rising** clock edge.
- `PCLK=fpga`: external clock input. The clock only pulses for valid words, so use
  a receive length or end-of-frame condition that does not depend on gaps.
- `PCLK=esp`: PARLIO RX generates the clock internally and outputs it on a GPIO
  that connects to the FPGA `PCLK` pin. Every clock cycle carries a word, and idle
  beats are zero. Stop the clock for more than 40 µs to start a new session.

ESP-IDF v5.5.1 swaps the sample edge enums on the ESP32-C5:
`PARLIO_SAMPLE_EDGE_NEG` samples the rising edge
([esp-idf#18012](https://github.com/espressif/esp-idf/issues/18012)).

## Test

```sh
make test
```

The Icarus Verilog testbench (`test/`) checks:

- FPGA clock at lane widths 1, 8, 16 and 32: random tvalid bubbles, falling
  launch, no clock pulse without data, and a reset in mid-stream.
- ESP32 clock: async transport, 16-bit beats on 8 lines, backpressure, idle
  fill, rising launch, and two clock-stop restarts with a fixed restart latency.

`test/models/ODDRX1F.v` is a simulation model of the ECP5 cell.

## Colorlight i5 example

The example streams a 16-bit LFSR byte sequence on 8 lines (`x^16 + x^14 + x^13 + x^11 + 1`,
Galois form, state 1 after reset, low byte of the state per step).

```sh
cd examples/colorlight-i5
make RATE=40                    # FPGA clock at 40 MHz
make program PCLK=esp RATE=40   # ESP32 clock, RATE is the timing constraint only
```

`RATE` is 1, 5, 10, 15, 20, 30 or 40 MHz, and `CDC` and `LAUNCH` work as above.
Outputs go to `examples/colorlight-i5/build/`. `program` loads FPGA SRAM and does
not write flash. The build needs Yosys, nextpnr-ecp5, ecppack and openFPGALoader.

| Signal | FPGA pin (P5 header) |
|---|---|
| D0–D7 | E5, F4, F5, E6, G5, D16, D18, D17 |
| CLK (`fpga`, output) / PCLK (`esp`, input) | E17 |
| 25 MHz oscillator | P3 |

The outputs are LVCMOS33 with 4 mA drive and slow slew.

Measured on an ESP32-C5 with this board:

- ESP32 clock: 60 s continuous at 40 MHz with no data errors, and received byte
  counts equal to clock rate times duration.
- FPGA clock: finite captures at 40 MHz and 60 s continuous at 30 MHz were
  error-free. At 40 MHz the receiver's RX FIFO overflowed during continuous capture.

### ESP32-C5 receiver

`examples/esp32-c5-rx` is an ESP-IDF v5.5.1 project that receives this stream with
PARLIO RX and checks the LFSR sequence once per second. Set `PCLK_ESP` and `RATE_HZ`
at the top of `main/main.c` to match the bitstream.

```sh
cd examples/esp32-c5-rx
idf.py flash monitor
```

| Signal | ESP32-C5 GPIO |
|---|---|
| D0–D7 | 0, 1, 4, 5, 24, 8, 9, 10 |
| CLK / PCLK | 23 |

With the FPGA clock each line shows a random start state. With the ESP32 clock every
capture is a new session, so the sequence always starts from state 1 after the same
number of idle zeros:

```
offset 5, state 0x0001, 0 errors in 32763 bytes
```

## Tools

`make verilog` needs only `bsc`. `make test` also needs Icarus Verilog. With Nix
flakes, `nix develop` provides these plus the ECP5 toolchain for the example.

## Layout

```
src/                     device-agnostic Bluespec, Parlio.bsv is the single import
src/ParlioTop.bsv        Verilog top mkParlioTxTop
src/ecp5/                ECP5 primitives, pin adapter and mkParlioEcp5Top
test/                    testbench and the ODDRX1F simulation model
examples/colorlight-i5/  example bitstream with its own Makefile, pins and PLL settings
examples/esp32-c5-rx/    ESP-IDF receiver for the Colorlight example
docs/                    diagrams, editable in draw.io
build/                   generated, ignored by git
```
