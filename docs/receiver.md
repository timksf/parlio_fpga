# Receiver

![Receiver block diagram](rx-block-diagram.drawio.svg)

`mkParlioRx` takes the bus from an ESP32 PARLIO TX, which drives the clock and the data
lines. Pins and wiring are those of the transmitter with `PCLK=esp`. Load the receiver
bitstream before the ESP32 transmits, otherwise both sides drive the data lines.

- The ECP5 adapter samples every line in an `IDDRX1F` at both edges and passes the
  `SAMPLE` edge to the lane. The ESP32 launches on the other edge.
- A clock stop longer than 40 µs resets the receiver for 2 µs. The ESP32 TX stops its
  clock by disabling or deleting its unit.
- After the reset the last `BEAT_WIDTH / LANE_WIDTH` lane words are compared with
  `SESSION_SYNC` every cycle. From the first match on, every lane word is payload, packed
  least significant word first. The first beat of a session carries `tuser[0]`. The sync
  must differ from the idle words.
- The ESP32-C5 PARLIO TX gates the clock and takes its valid signal from the most
  significant data line, so with 8 data bits the framing has to be in-band.
- A beat that finds the output full is dropped and counted in `overflows`.

Per session the sender sends:

1. At least 6 idle words. The PARLIO reset releases two edges after the restart, and
   the input registers still hold a word from before the stop.
2. `SESSION_SYNC`, least significant word first (`5051` with 16-bit beats on 8 lines is
   the bytes `51 50`).
3. The payload and at least two more words, because the last two words stay in the input
   registers when the clock stops. A trailing partial beat is dropped.

| Verilog port | Dir | Clock domain | Description |
|---|---|---|---|
| `ACLK`, `ARESETN` | in | | stream clock and active-low reset. `ACLK` keeps running while the ESP32 clock is stopped |
| `M_AXIS_tvalid`, `M_AXIS_tdata`, `M_AXIS_tuser`, `M_AXIS_tready` | out, out, out, in | ACLK | `BEAT_WIDTH` bits, `tuser[0]` on the first beat of a session |
| `overflows` | out | PARLIO | dropped beats, 32 bits, saturating, cleared by the session reset |
| `locked` | out | PARLIO | the session sync was found |
| `session_stopped` | out | ACLK | the ESP32 clock is stopped |
| `RST_N_session` | out | ACLK | low for 2 µs at each session start, resets the stream sink |
| `PCLK` | in | | PARLIO clock from the ESP32 |
| `DATA`, or `lane_data` | in | PARLIO | pins (`mkParlioEcp5RxTop`) or the sampled lane word (`mkParlioRxTop`) |

## Make variables

`make verilog-rx` takes `LANE_WIDTH`, `BEAT_WIDTH`, `FIFO_DEPTH` and `SYS_MHZ` as the
[transmitter](transmitter.md#make-variables), plus:

| Variable | Values | Default |
|---|---|---|
| `SESSION_SYNC` | session sync beat in hex digits, required | |
| `SAMPLE` | `rising`, `falling` | `rising` |

## Resources

`mkParlioEcp5RxTop`, Yosys 0.55 `synth_ecp5`, `FIFO_DEPTH=16`, widths `LANE_WIDTH` / `BEAT_WIDTH`:

| Configuration | LUT4 | FF | CCU2C | DPR16X4 | IDDRX1F | DCCA |
|---|---|---|---|---|---|---|
| 8 / 8 | 116 | 153 | 42 | 3 | 8 | 1 |
| 8 / 16 | 126 | 177 | 42 | 5 | 8 | 1 |
| 16 / 32 | 151 | 217 | 42 | 9 | 16 | 1 |

## Bluespec

```bsv
import Parlio     :: *;
import ParlioEcp5 :: *;

ParlioRxCfg_t#(16)   cfg    =  parlio_rx_cfg('h5051);
ParlioRx_ifc#(16, 8) i_rx   <- mkParlioRx(cfg, clk_parlio, rst_parlio, reset_by rst_session);
ParlioRxPins_ifc#(8) i_pins <- mkParlioEcp5Lane(cfg.sample, i_rx.lane, clocked_by clk_parlio, reset_by rst_parlio);
mkConnection(i_rx.m_axis, my_axis_slave);
```

`mkParlioRxClocking` in `src/ParlioRxTop.bsv` builds the session reset around it.
