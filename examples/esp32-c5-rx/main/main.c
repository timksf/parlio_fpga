/*
 * PARLIO RX receiver for the Colorlight i5 transmitter example. Captures 32 KiB once per
 * second and checks it against the LFSR sequence the bitstream sends.
 *
 *   PCLK_ESP 0   the FPGA forwards the clock (make PCLK=fpga)
 *   PCLK_ESP 1   the C5 drives the clock on CLK_PIN (make PCLK=esp), RATE_HZ must divide 240 MHz
 */
#include <stdio.h>
#include <string.h>
#include "driver/parlio_rx.h"
#include "esp_heap_caps.h"
#include "esp_idf_version.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"

#define PCLK_ESP 0
#define RATE_HZ  10000000
#define BYTES    32768
#define CLK_PIN  23

#if ESP_IDF_VERSION != ESP_IDF_VERSION_VAL(5, 5, 1)
#warning "the sample edge below was checked with IDF v5.5.1 only"
#endif

static uint16_t lfsr_next(uint16_t state)
{
    return (state >> 1) ^ ((state & 1) ? 0xb400 : 0);
}

//state whose low bytes match the next 32 bytes, 0 if none
static uint16_t find_state(const uint8_t *buf)
{
    for (unsigned high = 0; high < 256; high++) {
        uint16_t state = (high << 8) | buf[0];
        uint16_t s = state;
        unsigned i;
        for (i = 0; i < 32 && buf[i] == (uint8_t)s; i++) s = lfsr_next(s);
        if (state && i == 32) return state;
    }
    return 0;
}

//with the FPGA clock the capture starts anywhere in the sequence. With the ESP32
//clock every capture is a new session, idle zeros come first and the sequence
//starts from state 1 at a fixed offset
static int find_start(const uint8_t *buf, uint16_t *state)
{
    for (int offset = 0; offset < 64; offset++) {
        *state = find_state(buf + offset);
        if (*state) return offset;
    }
    return -1;
}

static unsigned count_errors(const uint8_t *buf, unsigned start, uint16_t state)
{
    unsigned errors = 0;
    for (unsigned i = start; i < BYTES; i++) {
        errors += buf[i] != (uint8_t)state;
        state = lfsr_next(state);
    }
    return errors;
}

void app_main(void)
{
    uint8_t *buf = heap_caps_aligned_alloc(64, BYTES, MALLOC_CAP_DMA | MALLOC_CAP_INTERNAL);
    assert(buf);

    parlio_rx_unit_config_t unit_cfg = {
        .trans_queue_depth = 1,
        .max_recv_size     = BYTES,
        .data_width        = 8,
        .clk_src           = PCLK_ESP ? PARLIO_CLK_SRC_PLL_F240M : PARLIO_CLK_SRC_EXTERNAL,
        .ext_clk_freq_hz   = PCLK_ESP ? 0 : RATE_HZ,
        .exp_clk_freq_hz   = RATE_HZ,
        .clk_in_gpio_num   = PCLK_ESP ? -1 : CLK_PIN,
        .clk_out_gpio_num  = PCLK_ESP ? CLK_PIN : -1,
        .valid_gpio_num    = -1,
        .data_gpio_nums    = {0, 1, 4, 5, 24, 8, 9, 10},
        .flags.free_clk    = 1,
    };
    parlio_rx_soft_delimiter_config_t delim_cfg = {
        //IDF v5.5.1 swaps the edge enums on the C5, NEG samples the rising edge
        //https://github.com/espressif/esp-idf/issues/18012
        .sample_edge    = PARLIO_SAMPLE_EDGE_NEG,
        .bit_pack_order = PARLIO_BIT_PACK_ORDER_LSB,
        .eof_data_len   = BYTES,
    };
    parlio_receive_config_t recv_cfg = {};

    while (1) {
        //a new unit per capture, IDF v5.5.1 otherwise leaves 16 stale bytes in the FIFO.
        //With PCLK_ESP this also stops the clock, so every capture is a new session
        parlio_rx_unit_handle_t unit;
        parlio_rx_delimiter_handle_t delim;
        ESP_ERROR_CHECK(parlio_new_rx_unit(&unit_cfg, &unit));
        ESP_ERROR_CHECK(parlio_new_rx_soft_delimiter(&delim_cfg, &delim));
        ESP_ERROR_CHECK(parlio_rx_unit_enable(unit, true));
        recv_cfg.delimiter = delim;

        memset(buf, 0, BYTES);
        ESP_ERROR_CHECK(parlio_rx_soft_delimiter_start_stop(unit, delim, true));
        ESP_ERROR_CHECK(parlio_rx_unit_receive(unit, buf, BYTES, &recv_cfg));
        esp_err_t err = parlio_rx_unit_wait_all_done(unit, 1000);
        ESP_ERROR_CHECK(parlio_rx_soft_delimiter_start_stop(unit, delim, false));

        ESP_ERROR_CHECK(parlio_rx_unit_disable(unit));
        ESP_ERROR_CHECK(parlio_del_rx_delimiter(delim));
        ESP_ERROR_CHECK(parlio_del_rx_unit(unit));

        if (err != ESP_OK) {
            printf("timeout, is the FPGA running?\n");
        } else {
            uint16_t state;
            int start = find_start(buf, &state);
            if (start < 0) printf("no LFSR sequence, first bytes %02x %02x %02x %02x\n", buf[0], buf[1], buf[2], buf[3]);
            else           printf("offset %d, state 0x%04x, %u errors in %u bytes\n",
                                  start, state, count_errors(buf, start, state), BYTES - start);
        }
        vTaskDelay(pdMS_TO_TICKS(1000));
    }
}
