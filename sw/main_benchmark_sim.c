/**
 * MicroBlaze Bare-Metal Benchmark (Vivado xsim Fast-Print Edition)
 * Pure Software vs. HW/SW Co-design for Ascon NIST SP 800-232 (All 4 Modes)
 *
 * Designed specifically for cycle-accurate RTL co-simulation in Vivado xsim
 * (without needing a physical FPGA board):
 *   - Uses Xilinx AXI Timer v2.0 @ 0x41C0_0000 for exact 100 MHz cycle counts
 *   - Writes output characters directly to AXI Uartlite TX_FIFO (0x4060_0004)
 *     without polling baud-9600 TX_FULL; tb_soc_benchmark.sv snoops the AXI bus
 *     and prints instantly to the Vivado Tcl Console (0 UART wait cycles!).
 *   - Sends EOT (0x04) at the end so tb_soc_benchmark.sv calls $finish cleanly.
 *
 * Usage in Vitis 2025.1.1:
 *   Copy sw/ascon_axil_driver.h, sw/ascon_sw_ref.h, and sw/main_benchmark_sim.c
 *   into your Vitis Application src/ folder, set Optimization = -O2, and Build.
 */

#include <stdint.h>
#include <stddef.h>
#include <string.h>
#include "xparameters.h"
#include "ascon_axil_driver.h"
#include "ascon_sw_ref.h"

/* -------------------------------------------------------------------------- */
/* 1. Hardware Base Addresses (Vitis Classic & Vitis Unified 2025.1 SDT)      */
/* -------------------------------------------------------------------------- */
#if defined(XPAR_ASCON_SP800_232_AXIL_0_BASEADDR)
  #define ASCON_BASE XPAR_ASCON_SP800_232_AXIL_0_BASEADDR
#elif defined(XPAR_ASCON_AXIL_WRAPPER_0_BASEADDR)
  #define ASCON_BASE XPAR_ASCON_AXIL_WRAPPER_0_BASEADDR
#else
  #define ASCON_BASE 0x00010000U
#endif

#if defined(XPAR_AXI_TIMER_0_BASEADDR)
  #define TIMER_BASE XPAR_AXI_TIMER_0_BASEADDR
#elif defined(XPAR_XTMRCTR_0_BASEADDR)
  #define TIMER_BASE XPAR_XTMRCTR_0_BASEADDR
#else
  #define TIMER_BASE 0x41C00000U
#endif

#if defined(XPAR_AXI_UARTLITE_0_BASEADDR)
  #define UART_BASE  XPAR_AXI_UARTLITE_0_BASEADDR
#elif defined(XPAR_XUARTLITE_0_BASEADDR)
  #define UART_BASE  XPAR_XUARTLITE_0_BASEADDR
#else
  #define UART_BASE  0x40600000U
#endif

#define SYS_CLK_MHZ  100U

/* -------------------------------------------------------------------------- */
/* 2. Zero-Wait Simulation Console Output (Snooped by tb_soc_benchmark.sv)    */
/* -------------------------------------------------------------------------- */
#define UART_REG_TX_FIFO 0x04U

static inline void sim_putc(char c) {
    *(volatile uint32_t *)((uintptr_t)UART_BASE + UART_REG_TX_FIFO) = (uint32_t)(uint8_t)c;
}

static void sim_puts(const char *s) {
    while (*s) {
        sim_putc(*s++);
    }
}

static void sim_put_pad_str(const char *s, int width) {
    int len = 0;
    while (s[len]) {
        sim_putc(s[len]);
        len++;
    }
    while (len < width) {
        sim_putc(' ');
        len++;
    }
}

static void sim_put_u32_pad(uint32_t v, int width) {
    char buf[12];
    int n = 0;
    if (v == 0U) {
        buf[n++] = '0';
    } else {
        while (v > 0U) {
            buf[n++] = (char)('0' + (v % 10U));
            v /= 10U;
        }
    }
    for (int i = n; i < width; ++i) sim_putc(' ');
    for (int i = n - 1; i >= 0; --i) sim_putc(buf[i]);
}

static void sim_put_fixed2(uint32_t v_x100, int int_width) {
    uint32_t ip = v_x100 / 100U;
    uint32_t fp = v_x100 % 100U;
    sim_put_u32_pad(ip, int_width);
    sim_putc('.');
    sim_putc((char)('0' + (fp / 10U)));
    sim_putc((char)('0' + (fp % 10U)));
}

static void sim_put_hex32(uint32_t v) {
    static const char HEX[] = "0123456789ABCDEF";
    sim_puts("0x");
    for (int i = 7; i >= 0; --i) {
        sim_putc(HEX[(v >> (i * 4)) & 0xFU]);
    }
}

/* -------------------------------------------------------------------------- */
/* 3. Direct Register Driver for Xilinx AXI Timer v2.0 (PG079)                */
/* -------------------------------------------------------------------------- */
#define TMR_REG_TCSR0   0x00U
#define TMR_REG_TLR0    0x04U
#define TMR_REG_TCR0    0x08U

#define TMR_CSR_ARHT0   (1U << 4)
#define TMR_CSR_LOAD0   (1U << 5)
#define TMR_CSR_ENT0    (1U << 7)
#define TMR_CSR_T0INT   (1U << 8)

static inline void tmr_wr32(uint32_t off, uint32_t val) {
    *(volatile uint32_t *)((uintptr_t)TIMER_BASE + off) = val;
}

static inline uint32_t tmr_rd32(uint32_t off) {
    return *(volatile uint32_t *)((uintptr_t)TIMER_BASE + off);
}

static uint32_t g_tmr_overhead = 0U;

static int timer_init_and_calibrate(void) {
    tmr_wr32(TMR_REG_TLR0,  0x00000000U);
    tmr_wr32(TMR_REG_TCSR0, TMR_CSR_LOAD0 | TMR_CSR_T0INT);
    tmr_wr32(TMR_REG_TCSR0, TMR_CSR_ENT0  | TMR_CSR_ARHT0);

    uint32_t c0 = tmr_rd32(TMR_REG_TCR0);
    for (volatile int k = 0; k < 16; ++k) {}
    uint32_t c1 = tmr_rd32(TMR_REG_TCR0);
    if (c1 <= c0) return -1;

    uint32_t sum = 0U;
    for (int i = 0; i < 8; ++i) {
        uint32_t t0 = tmr_rd32(TMR_REG_TCR0);
        uint32_t t1 = tmr_rd32(TMR_REG_TCR0);
        sum += (t1 - t0);
    }
    g_tmr_overhead = sum / 8U;
    return 0;
}

static inline void timer_restart(void) {
    tmr_wr32(TMR_REG_TLR0,  0x00000000U);
    tmr_wr32(TMR_REG_TCSR0, TMR_CSR_LOAD0 | TMR_CSR_T0INT);
    tmr_wr32(TMR_REG_TCSR0, TMR_CSR_ENT0  | TMR_CSR_ARHT0);
}

static inline uint32_t timer_elapsed(uint32_t t_start, uint32_t t_end) {
    uint32_t raw = t_end - t_start;
    return (raw > g_tmr_overhead) ? (raw - g_tmr_overhead) : 1U;
}

/* -------------------------------------------------------------------------- */
/* 4. Static Buffers (fits comfortably in 64 KB BRAM)                         */
/* -------------------------------------------------------------------------- */
#define MAX_SIM_LEN 256U

static uint8_t g_in[MAX_SIM_LEN];
static uint8_t g_sw_out[MAX_SIM_LEN];
static uint8_t g_hw_out[MAX_SIM_LEN];

static const uint8_t g_key[16] = {
    0x00,0x01,0x02,0x03,0x04,0x05,0x06,0x07,
    0x08,0x09,0x0A,0x0B,0x0C,0x0D,0x0E,0x0F
};
static const uint8_t g_nonce[16] = {
    0x10,0x11,0x12,0x13,0x14,0x15,0x16,0x17,
    0x18,0x19,0x1A,0x1B,0x1C,0x1D,0x1E,0x1F
};
static const uint8_t g_ad[16] = "Artix7-Bench-AD!";
static const uint8_t g_z[10]  = "SoC-Artix7";

static uint32_t estimate_raw_core_cycles(int mode_id, size_t nbytes) {
    if (mode_id == 0 || mode_id == 1) {
        uint32_t msg_blks = (uint32_t)(nbytes / 16U) + 1U;
        return 58U + msg_blks * 12U;
    } else if (mode_id == 2 || mode_id == 3) {
        uint32_t msg_blks = (uint32_t)(nbytes / 8U) + 1U;
        return 56U + msg_blks * 14U;
    } else {
        uint32_t msg_blks = (uint32_t)(nbytes / 8U) + 1U;
        return 98U + msg_blks * 14U;
    }
}

static void print_row(const char *mode_name, size_t nbytes,
                      uint32_t sw_cyc, uint32_t hw_cyc, uint32_t core_cyc, int ok) {
    uint32_t sw_cpb_x100 = (uint32_t)(((uint64_t)sw_cyc * 100ULL) / (uint64_t)nbytes);
    uint32_t hw_cpb_x100 = (uint32_t)(((uint64_t)hw_cyc * 100ULL) / (uint64_t)nbytes);

    uint64_t bits_mhz_x100 = (uint64_t)nbytes * 8ULL * (uint64_t)SYS_CLK_MHZ * 100ULL;
    uint32_t sw_mbps_x100 = (uint32_t)(bits_mhz_x100 / (uint64_t)sw_cyc);
    uint32_t hw_mbps_x100 = (uint32_t)(bits_mhz_x100 / (uint64_t)hw_cyc);
    uint32_t sp_x100      = (uint32_t)(((uint64_t)sw_cyc * 100ULL) / (uint64_t)hw_cyc);

    sim_put_pad_str(mode_name, 12);
    sim_puts(" | "); sim_put_u32_pad((uint32_t)nbytes, 4);
    sim_puts(" | "); sim_put_u32_pad(sw_cyc, 9);
    sim_puts(" | "); sim_put_u32_pad(hw_cyc, 7);
    sim_puts(" | "); sim_put_u32_pad(core_cyc, 5);
    sim_puts(" | "); sim_put_fixed2(sw_cpb_x100, 5);
    sim_puts(" | "); sim_put_fixed2(hw_cpb_x100, 4);
    sim_puts(" | "); sim_put_fixed2(sw_mbps_x100, 3);
    sim_puts(" | "); sim_put_fixed2(hw_mbps_x100, 4);
    sim_puts(" | "); sim_put_fixed2(sp_x100, 4); sim_putc('x');
    sim_puts(" | "); sim_puts(ok ? "OK\n" : "ERR\n");
}

int main(void) {
    uint32_t ver = ascon_rd32(ASCON_BASE, ASCON_REG_VERSION);

    sim_puts("\n=====================================================================================================\n");
    sim_puts("  ASCON NIST SP 800-232 BENCHMARK (Vivado xsim RTL Co-Sim): PURE SW vs. HW/SW CO-DESIGN @ 100 MHz\n");
    sim_puts("  Ascon IP Version: "); sim_put_hex32(ver);
    sim_puts("  |  Timer Base: "); sim_put_hex32((uint32_t)TIMER_BASE);
    sim_puts("\n=====================================================================================================\n");

    if (ver != 0xA5C00232U || timer_init_and_calibrate() != 0) {
        sim_puts("[ERROR] Hardware init failed! Check ASCON_BASE / TIMER_BASE.\n");
        sim_putc(0x04);
        return -1;
    }

    sim_puts("[INFO] AXI Timer calibrated (read overhead = ");
    sim_put_u32_pad(g_tmr_overhead, 1);
    sim_puts(" cycles).\n\n");

    for (size_t i = 0; i < MAX_SIM_LEN; ++i) {
        g_in[i] = (uint8_t)((i * 37U + 0x5AU) & 0xFFU);
    }

    static const size_t SIZES[] = { 16U, 64U, 256U };
    const size_t NUM_SIZES = sizeof(SIZES) / sizeof(SIZES[0]);
    int total_errs = 0;

    sim_puts("Mode         | Byte | SW Cycles | HWSW Cy | RTL C |  SW CpB  | HWSW CpB| SW Mbps|HWSW Mbps| Speedup |Chk\n");
    sim_puts("-------------+------+-----------+---------+-------+----------+---------+--------+---------+---------+---\n");

    /* 1. AEAD128 Encrypt */
    for (size_t s = 0; s < NUM_SIZES; ++s) {
        size_t len = SIZES[s];
        uint8_t tag_sw[16], tag_hw[16];

        timer_restart();
        uint32_t t0 = tmr_rd32(TMR_REG_TCR0);
        ascon_sw_aead128_encrypt(g_key, g_nonce, g_ad, 16U, g_in, len, g_sw_out, tag_sw);
        uint32_t t1 = tmr_rd32(TMR_REG_TCR0);
        uint32_t sw_cyc = timer_elapsed(t0, t1);

        timer_restart();
        t0 = tmr_rd32(TMR_REG_TCR0);
        ascon_aead128_encrypt(ASCON_BASE, g_key, g_nonce, g_ad, 16U, g_in, len, g_hw_out, tag_hw);
        t1 = tmr_rd32(TMR_REG_TCR0);
        uint32_t hw_cyc = timer_elapsed(t0, t1);

        int ok = (memcmp(g_sw_out, g_hw_out, len) == 0) && (memcmp(tag_sw, tag_hw, 16U) == 0);
        if (!ok) total_errs++;
        print_row("AEAD128-Enc", len, sw_cyc, hw_cyc, estimate_raw_core_cycles(0, len), ok);
    }
    sim_puts("-------------+------+-----------+---------+-------+----------+---------+--------+---------+---------+---\n");

    /* 2. AEAD128 Decrypt */
    for (size_t s = 0; s < NUM_SIZES; ++s) {
        size_t len = SIZES[s];
        uint8_t tag_ref[16];
        ascon_aead128_encrypt(ASCON_BASE, g_key, g_nonce, g_ad, 16U, g_in, len, g_hw_out, tag_ref);

        timer_restart();
        uint32_t t0 = tmr_rd32(TMR_REG_TCR0);
        int auth_sw = ascon_sw_aead128_decrypt(g_key, g_nonce, g_ad, 16U, g_hw_out, len, tag_ref, g_sw_out);
        uint32_t t1 = tmr_rd32(TMR_REG_TCR0);
        uint32_t sw_cyc = timer_elapsed(t0, t1);
        int sw_pt_ok = (memcmp(g_sw_out, g_in, len) == 0);

        timer_restart();
        t0 = tmr_rd32(TMR_REG_TCR0);
        int auth_hw = ascon_aead128_decrypt(ASCON_BASE, g_key, g_nonce, g_ad, 16U, g_hw_out, len, tag_ref, g_sw_out);
        t1 = tmr_rd32(TMR_REG_TCR0);
        uint32_t hw_cyc = timer_elapsed(t0, t1);

        int ok = sw_pt_ok && (auth_sw == 1) && (auth_hw == 1) && (memcmp(g_sw_out, g_in, len) == 0);
        if (!ok) total_errs++;
        print_row("AEAD128-Dec", len, sw_cyc, hw_cyc, estimate_raw_core_cycles(1, len), ok);
    }
    sim_puts("-------------+------+-----------+---------+-------+----------+---------+--------+---------+---------+---\n");

    /* 3. Hash256 */
    for (size_t s = 0; s < NUM_SIZES; ++s) {
        size_t len = SIZES[s];
        uint8_t dig_sw[32], dig_hw[32];

        timer_restart();
        uint32_t t0 = tmr_rd32(TMR_REG_TCR0);
        ascon_sw_hash256(g_in, len, dig_sw);
        uint32_t t1 = tmr_rd32(TMR_REG_TCR0);
        uint32_t sw_cyc = timer_elapsed(t0, t1);

        timer_restart();
        t0 = tmr_rd32(TMR_REG_TCR0);
        ascon_hash256(ASCON_BASE, g_in, len, dig_hw);
        t1 = tmr_rd32(TMR_REG_TCR0);
        uint32_t hw_cyc = timer_elapsed(t0, t1);

        int ok = (memcmp(dig_sw, dig_hw, 32U) == 0);
        if (!ok) total_errs++;
        print_row("Hash256", len, sw_cyc, hw_cyc, estimate_raw_core_cycles(2, len), ok);
    }
    sim_puts("-------------+------+-----------+---------+-------+----------+---------+--------+---------+---------+---\n");

    /* 4. XOF128 */
    for (size_t s = 0; s < NUM_SIZES; ++s) {
        size_t len = SIZES[s];
        uint8_t x_sw[32], x_hw[32];

        timer_restart();
        uint32_t t0 = tmr_rd32(TMR_REG_TCR0);
        ascon_sw_xof128(g_in, len, x_sw, 32U);
        uint32_t t1 = tmr_rd32(TMR_REG_TCR0);
        uint32_t sw_cyc = timer_elapsed(t0, t1);

        timer_restart();
        t0 = tmr_rd32(TMR_REG_TCR0);
        ascon_xof128(ASCON_BASE, g_in, len, x_hw, 32U);
        t1 = tmr_rd32(TMR_REG_TCR0);
        uint32_t hw_cyc = timer_elapsed(t0, t1);

        int ok = (memcmp(x_sw, x_hw, 32U) == 0);
        if (!ok) total_errs++;
        print_row("XOF128", len, sw_cyc, hw_cyc, estimate_raw_core_cycles(3, len), ok);
    }
    sim_puts("-------------+------+-----------+---------+-------+----------+---------+--------+---------+---------+---\n");

    /* 5. CXOF128 */
    for (size_t s = 0; s < NUM_SIZES; ++s) {
        size_t len = SIZES[s];
        uint8_t c_sw[32], c_hw[32];

        timer_restart();
        uint32_t t0 = tmr_rd32(TMR_REG_TCR0);
        ascon_sw_cxof128(g_z, sizeof(g_z), g_in, len, c_sw, 32U);
        uint32_t t1 = tmr_rd32(TMR_REG_TCR0);
        uint32_t sw_cyc = timer_elapsed(t0, t1);

        timer_restart();
        t0 = tmr_rd32(TMR_REG_TCR0);
        ascon_cxof128(ASCON_BASE, g_z, sizeof(g_z), g_in, len, c_hw, 32U);
        t1 = tmr_rd32(TMR_REG_TCR0);
        uint32_t hw_cyc = timer_elapsed(t0, t1);

        int ok = (memcmp(c_sw, c_hw, 32U) == 0);
        if (!ok) total_errs++;
        print_row("CXOF128", len, sw_cyc, hw_cyc, estimate_raw_core_cycles(4, len), ok);
    }

    sim_puts("=====================================================================================================\n");
    if (total_errs == 0) {
        sim_puts("  BENCHMARK COMPLETE: 15/15 SW vs. HW CROSS-CHECKS PASSED (0 ERRORS)!\n");
    } else {
        sim_puts("  BENCHMARK FINISHED WITH MISMATCHES!\n");
    }
    sim_puts("=====================================================================================================\n");

    /* Signal tb_soc_benchmark.sv to stop simulation cleanly */
    sim_putc(0x04);
    while (1) {}
    return total_errs;
}
