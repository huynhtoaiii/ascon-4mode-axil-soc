#!/usr/bin/env python3
"""
Generate NIST SP 800-232 golden test vectors (little-endian 32-bit words)
for tb_ascon_axil.sv using the official Ascon Python reference.
"""

import struct
from ascon_ref import ascon_encrypt, ascon_decrypt, ascon_hash

def to_u32_le(data: bytes):
    words = []
    for i in range(0, len(data), 4):
        chunk = data[i:i+4]
        val = int.from_bytes(chunk, "little")
        be = (1 << len(chunk)) - 1
        words.append((val, be))
    return words

def fmt_words(name, data: bytes):
    ws = to_u32_le(data)
    s = ", ".join(f"32'h{w:08X}" for w, _ in ws)
    bes = ", ".join(f"4'h{be:X}" for _, be in ws)
    print(f"// {name} ({len(data)} bytes): {data.hex()}")
    print(f"//   words (LE): {s}")
    print(f"//   be:         {bes}")

print("=== TEST 1: Ascon-AEAD128 (Key=16B, Nonce=16B, AD=5B, PT=13B) ===")
key   = bytes(range(0x00, 0x10))
nonce = bytes(range(0x10, 0x20))
ad    = b"ASCON"              # 5 bytes (non-aligned)
pt    = b"Artix7-AXI4L!"      # 13 bytes (non-aligned)
ct, tag = ascon_encrypt(key, nonce, ad, pt, variant="Ascon-AEAD128")
dec = ascon_decrypt(key, nonce, ad, ct + tag, variant="Ascon-AEAD128")
assert dec == pt
fmt_words("KEY", key)
fmt_words("NONCE", nonce)
fmt_words("AD", ad)
fmt_words("PT", pt)
fmt_words("CT", ct)
fmt_words("TAG", tag)

print("\n=== TEST 2: Ascon-Hash256 (Msg = 11 bytes) ===")
h_msg = b"Ascon-Hash!"
h_out = ascon_hash(h_msg, variant="Ascon-Hash256", hashlength=32)
fmt_words("HASH_MSG", h_msg)
fmt_words("HASH_OUT", h_out)

print("\n=== TEST 3: Ascon-Hash256 (Empty Msg = 0 bytes) ===")
h_empty = ascon_hash(b"", variant="Ascon-Hash256", hashlength=32)
fmt_words("HASH_EMPTY_OUT", h_empty)

print("\n=== TEST 4: Ascon-XOF128 (Msg = 9 bytes, Out = 40 bytes / 10 words) ===")
x_msg = b"XOF128-TB"
x_out = ascon_hash(x_msg, variant="Ascon-XOF128", hashlength=40)
fmt_words("XOF_MSG", x_msg)
fmt_words("XOF_OUT", x_out)

print("\n=== TEST 5: Ascon-CXOF128 (Z = 10 bytes, Msg = 12 bytes, Out = 32 bytes) ===")
z_str = b"SoC-Artix7"
z_len_le = (len(z_str) * 8).to_bytes(8, "little")
z_seg = z_len_le + z_str
c_msg = b"CustomXOF128"
c_out = ascon_hash(c_msg, variant="Ascon-CXOF128", hashlength=32, customization=z_str)
fmt_words("CXOF_Z_SEG (len64 + Z)", z_seg)
fmt_words("CXOF_MSG", c_msg)
fmt_words("CXOF_OUT", c_out)
