# Transmitter

![Transmitter block diagram](block-diagram.drawio.svg)

`mkParlioTxTop` is device-agnostic and outputs the registered lane. `mkParlioEcp5Top`
adds the ECP5 I/O adapter: every output in an I/O-cell DDR register (`ODDRX1F`), the
ESP32 clock on a `DCCA`. Dashed blocks and pins exist only in the configuration named
next to them.

| Verilog port | Dir | Clock domain | Present | Description |
|---|---|---|---|---|
| `ACLK`, `ARESETN` | in | | always | stream clock and active-low reset. With `CDC=direct` `ACLK` is also the PARLIO clock |
| `S_AXIS_tvalid`, `S_AXIS_tdata`, `S_AXIS_tready` | in, in, out | ACLK | always | `BEAT_WIDTH` bits. `tready` is high on beat boundaries. `tkeep` and `tlast` are ignored |
| `underflows` | out | PARLIO | always | idle beats since the first payload beat, 32 bits, saturating |
| `session_stopped` | out | ACLK | `PCLK=esp` | the ESP32 clock is stopped |
| `RST_N_session` | out | ACLK | `PCLK=esp` | low for 2 µs at each session start, resets the stream source |
| `CLK` | out | PARLIO | `PCLK=fpga` | forwarded PARLIO clock, one pulse per valid lane word (`lane_valid` without the adapter) |
| `PCLK` | in | | `PCLK=esp` | PARLIO clock from the ESP32, or your own PARLIO clock with `PCLK=fpga CDC=async` |
| `DATA`, or `lane_data` and `lane_valid` | out | PARLIO | always | `LANE_WIDTH` lines |

- A beat leaves as `BEAT_WIDTH / LANE_WIDTH` lane words, least significant word first.
  Idle fill covers whole beats, so the word alignment never shifts.
- `CDC=direct`: the source runs on the PARLIO clock, no storage. `CDC=async`: dual-clock
  FIFO of `FIFO_DEPTH` beats.
- With `PCLK=esp`, `ACLK` must keep running while the ESP32 clock is stopped, because it
  times the session reset. `SYS_MHZ` is its frequency.

## Clock source

| | `PCLK=fpga` | `PCLK=esp` |
|---|---|---|
| PARLIO clock | FPGA forwards it on `CLK` | ESP32 drives `PCLK` |
| Data launch | falling edge | rising (default) or falling edge |
| No payload ready | no clock pulse, nothing sent | zero beat, counted as underflow |
| Rate | FPGA oscillator | ESP32 crystal at both ends |
| Transport | `direct` (default) or `async` | `async` |

![Timing with the FPGA clock](timing-fpga-clock.drawio.svg)

With `PCLK=esp`, a clock stop longer than 40 µs starts a session: the transmitter and,
through `RST_N_session`, the stream source are reset for 2 µs. The first payload word
reaches the pins a fixed number of clock edges after the restart. `SESSION_SYNC` adds
one known beat at the start of each session.

![Session start with the ESP32 clock](timing-esp-session.drawio.svg)

## Make variables

| Variable | Values | Default |
|---|---|---|
| `LANE_WIDTH` | number of data lines | `8` |
| `BEAT_WIDTH` | `tdata` width, a multiple of `LANE_WIDTH`, at most 256 lane words | `8` |
| `PCLK` | `fpga`, `esp` | `fpga` |
| `CDC` | `direct`, `async` | `direct` for `fpga`, `async` for `esp` |
| `LAUNCH` | `falling`, `rising` (`esp` only, `fpga` is always falling) | `rising` for `esp` |
| `FIFO_DEPTH` | async FIFO depth, at least 2 | `16` |
| `SYS_MHZ` | `ACLK` frequency in MHz, session timer with `PCLK=esp` | `50` |
| `SESSION_SYNC` | session sync beat in hex digits, for example `5051`, empty for none | empty |

## Other FPGA families

Map the lane of `mkParlioTxTop` to I/O-cell registers so all lines switch together:

- `PCLK=fpga`: launch `lane_data` on the falling edge (output DDR, both inputs the word,
  inverted clock). Forward the clock through a DDR register with D0 = `lane_valid`, D1 = 0.
- `PCLK=esp`: `PCLK` on a global clock buffer, `lane_data` in an output DDR register on
  the rising edge (D0 = D1 = word).

## Resources

`mkParlioEcp5Top`, Yosys 0.55 `synth_ecp5`, `FIFO_DEPTH=16`, no `SESSION_SYNC`,
widths `LANE_WIDTH` / `BEAT_WIDTH`:

| Configuration | LUT4 | FF | CCU2C | DPR16X4 | ODDRX1F | DCCA |
|---|---|---|---|---|---|---|
| `PCLK=fpga CDC=direct`, 8 / 8 | 16 | 42 | 16 | 0 | 9 | 0 |
| `PCLK=fpga CDC=async`, 8 / 8 | 52 | 99 | 16 | 3 | 9 | 0 |
| `PCLK=esp`, 8 / 8 | 95 | 142 | 38 | 3 | 8 | 1 |
| `PCLK=esp`, 8 / 16 | 128 | 166 | 42 | 5 | 8 | 1 |
| `PCLK=esp`, 16 / 32 | 129 | 198 | 42 | 9 | 16 | 1 |

## Bluespec

```bsv
import Parlio :: *;

ParlioTxCfg_t#(16) cfg = parlio_tx_cfg(EspClock, Async);
cfg.session_sync = tagged Valid 16'h5051;

ParlioTx_ifc#(16, 8) i_tx <- mkParlioTx(cfg, clk_parlio, rst_parlio);
mkConnection(my_axis_master, i_tx.s_axis);
//i_tx.lane runs on clk_parlio
```

`ParlioEcp5` provides `mkParlioEcp5Pins` (`PCLK=fpga`) and `mkParlioEcp5Data` (`PCLK=esp`).

## ESP32 PARLIO RX settings

- Data width `LANE_WIDTH`, sampling on the rising edge.
- `PCLK=fpga`: external clock input. The clock pulses only for valid words, so end a
  transfer by length or end-of-frame, not by gaps.
- `PCLK=esp`: internal clock, output on the GPIO wired to `PCLK`. Idle beats are zero.
  Stop the clock for more than 40 µs to start a session.
- ESP-IDF v5.5.1 swaps the sample edge enums on the ESP32-C5: `PARLIO_SAMPLE_EDGE_NEG`
  samples the rising edge ([esp-idf#18012](https://github.com/espressif/esp-idf/issues/18012)).
