/**
 * MicroBlaze Bare-Metal Benchmark: Pure Software vs. HW/SW Co-design
 * Unified 4-Mode Ascon NIST SP 800-232 on Artix-7 (100 MHz System Clock)
 *
 * Measures exact hardware clock cycles via Xilinx AXI Timer v2.0 (PG079)
 * across all 4 modes and payload sizes (16 B, 64 B, 256 B, 1024 B, 4096 B),
 * cross-verifying Output_SW == Output_HW on every run.
 *
 * Usage in AMD/Xilinx Vitis:
 *   Copy sw/ascon_axil_driver.h, sw/ascon_sw_ref.h, and sw/main_benchmark.c
 *   into your Vitis Application src/ folder (replace main.c / main_demo.c)
 *   and build with Optimization Level -O2.
 */

#include <stdint.h>
#include <stddef.h>
#include <string.h>
#include "xparameters.h"
#include "xil_printf.h"
#include "ascon_axil_driver.h"
#include "ascon_sw_ref.h"

/* -------------------------------------------------------------------------- */
/* 1. Auto-detect Hardware Base Addresses (Vitis Classic & Vitis Unified SDT) */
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

#if defined(XPAR_CPU_CORE_CLOCK_FREQ_HZ)
  #define SYS_CLK_MHZ (XPAR_CPU_CORE_CLOCK_FREQ_HZ / 1000000U)
#else
  #define SYS_CLK_MHZ 100U
#endif

/* -------------------------------------------------------------------------- */
/* 2. Minimal Direct Register Driver for Xilinx AXI Timer v2.0 (PG079)        */
/* -------------------------------------------------------------------------- */
#define TMR_REG_TCSR0   0x00U
#define TMR_REG_TLR0    0x04U
#define TMR_REG_TCR0    0x08U

#define TMR_CSR_ARHT0   (1U << 4)  /* Auto-reload on wraparound */
#define TMR_CSR_LOAD0   (1U << 5)  /* Load TLR0 into TCR0       */
#define TMR_CSR_ENT0    (1U << 7)  /* Enable Timer 0 (Up-count) */
#define TMR_CSR_T0INT   (1U << 8)  /* Clear interrupt flag      */

static inline void tmr_wr32(uint32_t off, uint32_t val) {
    *(volatile uint32_t *)((uintptr_t)TIMER_BASE + off) = val;
}

static inline uint32_t tmr_rd32(uint32_t off) {
    return *(volatile uint32_t *)((uintptr_t)TIMER_BASE + off);
}

static uint32_t g_tmr_overhead = 0U;

static int timer_init_and_calibrate(void) {
    /* Reset counter to 0 and start free-running 32-bit up-counter */
    tmr_wr32(TMR_REG_TLR0,  0x00000000U);
    tmr_wr32(TMR_REG_TCSR0, TMR_CSR_LOAD0 | TMR_CSR_T0INT);
    tmr_wr32(TMR_REG_TCSR0, TMR_CSR_ENT0  | TMR_CSR_ARHT0);

    uint32_t c0 = tmr_rd32(TMR_REG_TCR0);
    for (volatile int k = 0; k < 64; ++k) {}
    uint32_t c1 = tmr_rd32(TMR_REG_TCR0);
    if (c1 <= c0) {
        return -1; /* Timer is not ticking */
    }

    /* Measure back-to-back read overhead (average of 16 samples) */
    uint32_t sum = 0U;
    for (int i = 0; i < 16; ++i) {
        uint32_t t0 = tmr_rd32(TMR_REG_TCR0);
        uint32_t t1 = tmr_rd32(TMR_REG_TCR0);
        sum += (t1 - t0);
    }
    g_tmr_overhead = sum / 16U;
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
/* 3. Static Benchmark Buffers (12 KB total -> fits easily in 64 KB BRAM)     */
/* -------------------------------------------------------------------------- */
#define MAX_BENCH_LEN 4096U

static uint8_t g_in[MAX_BENCH_LEN];
static uint8_t g_sw_out[MAX_BENCH_LEN];
static uint8_t g_hw_out[MAX_BENCH_LEN];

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

/* Theoretical raw Ascon RTL core cycle estimate (UROL=1, excluding AXI CPU overhead) */
static uint32_t estimate_raw_core_cycles(int mode_id, size_t nbytes) {
    if (mode_id == 0 || mode_id == 1) {
        /* AEAD128: key(4) + nonce(4) + init(12) + AD_16B(12+8+1) + dom_sep(1) + msg + final(12) + tag(4) */
        uint32_t msg_blks = (uint32_t)(nbytes / 16U) + 1U;
        return 58U + msg_blks * 12U;
    } else if (mode_id == 2) {
        /* Hash256: init(12) + msg_blks*(2+12) + squeeze_32B(8 + 3*12) */
        uint32_t msg_blks = (uint32_t)(nbytes / 8U) + 1U;
        return 56U + msg_blks * 14U;
    } else if (mode_id == 3) {
        /* XOF128 (32B out): same datapath cost as Hash256 for 32B output */
        uint32_t msg_blks = (uint32_t)(nbytes / 8U) + 1U;
        return 56U + msg_blks * 14U;
    } else {
        /* CXOF128 (Z=10B -> 3 blocks of 64b = 3*14 cycles, 32B out) */
        uint32_t msg_blks = (uint32_t)(nbytes / 8U) + 1U;
        return 98U + msg_blks * 14U;
    }
}

/* Integer fixed-point table row printer (no float printf bloat!) */
static void print_row(const char *mode_name, size_t nbytes,
                      uint32_t sw_cyc, uint32_t hw_cyc, uint32_t core_cyc, int ok) {
    /* Cycles/Byte * 100 */
    uint32_t sw_cpb_x100 = (uint32_t)(((uint64_t)sw_cyc * 100ULL) / (uint64_t)nbytes);
    uint32_t hw_cpb_x100 = (uint32_t)(((uint64_t)hw_cyc * 100ULL) / (uint64_t)nbytes);

    /* Throughput (Mbps) * 100 = (8 * nbytes * SYS_CLK_MHZ * 100) / cycles */
    uint64_t bits_mhz_x100 = (uint64_t)nbytes * 8ULL * (uint64_t)SYS_CLK_MHZ * 100ULL;
    uint32_t sw_mbps_x100 = (uint32_t)(bits_mhz_x100 / (uint64_t)sw_cyc);
    uint32_t hw_mbps_x100 = (uint32_t)(bits_mhz_x100 / (uint64_t)hw_cyc);

    /* Speedup (SW / HW) * 100 */
    uint32_t sp_x100 = (uint32_t)(((uint64_t)sw_cyc * 100ULL) / (uint64_t)hw_cyc);

    xil_printf("%-12s | %5u | %10u | %8u | %6u | %4u.%02u | %4u.%02u | %3u.%02u | %4u.%02u | %4u.%02ux | %s\r\n",
               mode_name,
               (unsigned)nbytes,
               (unsigned)sw_cyc,
               (unsigned)hw_cyc,
               (unsigned)core_cyc,
               (unsigned)(sw_cpb_x100 / 100U), (unsigned)(sw_cpb_x100 % 100U),
               (unsigned)(hw_cpb_x100 / 100U), (unsigned)(hw_cpb_x100 % 100U),
               (unsigned)(sw_mbps_x100 / 100U), (unsigned)(sw_mbps_x100 % 100U),
               (unsigned)(hw_mbps_x100 / 100U), (unsigned)(hw_mbps_x100 % 100U),
               (unsigned)(sp_x100 / 100U), (unsigned)(sp_x100 % 100U),
               ok ? "OK" : "ERR");
}

int main(void) {
    uint32_t ver = ascon_rd32(ASCON_BASE, ASCON_REG_VERSION);

    xil_printf("\r\n========================================================================================================\r\n");
    xil_printf("  ASCON NIST SP 800-232 BENCHMARK: PURE SOFTWARE vs. HW/SW CO-DESIGN (MicroBlaze @ %u MHz)\r\n",
               (unsigned)SYS_CLK_MHZ);
    xil_printf("  Ascon IP Base: 0x%08X (Ver: 0x%08X)  |  AXI Timer Base: 0x%08X\r\n",
               (unsigned)ASCON_BASE, (unsigned)ver, (unsigned)TIMER_BASE);
    xil_printf("========================================================================================================\r\n");

    if (ver != 0xA5C00232U) {
        xil_printf("[ERROR] Ascon IP Version mismatch (got 0x%08X, expected 0xA5C00232)!\r\n", (unsigned)ver);
        return -1;
    }

    if (timer_init_and_calibrate() != 0) {
        xil_printf("[ERROR] AXI Timer at 0x%08X is not counting! Check Block Design connection.\r\n",
                   (unsigned)TIMER_BASE);
        return -1;
    }
    xil_printf("[INFO] AXI Timer calibrated successfully (read overhead = %u cycles).\r\n\r\n",
               (unsigned)g_tmr_overhead);

    /* Fill deterministic input payload */
    for (size_t i = 0; i < MAX_BENCH_LEN; ++i) {
        g_in[i] = (uint8_t)((i * 37U + 0x5AU) & 0xFFU);
    }

    static const size_t SIZES[] = { 16U, 64U, 256U, 1024U, 4096U };
    const size_t NUM_SIZES = sizeof(SIZES) / sizeof(SIZES[0]);
    int total_errs = 0;

    xil_printf("Mode         | Bytes |  SW Cycles | HWSW Cyc | RTL Cyc|  SW CpB | HWSW CpB|SW Mbps |HWSW Mbps| Speedup  |Chk\r\n");
    xil_printf("-------------+-------+------------+----------+--------+---------+---------+--------+---------+----------+---\r\n");

    /* ---------------------------------------------------------------------- */
    /* Mode 1: Ascon-AEAD128 Encrypt (AD = 16B, PT = 16B..4096B)              */
    /* ---------------------------------------------------------------------- */
    for (size_t s = 0; s < NUM_SIZES; ++s) {
        size_t len = SIZES[s];
        uint8_t tag_sw[16], tag_hw[16];
        unsigned int reps = (len <= 256U) ? 4U : 1U;

        timer_restart();
        uint32_t t0 = tmr_rd32(TMR_REG_TCR0);
        for (unsigned int r = 0; r < reps; ++r) {
            ascon_sw_aead128_encrypt(g_key, g_nonce, g_ad, 16U, g_in, len, g_sw_out, tag_sw);
        }
        uint32_t t1 = tmr_rd32(TMR_REG_TCR0);
        uint32_t sw_cyc = timer_elapsed(t0, t1) / reps;

        timer_restart();
        t0 = tmr_rd32(TMR_REG_TCR0);
        for (unsigned int r = 0; r < reps; ++r) {
            ascon_aead128_encrypt(ASCON_BASE, g_key, g_nonce, g_ad, 16U, g_in, len, g_hw_out, tag_hw);
        }
        t1 = tmr_rd32(TMR_REG_TCR0);
        uint32_t hw_cyc = timer_elapsed(t0, t1) / reps;

        int ok = (memcmp(g_sw_out, g_hw_out, len) == 0) && (memcmp(tag_sw, tag_hw, 16U) == 0);
        if (!ok) total_errs++;
        print_row("AEAD128-Enc", len, sw_cyc, hw_cyc, estimate_raw_core_cycles(0, len), ok);
    }
    xil_printf("-------------+-------+------------+----------+--------+---------+---------+--------+---------+----------+---\r\n");

    /* ---------------------------------------------------------------------- */
    /* Mode 2: Ascon-AEAD128 Decrypt + Tag Verify (AD = 16B, CT = 16B..4096B) */
    /* ---------------------------------------------------------------------- */
    for (size_t s = 0; s < NUM_SIZES; ++s) {
        size_t len = SIZES[s];
        uint8_t tag_ref[16];
        unsigned int reps = (len <= 256U) ? 4U : 1U;

        /* Pre-encrypt once using HW IP to obtain valid ciphertext (in g_hw_out) and tag */
        ascon_aead128_encrypt(ASCON_BASE, g_key, g_nonce, g_ad, 16U, g_in, len, g_hw_out, tag_ref);

        int auth_sw = 0, auth_hw = 0;
        timer_restart();
        uint32_t t0 = tmr_rd32(TMR_REG_TCR0);
        for (unsigned int r = 0; r < reps; ++r) {
            auth_sw = ascon_sw_aead128_decrypt(g_key, g_nonce, g_ad, 16U, g_hw_out, len, tag_ref, g_sw_out);
        }
        uint32_t t1 = tmr_rd32(TMR_REG_TCR0);
        uint32_t sw_cyc = timer_elapsed(t0, t1) / reps;

        /* Reuse g_sw_out as reference and decrypt into g_hw_out? Use separate check against g_in! */
        uint8_t first_pt_ok = (memcmp(g_sw_out, g_in, len) == 0) ? 1U : 0U;

        timer_restart();
        t0 = tmr_rd32(TMR_REG_TCR0);
        for (unsigned int r = 0; r < reps; ++r) {
            auth_hw = ascon_aead128_decrypt(ASCON_BASE, g_key, g_nonce, g_ad, 16U, g_hw_out, len, tag_ref, g_sw_out);
        }
        t1 = tmr_rd32(TMR_REG_TCR0);
        uint32_t hw_cyc = timer_elapsed(t0, t1) / reps;

        int ok = first_pt_ok && (auth_sw == 1) && (auth_hw == 1) && (memcmp(g_sw_out, g_in, len) == 0);
        if (!ok) total_errs++;
        print_row("AEAD128-Dec", len, sw_cyc, hw_cyc, estimate_raw_core_cycles(1, len), ok);
    }
    xil_printf("-------------+-------+------------+----------+--------+---------+---------+--------+---------+----------+---\r\n");

    /* ---------------------------------------------------------------------- */
    /* Mode 3: Ascon-Hash256 (Msg = 16B..4096B -> 32B Digest)                 */
    /* ---------------------------------------------------------------------- */
    for (size_t s = 0; s < NUM_SIZES; ++s) {
        size_t len = SIZES[s];
        uint8_t dig_sw[32], dig_hw[32];
        unsigned int reps = (len <= 256U) ? 4U : 1U;

        timer_restart();
        uint32_t t0 = tmr_rd32(TMR_REG_TCR0);
        for (unsigned int r = 0; r < reps; ++r) {
            ascon_sw_hash256(g_in, len, dig_sw);
        }
        uint32_t t1 = tmr_rd32(TMR_REG_TCR0);
        uint32_t sw_cyc = timer_elapsed(t0, t1) / reps;

        timer_restart();
        t0 = tmr_rd32(TMR_REG_TCR0);
        for (unsigned int r = 0; r < reps; ++r) {
            ascon_hash256(ASCON_BASE, g_in, len, dig_hw);
        }
        t1 = tmr_rd32(TMR_REG_TCR0);
        uint32_t hw_cyc = timer_elapsed(t0, t1) / reps;

        int ok = (memcmp(dig_sw, dig_hw, 32U) == 0);
        if (!ok) total_errs++;
        print_row("Hash256", len, sw_cyc, hw_cyc, estimate_raw_core_cycles(2, len), ok);
    }
    xil_printf("-------------+-------+------------+----------+--------+---------+---------+--------+---------+----------+---\r\n");

    /* ---------------------------------------------------------------------- */
    /* Mode 4: Ascon-XOF128 (Msg = 16B..4096B -> 32B Output)                  */
    /* ---------------------------------------------------------------------- */
    for (size_t s = 0; s < NUM_SIZES; ++s) {
        size_t len = SIZES[s];
        uint8_t xof_sw[32], xof_hw[32];
        unsigned int reps = (len <= 256U) ? 4U : 1U;

        timer_restart();
        uint32_t t0 = tmr_rd32(TMR_REG_TCR0);
        for (unsigned int r = 0; r < reps; ++r) {
            ascon_sw_xof128(g_in, len, xof_sw, 32U);
        }
        uint32_t t1 = tmr_rd32(TMR_REG_TCR0);
        uint32_t sw_cyc = timer_elapsed(t0, t1) / reps;

        timer_restart();
        t0 = tmr_rd32(TMR_REG_TCR0);
        for (unsigned int r = 0; r < reps; ++r) {
            ascon_xof128(ASCON_BASE, g_in, len, xof_hw, 32U);
        }
        t1 = tmr_rd32(TMR_REG_TCR0);
        uint32_t hw_cyc = timer_elapsed(t0, t1) / reps;

        int ok = (memcmp(xof_sw, xof_hw, 32U) == 0);
        if (!ok) total_errs++;
        print_row("XOF128", len, sw_cyc, hw_cyc, estimate_raw_core_cycles(3, len), ok);
    }
    xil_printf("-------------+-------+------------+----------+--------+---------+---------+--------+---------+----------+---\r\n");

    /* ---------------------------------------------------------------------- */
    /* Mode 5: Ascon-CXOF128 (Z="SoC-Artix7", Msg = 16B..4096B -> 32B Output) */
    /* ---------------------------------------------------------------------- */
    for (size_t s = 0; s < NUM_SIZES; ++s) {
        size_t len = SIZES[s];
        uint8_t cx_sw[32], cx_hw[32];
        unsigned int reps = (len <= 256U) ? 4U : 1U;

        timer_restart();
        uint32_t t0 = tmr_rd32(TMR_REG_TCR0);
        for (unsigned int r = 0; r < reps; ++r) {
            ascon_sw_cxof128(g_z, sizeof(g_z), g_in, len, cx_sw, 32U);
        }
        uint32_t t1 = tmr_rd32(TMR_REG_TCR0);
        uint32_t sw_cyc = timer_elapsed(t0, t1) / reps;

        timer_restart();
        t0 = tmr_rd32(TMR_REG_TCR0);
        for (unsigned int r = 0; r < reps; ++r) {
            ascon_cxof128(ASCON_BASE, g_z, sizeof(g_z), g_in, len, cx_hw, 32U);
        }
        t1 = tmr_rd32(TMR_REG_TCR0);
        uint32_t hw_cyc = timer_elapsed(t0, t1) / reps;

        int ok = (memcmp(cx_sw, cx_hw, 32U) == 0);
        if (!ok) total_errs++;
        print_row("CXOF128", len, sw_cyc, hw_cyc, estimate_raw_core_cycles(4, len), ok);
    }

    xil_printf("========================================================================================================\r\n");
    if (total_errs == 0) {
        xil_printf("  BENCHMARK COMPLETE: 25/25 SW vs. HW CROSS-CHECKS PASSED (0 ERRORS)!\r\n");
    } else {
        xil_printf("  BENCHMARK FINISHED WITH %d MISMATCH(ES)!\r\n", total_errs);
    }
    xil_printf("========================================================================================================\r\n");

    return total_errs;
}
