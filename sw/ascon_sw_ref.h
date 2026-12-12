/**
 * Pure Software C99 Implementation of Ascon (NIST SP 800-232, All 4 Modes)
 *   1. Ascon-AEAD128 (Encrypt & Decrypt + Constant-Time Tag Verification)
 *   2. Ascon-Hash256 (256-bit fixed digest)
 *   3. Ascon-XOF128  (Arbitrary-length extendable output)
 *   4. Ascon-CXOF128 (Customized XOF with customization string Z <= 256 bytes)
 *
 * Designed as a clean baseline for Pure SW vs. HW/SW Co-design benchmarking
 * on 32-bit MicroBlaze (Artix-7 FPGA). Compile with -O2 or -O3.
 */

#ifndef ASCON_SW_REF_H
#define ASCON_SW_REF_H

#include <stdint.h>
#include <stddef.h>

/* NIST SP 800-232 64-bit Little-Endian IV Constants */
#define ASCON_SW_IV_AEAD128  0x00001000808c0001ULL
#define ASCON_SW_IV_HASH256  0x0000080100cc0002ULL
#define ASCON_SW_IV_XOF128   0x0000080000cc0003ULL
#define ASCON_SW_IV_CXOF128  0x0000080000cc0004ULL

static inline uint64_t ascon_sw_rotr64(uint64_t x, unsigned int n) {
    return (x >> n) | (x << (64U - n));
}

static inline uint64_t ascon_sw_load_le64(const uint8_t *p) {
    return ((uint64_t)p[0])       |
           ((uint64_t)p[1] <<  8) |
           ((uint64_t)p[2] << 16) |
           ((uint64_t)p[3] << 24) |
           ((uint64_t)p[4] << 32) |
           ((uint64_t)p[5] << 40) |
           ((uint64_t)p[6] << 48) |
           ((uint64_t)p[7] << 56);
}

static inline uint64_t ascon_sw_load_le64_partial(const uint8_t *p, size_t n) {
    uint64_t v = 0ULL;
    for (size_t i = 0; i < n; ++i) {
        v |= ((uint64_t)p[i]) << (8U * i);
    }
    return v;
}

static inline void ascon_sw_store_le64(uint8_t *p, uint64_t v) {
    p[0] = (uint8_t)(v);
    p[1] = (uint8_t)(v >>  8);
    p[2] = (uint8_t)(v >> 16);
    p[3] = (uint8_t)(v >> 24);
    p[4] = (uint8_t)(v >> 32);
    p[5] = (uint8_t)(v >> 40);
    p[6] = (uint8_t)(v >> 48);
    p[7] = (uint8_t)(v >> 56);
}

static inline void ascon_sw_store_le64_partial(uint8_t *p, uint64_t v, size_t n) {
    for (size_t i = 0; i < n; ++i) {
        p[i] = (uint8_t)((v >> (8U * i)) & 0xFFU);
    }
}

/* Ascon-p 320-bit Permutation (rounds = 12 or 8) */
static void ascon_sw_permute(uint64_t s[5], unsigned int rounds) {
    static const uint8_t RC[12] = {
        0xf0U, 0xe1U, 0xd2U, 0xc3U, 0xb4U, 0xa5U,
        0x96U, 0x87U, 0x78U, 0x69U, 0x5aU, 0x4bU
    };
    uint64_t x0 = s[0], x1 = s[1], x2 = s[2], x3 = s[3], x4 = s[4];

    for (unsigned int r = 12U - rounds; r < 12U; ++r) {
        /* 1. Constant addition (pC) */
        x2 ^= (uint64_t)RC[r];

        /* 2. 5-bit bitsliced S-box layer (pS) */
        x0 ^= x4;
        x4 ^= x3;
        x2 ^= x1;
        uint64_t t0 = (~x0) & x1;
        uint64_t t1 = (~x1) & x2;
        uint64_t t2 = (~x2) & x3;
        uint64_t t3 = (~x3) & x4;
        uint64_t t4 = (~x4) & x0;
        x0 ^= t1;
        x1 ^= t2;
        x2 ^= t3;
        x3 ^= t4;
        x4 ^= t0;
        x1 ^= x0;
        x0 ^= x4;
        x3 ^= x2;
        x2 = ~x2;

        /* 3. Linear diffusion layer (pL) */
        x0 ^= ascon_sw_rotr64(x0, 19U) ^ ascon_sw_rotr64(x0, 28U);
        x1 ^= ascon_sw_rotr64(x1, 61U) ^ ascon_sw_rotr64(x1, 39U);
        x2 ^= ascon_sw_rotr64(x2,  1U) ^ ascon_sw_rotr64(x2,  6U);
        x3 ^= ascon_sw_rotr64(x3, 10U) ^ ascon_sw_rotr64(x3, 17U);
        x4 ^= ascon_sw_rotr64(x4,  7U) ^ ascon_sw_rotr64(x4, 41U);
    }

    s[0] = x0; s[1] = x1; s[2] = x2; s[3] = x3; s[4] = x4;
}

static void ascon_sw_absorb_ad_128(uint64_t s[5], const uint8_t *ad, size_t ad_len) {
    if (ad_len > 0U) {
        size_t off = 0U;
        while (ad_len - off >= 16U) {
            s[0] ^= ascon_sw_load_le64(ad + off);
            s[1] ^= ascon_sw_load_le64(ad + off + 8U);
            ascon_sw_permute(s, 8U);
            off += 16U;
        }
        size_t rem = ad_len - off;
        if (rem < 8U) {
            s[0] ^= ascon_sw_load_le64_partial(ad + off, rem);
            s[0] ^= (0x01ULL << (8U * rem));
        } else {
            size_t r1 = rem - 8U;
            s[0] ^= ascon_sw_load_le64(ad + off);
            s[1] ^= ascon_sw_load_le64_partial(ad + off + 8U, r1);
            s[1] ^= (0x01ULL << (8U * r1));
        }
        ascon_sw_permute(s, 8U);
    }
    /* Domain separation */
    s[4] ^= (1ULL << 63);
}

/* 1. Pure SW Ascon-AEAD128 Encrypt */
static void ascon_sw_aead128_encrypt(const uint8_t key[16], const uint8_t nonce[16],
                                     const uint8_t *ad, size_t ad_len,
                                     const uint8_t *pt, size_t pt_len,
                                     uint8_t *ct, uint8_t tag[16]) {
    const uint64_t k0 = ascon_sw_load_le64(key);
    const uint64_t k1 = ascon_sw_load_le64(key + 8U);
    const uint64_t n0 = ascon_sw_load_le64(nonce);
    const uint64_t n1 = ascon_sw_load_le64(nonce + 8U);

    uint64_t s[5] = { ASCON_SW_IV_AEAD128, k0, k1, n0, n1 };
    ascon_sw_permute(s, 12U);
    s[3] ^= k0;
    s[4] ^= k1;

    ascon_sw_absorb_ad_128(s, ad, ad_len);

    size_t off = 0U;
    while (pt_len - off >= 16U) {
        s[0] ^= ascon_sw_load_le64(pt + off);
        s[1] ^= ascon_sw_load_le64(pt + off + 8U);
        ascon_sw_store_le64(ct + off, s[0]);
        ascon_sw_store_le64(ct + off + 8U, s[1]);
        ascon_sw_permute(s, 8U);
        off += 16U;
    }
    size_t rem = pt_len - off;
    if (rem < 8U) {
        s[0] ^= ascon_sw_load_le64_partial(pt + off, rem);
        s[0] ^= (0x01ULL << (8U * rem));
        ascon_sw_store_le64_partial(ct + off, s[0], rem);
    } else {
        size_t r1 = rem - 8U;
        s[0] ^= ascon_sw_load_le64(pt + off);
        s[1] ^= ascon_sw_load_le64_partial(pt + off + 8U, r1);
        s[1] ^= (0x01ULL << (8U * r1));
        ascon_sw_store_le64(ct + off, s[0]);
        ascon_sw_store_le64_partial(ct + off + 8U, s[1], r1);
    }

    /* Finalization */
    s[2] ^= k0;
    s[3] ^= k1;
    ascon_sw_permute(s, 12U);
    s[3] ^= k0;
    s[4] ^= k1;
    ascon_sw_store_le64(tag, s[3]);
    ascon_sw_store_le64(tag + 8U, s[4]);
}

/* 2. Pure SW Ascon-AEAD128 Decrypt (returns 1 if tag is valid, 0 otherwise) */
static int ascon_sw_aead128_decrypt(const uint8_t key[16], const uint8_t nonce[16],
                                    const uint8_t *ad, size_t ad_len,
                                    const uint8_t *ct, size_t ct_len,
                                    const uint8_t tag[16], uint8_t *pt) {
    const uint64_t k0 = ascon_sw_load_le64(key);
    const uint64_t k1 = ascon_sw_load_le64(key + 8U);
    const uint64_t n0 = ascon_sw_load_le64(nonce);
    const uint64_t n1 = ascon_sw_load_le64(nonce + 8U);

    uint64_t s[5] = { ASCON_SW_IV_AEAD128, k0, k1, n0, n1 };
    ascon_sw_permute(s, 12U);
    s[3] ^= k0;
    s[4] ^= k1;

    ascon_sw_absorb_ad_128(s, ad, ad_len);

    size_t off = 0U;
    while (ct_len - off >= 16U) {
        uint64_t c0 = ascon_sw_load_le64(ct + off);
        uint64_t c1 = ascon_sw_load_le64(ct + off + 8U);
        ascon_sw_store_le64(pt + off, s[0] ^ c0);
        ascon_sw_store_le64(pt + off + 8U, s[1] ^ c1);
        s[0] = c0;
        s[1] = c1;
        ascon_sw_permute(s, 8U);
        off += 16U;
    }
    size_t rem = ct_len - off;
    if (rem < 8U) {
        uint64_t c0 = ascon_sw_load_le64_partial(ct + off, rem);
        ascon_sw_store_le64_partial(pt + off, s[0] ^ c0, rem);
        uint64_t keep_mask = ~((1ULL << (8U * rem)) - 1ULL);
        s[0] = (s[0] & keep_mask) | c0;
        s[0] ^= (0x01ULL << (8U * rem));
    } else {
        size_t r1 = rem - 8U;
        uint64_t c0 = ascon_sw_load_le64(ct + off);
        uint64_t c1 = ascon_sw_load_le64_partial(ct + off + 8U, r1);
        ascon_sw_store_le64(pt + off, s[0] ^ c0);
        ascon_sw_store_le64_partial(pt + off + 8U, s[1] ^ c1, r1);
        s[0] = c0;
        uint64_t keep_mask = ~((1ULL << (8U * r1)) - 1ULL);
        s[1] = (s[1] & keep_mask) | c1;
        s[1] ^= (0x01ULL << (8U * r1));
    }

    /* Finalization & Constant-Time Tag Verification */
    s[2] ^= k0;
    s[3] ^= k1;
    ascon_sw_permute(s, 12U);
    s[3] ^= k0;
    s[4] ^= k1;

    uint8_t calc_tag[16];
    ascon_sw_store_le64(calc_tag, s[3]);
    ascon_sw_store_le64(calc_tag + 8U, s[4]);

    uint8_t diff = 0U;
    for (size_t i = 0U; i < 16U; ++i) {
        diff |= (uint8_t)(calc_tag[i] ^ tag[i]);
    }
    return (diff == 0U) ? 1 : 0;
}

static void ascon_sw_absorb_64(uint64_t s[5], const uint8_t *in, size_t len) {
    size_t off = 0U;
    while (len - off >= 8U) {
        s[0] ^= ascon_sw_load_le64(in + off);
        ascon_sw_permute(s, 12U);
        off += 8U;
    }
    size_t rem = len - off;
    s[0] ^= ascon_sw_load_le64_partial(in + off, rem);
    s[0] ^= (0x01ULL << (8U * rem));
    ascon_sw_permute(s, 12U);
}

static void ascon_sw_squeeze_64(uint64_t s[5], uint8_t *out, size_t out_len) {
    size_t off = 0U;
    while (out_len - off > 8U) {
        ascon_sw_store_le64(out + off, s[0]);
        ascon_sw_permute(s, 12U);
        off += 8U;
    }
    if (out_len > off) {
        ascon_sw_store_le64_partial(out + off, s[0], out_len - off);
    }
}

/* 3. Pure SW Ascon-Hash256 (32-byte digest) */
static void ascon_sw_hash256(const uint8_t *msg, size_t msg_len, uint8_t digest[32]) {
    uint64_t s[5] = { ASCON_SW_IV_HASH256, 0ULL, 0ULL, 0ULL, 0ULL };
    ascon_sw_permute(s, 12U);
    ascon_sw_absorb_64(s, msg, msg_len);
    ascon_sw_squeeze_64(s, digest, 32U);
}

/* 4. Pure SW Ascon-XOF128 (arbitrary output length > 0) */
static void ascon_sw_xof128(const uint8_t *msg, size_t msg_len, uint8_t *out, size_t out_len) {
    if (out_len == 0U) return;
    uint64_t s[5] = { ASCON_SW_IV_XOF128, 0ULL, 0ULL, 0ULL, 0ULL };
    ascon_sw_permute(s, 12U);
    ascon_sw_absorb_64(s, msg, msg_len);
    ascon_sw_squeeze_64(s, out, out_len);
}

/* 5. Pure SW Ascon-CXOF128 (customization Z <= 256 bytes, arbitrary output length > 0) */
static void ascon_sw_cxof128(const uint8_t *z, size_t z_len,
                             const uint8_t *msg, size_t msg_len,
                             uint8_t *out, size_t out_len) {
    if (out_len == 0U || z_len > 256U) return;
    uint64_t s[5] = { ASCON_SW_IV_CXOF128, 0ULL, 0ULL, 0ULL, 0ULL };
    ascon_sw_permute(s, 12U);

    /* Absorb Z0 = 64-bit LE bit-length of Z, followed by Z || pad */
    s[0] ^= ((uint64_t)z_len * 8ULL);
    ascon_sw_permute(s, 12U);
    ascon_sw_absorb_64(s, z, z_len);

    /* Absorb Message & Squeeze */
    ascon_sw_absorb_64(s, msg, msg_len);
    ascon_sw_squeeze_64(s, out, out_len);
}

#endif /* ASCON_SW_REF_H */
