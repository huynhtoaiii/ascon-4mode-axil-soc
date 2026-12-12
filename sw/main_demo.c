/**
 * Bare-Metal MicroBlaze / Vitis Demo Application
 * Tests all 4 NIST SP 800-232 modes on the Ascon AXI4-Lite Hardware Accelerator:
 *   1. Ascon-AEAD128 (Encrypt + Decrypt + Valid/Invalid Tag check)
 *   2. Ascon-Hash256 (Message + Empty 0-byte message)
 *   3. Ascon-XOF128  (40-byte extendable output)
 *   4. Ascon-CXOF128 (Customization string "SoC-Artix7" + 32-byte output)
 *
 * Usage in AMD/Xilinx Vitis:
 *   Copy sw/ascon_axil_driver.h and sw/main_demo.c into your Vitis Application src/ folder.
 */

#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include "xparameters.h"
#include "xil_printf.h"
#include "ascon_axil_driver.h"

/* Auto-detect base address from xparameters.h (adjust if your IP instance name differs) */
#if defined(XPAR_ASCON_SP800_232_AXIL_0_BASEADDR)
  #define ASCON_BASE XPAR_ASCON_SP800_232_AXIL_0_BASEADDR
#elif defined(XPAR_ASCON_AXIL_WRAPPER_0_BASEADDR)
  #define ASCON_BASE XPAR_ASCON_AXIL_WRAPPER_0_BASEADDR
#else
  #define ASCON_BASE 0x00010000U  /* Address Editor: SEG_ascon_sp800_232_axil_0_reg0 */
#endif

static void print_hex(const char *label, const uint8_t *buf, size_t len) {
    xil_printf("%s (%u B): ", label, (unsigned)len);
    for (size_t i = 0; i < len; ++i) {
        xil_printf("%02X", buf[i]);
    }
    xil_printf("\r\n");
}

static int check_bytes(const char *name, const uint8_t *got, const uint8_t *exp, size_t len) {
    if (memcmp(got, exp, len) == 0) {
        xil_printf("[PASS] %s\r\n", name);
        return 0;
    } else {
        xil_printf("[FAIL] %s\r\n", name);
        print_hex("  GOT", got, len);
        print_hex("  EXP", exp, len);
        return 1;
    }
}

int main(void) {
    int errs = 0;
    uint32_t ver = ascon_rd32(ASCON_BASE, ASCON_REG_VERSION);

    xil_printf("\r\n============================================================\r\n");
    xil_printf("  Ascon NIST SP 800-232 (4 Modes) Artix-7 SoC Demo\r\n");
    xil_printf("  IP Base: 0x%08X | Version: 0x%08X\r\n", (unsigned)ASCON_BASE, (unsigned)ver);
    xil_printf("============================================================\r\n");

    if (ver != 0xA5C00232U) {
        xil_printf("[ERROR] Unexpected IP Version! Check AXI base address.\r\n");
        return -1;
    }

    /* ---------------------------------------------------------------------- */
    /* 1. Ascon-AEAD128 (Encrypt & Decrypt + Tag Verify)                      */
    /* ---------------------------------------------------------------------- */
    const uint8_t key[16]   = {0x00,0x01,0x02,0x03,0x04,0x05,0x06,0x07,
                               0x08,0x09,0x0A,0x0B,0x0C,0x0D,0x0E,0x0F};
    const uint8_t nonce[16] = {0x10,0x11,0x12,0x13,0x14,0x15,0x16,0x17,
                               0x18,0x19,0x1A,0x1B,0x1C,0x1D,0x1E,0x1F};
    const uint8_t ad[5]     = "ASCON";
    const uint8_t pt[13]    = "Artix7-AXI4L!";
    const uint8_t ct_exp[13]= {0x68,0x45,0x75,0x48,0x47,0x7F,0xFE,0x94,
                               0xF5,0x25,0x1F,0x6D,0x08};
    const uint8_t tag_exp[16]={0x2F,0xA4,0x6D,0x4B,0x09,0x2D,0x4E,0x3A,
                               0xEC,0x8B,0x78,0x5D,0x5E,0xF9,0x0D,0x11};
    uint8_t ct[13], dec_pt[13], tag[16], bad_tag[16];

    ascon_aead128_encrypt(ASCON_BASE, key, nonce, ad, sizeof(ad), pt, sizeof(pt), ct, tag);
    errs += check_bytes("Ascon-AEAD128 Encrypt CT",  ct,  ct_exp,  sizeof(ct_exp));
    errs += check_bytes("Ascon-AEAD128 Encrypt TAG", tag, tag_exp, sizeof(tag_exp));

    int auth_ok = ascon_aead128_decrypt(ASCON_BASE, key, nonce, ad, sizeof(ad), ct, sizeof(ct), tag, dec_pt);
    errs += check_bytes("Ascon-AEAD128 Decrypt PT", dec_pt, pt, sizeof(pt));
    if (auth_ok == 1) xil_printf("[PASS] Ascon-AEAD128 Valid Tag Auth=1\r\n");
    else { xil_printf("[FAIL] Ascon-AEAD128 Valid Tag Auth=0\r\n"); errs++; }

    memcpy(bad_tag, tag, 16);
    bad_tag[0] ^= 0x01;
    int auth_bad = ascon_aead128_decrypt(ASCON_BASE, key, nonce, ad, sizeof(ad), ct, sizeof(ct), bad_tag, dec_pt);
    if (auth_bad == 0) xil_printf("[PASS] Ascon-AEAD128 Corrupted Tag Rejected (Auth=0)\r\n");
    else { xil_printf("[FAIL] Ascon-AEAD128 Corrupted Tag Accepted!\r\n"); errs++; }

    /* ---------------------------------------------------------------------- */
    /* 2. Ascon-Hash256 (11-byte message & 0-byte empty message)              */
    /* ---------------------------------------------------------------------- */
    const uint8_t h_msg[11] = "Ascon-Hash!";
    const uint8_t h_exp[32] = {
        0xC5,0xDA,0x4A,0x3B,0x2F,0xC6,0x01,0xAC,0xC7,0x71,0x2E,0xA9,0x5A,0x47,0x48,0xA9,
        0xD8,0x9B,0xF9,0xFA,0x2D,0x01,0x94,0x68,0x68,0xF4,0xCB,0x1F,0xB8,0x2D,0x1C,0x53
    };
    const uint8_t he_exp[32] = {
        0x0B,0x3B,0xE5,0x85,0x0F,0x2F,0x6B,0x98,0xCA,0xF2,0x9F,0x8F,0xDE,0xA8,0x9B,0x64,
        0xA1,0xFA,0x70,0xAA,0x24,0x9B,0x8F,0x83,0x9B,0xD5,0x3B,0xAA,0x30,0x4D,0x92,0xB2
    };
    uint8_t digest[32];

    ascon_hash256(ASCON_BASE, h_msg, sizeof(h_msg), digest);
    errs += check_bytes("Ascon-Hash256 (11B)", digest, h_exp, 32);

    ascon_hash256(ASCON_BASE, NULL, 0, digest);
    errs += check_bytes("Ascon-Hash256 (Empty 0B)", digest, he_exp, 32);

    /* ---------------------------------------------------------------------- */
    /* 3. Ascon-XOF128 (9-byte msg -> 40-byte output)                         */
    /* ---------------------------------------------------------------------- */
    const uint8_t x_msg[9]  = "XOF128-TB";
    const uint8_t x_exp[40] = {
        0xA4,0x74,0xC8,0xDE,0xF7,0x6F,0xD6,0xC1,0x87,0x9E,0x9F,0x45,0x33,0x0A,0xC5,0xC2,
        0x52,0xF9,0x32,0x68,0x62,0x33,0x48,0x15,0xDF,0xA1,0x93,0x70,0xAC,0x30,0xD6,0x96,
        0x49,0x63,0x39,0xF1,0xFA,0xD8,0x5D,0xFD
    };
    uint8_t xof_out[40];

    ascon_xof128(ASCON_BASE, x_msg, sizeof(x_msg), xof_out, sizeof(xof_out));
    errs += check_bytes("Ascon-XOF128 (9B -> 40B)", xof_out, x_exp, sizeof(x_exp));

    /* ---------------------------------------------------------------------- */
    /* 4. Ascon-CXOF128 (Z="SoC-Artix7", Msg="CustomXOF128" -> 32B output)    */
    /* ---------------------------------------------------------------------- */
    const uint8_t z_str[10] = "SoC-Artix7";
    const uint8_t c_msg[12] = "CustomXOF128";
    const uint8_t c_exp[32] = {
        0x04,0x81,0xD1,0xFF,0x76,0x6C,0xA3,0x25,0x24,0x93,0x6F,0x54,0x2E,0xB7,0x51,0xB1,
        0x8D,0xAB,0xED,0x18,0x44,0x46,0x58,0x01,0xE1,0x47,0xCA,0xCC,0xE2,0x7E,0x2F,0xE0
    };
    uint8_t cxof_out[32];

    ascon_cxof128(ASCON_BASE, z_str, sizeof(z_str), c_msg, sizeof(c_msg), cxof_out, sizeof(cxof_out));
    errs += check_bytes("Ascon-CXOF128 (Z=10B, Msg=12B -> 32B)", cxof_out, c_exp, sizeof(c_exp));

    xil_printf("============================================================\r\n");
    if (errs == 0) {
        xil_printf("  ALL 4 NIST SP 800-232 MODES PASSED ON ARTIX-7 HARDWARE!\r\n");
    } else {
        xil_printf("  DEMO FINISHED WITH %d ERROR(S)!\r\n", errs);
    }
    xil_printf("============================================================\r\n");

    return errs;
}
