// Licensed under the Creative Commons 1.0 Universal License (CC0)
// Adapted from rprimas/ascon-verilog (Robert Primas) into a Vivado-compatible
// SystemVerilog package for NIST SP 800-232 (Ascon-AEAD128, Hash256, XOF128, CXOF128).

`timescale 1 ns / 1 ps

package ascon_pkg;

  // UROL: Number of Ascon-p rounds per clock cycle (1, 2, or 4)
  // CCW : Data bus width in bits (32 for AXI4-Lite 32-bit SoC, or 64)
`ifdef V1
  localparam logic [3:0] UROL = 4'd1;
  localparam int unsigned CCW = 32;
`elsif V2
  localparam logic [3:0] UROL = 4'd2;
  localparam int unsigned CCW = 32;
`elsif V3
  localparam logic [3:0] UROL = 4'd4;
  localparam int unsigned CCW = 32;
`elsif V4
  localparam logic [3:0] UROL = 4'd1;
  localparam int unsigned CCW = 64;
`elsif V5
  localparam logic [3:0] UROL = 4'd2;
  localparam int unsigned CCW = 64;
`elsif V6
  localparam logic [3:0] UROL = 4'd4;
  localparam int unsigned CCW = 64;
`else
  // Default: V1 (32-bit bus, 1 round/clk - smallest Artix-7 footprint)
  localparam logic [3:0] UROL = 4'd1;
  localparam int unsigned CCW = 32;
`endif

  localparam logic [3:0] W64  = (CCW == 32) ? 4'd2 : 4'd1; // Words in 64 bits
  localparam logic [3:0] W128 = (CCW == 32) ? 4'd4 : 4'd2; // Words in 128 bits
  localparam logic [3:0] W192 = (CCW == 32) ? 4'd6 : 4'd3; // Words in 192 bits

  // NIST SP 800-232 Ascon parameters
  localparam int unsigned LANES    = 5;
  localparam logic [3:0]  ROUNDS_A = 4'd12;
  localparam logic [3:0]  ROUNDS_B = 4'd8;

  // Official NIST SP 800-232 IVs (little-endian 64-bit word representation)
  localparam logic [63:0] IV_AEAD = 64'h00001000808c0001; // Ascon-AEAD128
  localparam logic [63:0] IV_HASH = 64'h0000080100cc0002; // Ascon-Hash256
  localparam logic [63:0] IV_XOF  = 64'h0000080000cc0003; // Ascon-XOF128
  localparam logic [63:0] IV_CXOF = 64'h0000080000cc0004; // Ascon-CXOF128

  // Ascon operating modes
  localparam logic [3:0]
    M_INVALID     = 4'd0,
    M_AEAD128_ENC = 4'd1,
    M_AEAD128_DEC = 4'd2,
    M_HASH256     = 4'd3,
    M_XOF128      = 4'd4,
    M_CXOF128     = 4'd5;

  // Interface data types (LWC-style segment tags)
  localparam logic [3:0]
    D_INVALID = 4'd0,
    D_NONCE   = 4'd1,
    D_AD      = 4'd2, // Associated Data (AEAD) or Customization String len64||Z (CXOF128)
    D_MSG     = 4'd3, // Plaintext/Ciphertext (AEAD) or Message (Hash/XOF/CXOF)
    D_TAG     = 4'd4, // 128-bit Authentication Tag (AEAD)
    D_HASH    = 4'd5; // Hash / XOF / CXOF Digest Output

  // Pad input during ABS_AD, ABS_MSG (encryption / hash / xof / cxof)
  function automatic logic [CCW-1:0] pad(
      input logic [CCW-1:0]   in_data,
      input logic [CCW/8-1:0] val
  );
    logic [CCW-1:0] res;
    res[7:0] = val[0] ? in_data[7:0] : 8'h00;
    for (int i = 1; i < (CCW / 8); i = i + 1) begin
      res[i*8 +: 8] = val[i] ? in_data[i*8 +: 8] : (val[i-1] ? 8'h01 : 8'h00);
    end
    return res;
  endfunction

  // Pad input during ABS_MSG (AEAD decryption)
  function automatic logic [CCW-1:0] pad2(
      input logic [CCW-1:0]   in1,
      input logic [CCW-1:0]   in2,
      input logic [CCW/8-1:0] val
  );
    logic [CCW-1:0] res;
    res[7:0] = val[0] ? in1[7:0] : in2[7:0];
    for (int i = 1; i < (CCW / 8); i = i + 1) begin
      res[i*8 +: 8] = val[i] ? in1[i*8 +: 8] : (val[i-1] ? (8'h01 ^ in2[i*8 +: 8]) : in2[i*8 +: 8]);
    end
    return res;
  endfunction

  // Mask output bytes during ABS_MSG
  function automatic logic [CCW-1:0] mask(
      input logic [CCW-1:0]   in1,
      input logic [CCW/8-1:0] val
  );
    logic [CCW-1:0] res;
    for (int i = 0; i < (CCW / 8); i = i + 1) begin
      res[i*8 +: 8] = val[i] ? in1[i*8 +: 8] : 8'h00;
    end
    return res;
  endfunction

endpackage
