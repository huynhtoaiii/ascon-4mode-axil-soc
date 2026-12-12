/**
 * Bare-Metal C Driver for Unified 4-Mode Ascon NIST SP 800-232 AXI4-Lite IP
 * Compatible with Xilinx/AMD Vitis (MicroBlaze on Artix-7 / Zynq-7000)
 */

#ifndef ASCON_AXIL_DRIVER_H
#define ASCON_AXIL_DRIVER_H

#include <stdint.h>
#include <stddef.h>

/* Register Offsets */
#define ASCON_REG_CTRL          0x00U
#define ASCON_REG_STATUS        0x04U
#define ASCON_REG_KEY0          0x08U
#define ASCON_REG_KEY1          0x0CU
#define ASCON_REG_KEY2          0x10U
#define ASCON_REG_KEY3          0x14U
#define ASCON_REG_BDI_CTRL      0x18U
#define ASCON_REG_BDI_DATA      0x1CU
#define ASCON_REG_BDO_DATA      0x20U
#define ASCON_REG_XOF_OUT_WORDS 0x24U
#define ASCON_REG_VERSION       0x28U

/* Modes (CTRL[3:0]) */
#define ASCON_MODE_AEAD128_ENC  1U
#define ASCON_MODE_AEAD128_DEC  2U
#define ASCON_MODE_HASH256      3U
#define ASCON_MODE_XOF128       4U
#define ASCON_MODE_CXOF128      5U

/* CTRL bits */
#define ASCON_CTRL_START        (1U << 4)
#define ASCON_CTRL_SOFT_RST     (1U << 5)
#define ASCON_CTRL_EMPTY_EOI    (1U << 6)
#define ASCON_CTRL_USE_NEW_KEY  (1U << 7)

/* STATUS bits */
#define ASCON_STAT_IDLE         (1U << 0)
#define ASCON_STAT_BUSY         (1U << 1)
#define ASCON_STAT_BDI_READY    (1U << 2)
#define ASCON_STAT_BDO_VALID    (1U << 3)
#define ASCON_STAT_AUTH         (1U << 4)
#define ASCON_STAT_AUTH_VALID   (1U << 5)

/* BDI segment types (BDI_CTRL[7:4]) */
#define ASCON_TYPE_NONCE        1U
#define ASCON_TYPE_AD           2U  /* Also CXOF128 customization string */
#define ASCON_TYPE_MSG          3U
#define ASCON_TYPE_TAG          4U

static inline void ascon_wr32(uintptr_t base, uint32_t off, uint32_t val) {
    *(volatile uint32_t *)(base + off) = val;
}

static inline uint32_t ascon_rd32(uintptr_t base, uint32_t off) {
    return *(volatile uint32_t *)(base + off);
}

static inline void ascon_wait_idle(uintptr_t base) {
    while ((ascon_rd32(base, ASCON_REG_STATUS) & ASCON_STAT_IDLE) == 0U) {}
}

static inline void ascon_write_bdi_word(uintptr_t base, uint32_t word, uint8_t be,
                                        uint8_t type, uint8_t eot, uint8_t eoi) {
    while ((ascon_rd32(base, ASCON_REG_STATUS) & ASCON_STAT_BDI_READY) == 0U) {}
    uint32_t ctrl = ((uint32_t)(be & 0xFU)) |
                    ((uint32_t)(type & 0xFU) << 4) |
                    ((uint32_t)(eot ? 1U : 0U) << 8) |
                    ((uint32_t)(eoi ? 1U : 0U) << 9);
    ascon_wr32(base, ASCON_REG_BDI_CTRL, ctrl);
    ascon_wr32(base, ASCON_REG_BDI_DATA, word);
}

static inline uint32_t ascon_read_bdo_word(uintptr_t base) {
    while ((ascon_rd32(base, ASCON_REG_STATUS) & ASCON_STAT_BDO_VALID) == 0U) {}
    return ascon_rd32(base, ASCON_REG_BDO_DATA);
}

static inline uint32_t ascon_load_le32(const uint8_t *p, size_t nbytes) {
    uint32_t w = 0;
    for (size_t i = 0; i < nbytes; ++i) {
        w |= ((uint32_t)p[i]) << (8U * i);
    }
    return w;
}

static inline void ascon_store_le32(uint8_t *p, uint32_t w, size_t nbytes) {
    for (size_t i = 0; i < nbytes; ++i) {
        p[i] = (uint8_t)((w >> (8U * i)) & 0xFFU);
    }
}

static void ascon_send_segment(uintptr_t base, const uint8_t *data, size_t len,
                               uint8_t type, uint8_t eoi_on_last, uint8_t *out_buf) {
    size_t off = 0;
    while (off < len) {
        size_t chunk = (len - off >= 4U) ? 4U : (len - off);
        uint8_t be = (uint8_t)((1U << chunk) - 1U);
        uint8_t is_last = (off + chunk >= len) ? 1U : 0U;
        uint32_t w = ascon_load_le32(data + off, chunk);
        ascon_write_bdi_word(base, w, be, type, is_last, is_last && eoi_on_last);
        if (out_buf != NULL) {
            uint32_t out_w = ascon_read_bdo_word(base);
            ascon_store_le32(out_buf + off, out_w, chunk);
        }
        off += chunk;
    }
}

/* 1. Ascon-AEAD128 Encrypt */
static void ascon_aead128_encrypt(uintptr_t base, const uint8_t key[16], const uint8_t nonce[16],
                                  const uint8_t *ad, size_t ad_len,
                                  const uint8_t *pt, size_t pt_len,
                                  uint8_t *ct, uint8_t tag[16]) {
    ascon_wait_idle(base);
    for (int i = 0; i < 4; ++i) {
        ascon_wr32(base, ASCON_REG_KEY0 + (uint32_t)(i * 4), ascon_load_le32(key + i * 4, 4));
    }
    ascon_wr32(base, ASCON_REG_CTRL, ASCON_MODE_AEAD128_ENC | ASCON_CTRL_START | ASCON_CTRL_USE_NEW_KEY);

    uint8_t empty_both = (ad_len == 0U && pt_len == 0U) ? 1U : 0U;
    ascon_send_segment(base, nonce, 16U, ASCON_TYPE_NONCE, empty_both, NULL);

    if (ad_len > 0U) {
        ascon_send_segment(base, ad, ad_len, ASCON_TYPE_AD, (pt_len == 0U) ? 1U : 0U, NULL);
    }
    if (pt_len > 0U) {
        ascon_send_segment(base, pt, pt_len, ASCON_TYPE_MSG, 1U, ct);
    }
    for (int i = 0; i < 4; ++i) {
        uint32_t t = ascon_read_bdo_word(base);
        ascon_store_le32(tag + i * 4, t, 4);
    }
    ascon_wait_idle(base);
}

/* 2. Ascon-AEAD128 Decrypt (returns 1 if tag verified, 0 otherwise) */
static int ascon_aead128_decrypt(uintptr_t base, const uint8_t key[16], const uint8_t nonce[16],
                                 const uint8_t *ad, size_t ad_len,
                                 const uint8_t *ct, size_t ct_len,
                                 const uint8_t tag[16], uint8_t *pt) {
    ascon_wait_idle(base);
    for (int i = 0; i < 4; ++i) {
        ascon_wr32(base, ASCON_REG_KEY0 + (uint32_t)(i * 4), ascon_load_le32(key + i * 4, 4));
    }
    ascon_wr32(base, ASCON_REG_CTRL, ASCON_MODE_AEAD128_DEC | ASCON_CTRL_START | ASCON_CTRL_USE_NEW_KEY);

    uint8_t empty_both = (ad_len == 0U && ct_len == 0U) ? 1U : 0U;
    ascon_send_segment(base, nonce, 16U, ASCON_TYPE_NONCE, empty_both, NULL);

    if (ad_len > 0U) {
        ascon_send_segment(base, ad, ad_len, ASCON_TYPE_AD, (ct_len == 0U) ? 1U : 0U, NULL);
    }
    if (ct_len > 0U) {
        ascon_send_segment(base, ct, ct_len, ASCON_TYPE_MSG, 1U, pt);
    }
    ascon_send_segment(base, tag, 16U, ASCON_TYPE_TAG, 0U, NULL);

    uint32_t st;
    do {
        st = ascon_rd32(base, ASCON_REG_STATUS);
    } while ((st & ASCON_STAT_AUTH_VALID) == 0U);

    return ((st & ASCON_STAT_AUTH) != 0U) ? 1 : 0;
}

/* 3. Ascon-Hash256 (always 32-byte digest) */
static void ascon_hash256(uintptr_t base, const uint8_t *msg, size_t msg_len, uint8_t digest[32]) {
    ascon_wait_idle(base);
    uint32_t ctrl = ASCON_MODE_HASH256 | ASCON_CTRL_START | ((msg_len == 0U) ? ASCON_CTRL_EMPTY_EOI : 0U);
    ascon_wr32(base, ASCON_REG_CTRL, ctrl);

    if (msg_len > 0U) {
        ascon_send_segment(base, msg, msg_len, ASCON_TYPE_MSG, 1U, NULL);
    }
    for (int i = 0; i < 8; ++i) {
        uint32_t h = ascon_read_bdo_word(base);
        ascon_store_le32(digest + i * 4, h, 4);
    }
    ascon_wait_idle(base);
}

/* 4. Ascon-XOF128 (arbitrary output length > 0 bytes) */
static void ascon_xof128(uintptr_t base, const uint8_t *msg, size_t msg_len,
                         uint8_t *out, size_t out_len) {
    if (out_len == 0U) return;
    size_t nwords = (out_len + 3U) / 4U;

    ascon_wait_idle(base);
    ascon_wr32(base, ASCON_REG_XOF_OUT_WORDS, (uint32_t)nwords);
    uint32_t ctrl = ASCON_MODE_XOF128 | ASCON_CTRL_START | ((msg_len == 0U) ? ASCON_CTRL_EMPTY_EOI : 0U);
    ascon_wr32(base, ASCON_REG_CTRL, ctrl);

    if (msg_len > 0U) {
        ascon_send_segment(base, msg, msg_len, ASCON_TYPE_MSG, 1U, NULL);
    }
    for (size_t i = 0; i < nwords; ++i) {
        uint32_t w = ascon_read_bdo_word(base);
        size_t chunk = (out_len - i * 4U >= 4U) ? 4U : (out_len - i * 4U);
        ascon_store_le32(out + i * 4U, w, chunk);
    }
    ascon_wait_idle(base);
}

/* 5. Ascon-CXOF128 (customization string Z <= 256 bytes, arbitrary output > 0 bytes) */
static void ascon_cxof128(uintptr_t base, const uint8_t *z, size_t z_len,
                          const uint8_t *msg, size_t msg_len,
                          uint8_t *out, size_t out_len) {
    if (out_len == 0U || z_len > 256U) return;
    size_t nwords = (out_len + 3U) / 4U;

    /* Build single D_AD segment: 64-bit LE bit-length of Z followed by Z */
    uint8_t z_buf[8 + 256];
    uint64_t z_bits = (uint64_t)z_len * 8ULL;
    for (int i = 0; i < 8; ++i) {
        z_buf[i] = (uint8_t)((z_bits >> (8 * i)) & 0xFFU);
    }
    for (size_t i = 0; i < z_len; ++i) {
        z_buf[8 + i] = z[i];
    }

    ascon_wait_idle(base);
    ascon_wr32(base, ASCON_REG_XOF_OUT_WORDS, (uint32_t)nwords);
    ascon_wr32(base, ASCON_REG_CTRL, ASCON_MODE_CXOF128 | ASCON_CTRL_START);

    ascon_send_segment(base, z_buf, 8U + z_len, ASCON_TYPE_AD, (msg_len == 0U) ? 1U : 0U, NULL);
    if (msg_len > 0U) {
        ascon_send_segment(base, msg, msg_len, ASCON_TYPE_MSG, 1U, NULL);
    }
    for (size_t i = 0; i < nwords; ++i) {
        uint32_t w = ascon_read_bdo_word(base);
        size_t chunk = (out_len - i * 4U >= 4U) ? 4U : (out_len - i * 4U);
        ascon_store_le32(out + i * 4U, w, chunk);
    }
    ascon_wait_idle(base);
}

#endif /* ASCON_AXIL_DRIVER_H */
