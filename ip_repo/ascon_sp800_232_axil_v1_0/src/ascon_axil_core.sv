// 32-bit AXI4-Lite Slave Bridge for Unified 4-Mode NIST SP 800-232 Ascon Core
// Supports: Ascon-AEAD128 (Enc/Dec), Ascon-Hash256, Ascon-XOF128, Ascon-CXOF128
// Target: Xilinx/AMD Artix-7 (32-bit bus configuration: V1/V2/V3, CCW = 32)
//
// Register Map (32-bit word-aligned offsets):
//   0x00 CTRL          (R/W): [3:0] mode (1=AEAD_ENC, 2=AEAD_DEC, 3=HASH256, 4=XOF128, 5=CXOF128)
//                             [4]   start (write 1 to launch; self-clearing)
//                             [5]   soft_rst (write 1 to pulse core reset; self-clearing)
//                             [6]   empty_eoi (set 1 for 0-byte Hash256/XOF128 message)
//                             [7]   use_new_key (1=auto-load KEY0..KEY3 for AEAD; 0=reuse key)
//   0x04 STATUS        (R)  : [0]     idle (core & buffers completely idle)
//                             [1]     busy (~idle)
//                             [2]     bdi_can_write (~bdi_buf_valid; poll == 1 before writing BDI_DATA)
//                             [3]     bdo_valid (bdo_buf_valid; poll == 1 before reading BDO_DATA)
//                             [4]     auth (AEAD decryption tag match result)
//                             [5]     auth_valid (AEAD decryption tag verification complete)
//                             [9:6]   bdo_type (3=D_MSG, 4=D_TAG, 5=D_HASH)
//                             [10]    bdo_eot (last word of current output segment)
//                             [11]    core_bdi_ready (live core bdi_ready status)
//                             [12]    key_loading (auto key loader active)
//   0x08 KEY0          (W)  : Key[31:0]   (little-endian bytes 0..3)
//   0x0C KEY1          (W)  : Key[63:32]  (little-endian bytes 4..7)
//   0x10 KEY2          (W)  : Key[95:64]  (little-endian bytes 8..11)
//   0x14 KEY3          (W)  : Key[127:96] (little-endian bytes 12..15)
//   0x18 BDI_CTRL      (R/W): [3:0] bdi_be   (byte-enable mask, e.g. 4'hF for 4B, 4'h1 for 1B)
//                             [7:4] bdi_type (1=D_NONCE, 2=D_AD/CXOF_Z, 3=D_MSG, 4=D_TAG)
//                             [8]   bdi_eot  (end of segment type)
//                             [9]   bdi_eoi  (end of all input excluding tag)
//   0x1C BDI_DATA      (W)  : 32-bit little-endian input word (latches BDI_CTRL + data to core)
//   0x20 BDO_DATA      (R)  : 32-bit little-endian output word (auto-pops output holding buffer)
//   0x24 XOF_OUT_WORDS (R/W): [15:0] Number of 32-bit output words for XOF128/CXOF128 (default 8 = 32B)
//   0x28 VERSION       (R)  : IP ID / Version (32'hA5C0_0232)

`timescale 1 ns / 1 ps

module ascon_axil_core
  import ascon_pkg::*;
#(
    parameter int unsigned C_S_AXI_ADDR_WIDTH = 6
) (
    input  logic                          s_axi_aclk,
    input  logic                          s_axi_aresetn,

    // AXI4-Lite Write Address Channel
    input  logic [C_S_AXI_ADDR_WIDTH-1:0] s_axi_awaddr,
    input  logic [                   2:0] s_axi_awprot,
    input  logic                          s_axi_awvalid,
    output logic                          s_axi_awready,

    // AXI4-Lite Write Data Channel
    input  logic [                  31:0] s_axi_wdata,
    input  logic [                   3:0] s_axi_wstrb,
    input  logic                          s_axi_wvalid,
    output logic                          s_axi_wready,

    // AXI4-Lite Write Response Channel
    output logic [                   1:0] s_axi_bresp,
    output logic                          s_axi_bvalid,
    input  logic                          s_axi_bready,

    // AXI4-Lite Read Address Channel
    input  logic [C_S_AXI_ADDR_WIDTH-1:0] s_axi_araddr,
    input  logic [                   2:0] s_axi_arprot,
    input  logic                          s_axi_arvalid,
    output logic                          s_axi_arready,

    // AXI4-Lite Read Data Channel
    output logic [                  31:0] s_axi_rdata,
    output logic [                   1:0] s_axi_rresp,
    output logic                          s_axi_rvalid,
    input  logic                          s_axi_rready
);

  // Register word offsets (addr[5:2])
  localparam logic [3:0]
    REG_CTRL          = 4'h0, // 0x00
    REG_STATUS        = 4'h1, // 0x04
    REG_KEY0          = 4'h2, // 0x08
    REG_KEY1          = 4'h3, // 0x0C
    REG_KEY2          = 4'h4, // 0x10
    REG_KEY3          = 4'h5, // 0x14
    REG_BDI_CTRL      = 4'h6, // 0x18
    REG_BDI_DATA      = 4'h7, // 0x1C
    REG_BDO_DATA      = 4'h8, // 0x20
    REG_XOF_OUT_WORDS = 4'h9, // 0x24
    REG_VERSION       = 4'hA; // 0x28

  // Unused AXI protection bits
  wire _unused_prot = &{1'b0, s_axi_awprot, s_axi_arprot, s_axi_wstrb};

  // AXI4-Lite channel tracking registers
  logic                          aw_seen;
  logic [C_S_AXI_ADDR_WIDTH-1:0] awaddr_q;
  logic                          w_seen;
  logic [                  31:0] wdata_q;
  logic                          bvalid_q;
  logic                          rvalid_q;
  logic [                  31:0] rdata_q;

  assign s_axi_awready = ~aw_seen && ~bvalid_q;
  assign s_axi_wready  = ~w_seen  && ~bvalid_q;
  assign s_axi_bvalid  = bvalid_q;
  assign s_axi_bresp   = 2'b00; // OKAY

  assign s_axi_arready = ~rvalid_q;
  assign s_axi_rvalid  = rvalid_q;
  assign s_axi_rdata   = rdata_q;
  assign s_axi_rresp   = 2'b00; // OKAY

  logic aw_fire, w_fire, wr_commit, ar_fire;
  logic [C_S_AXI_ADDR_WIDTH-1:0] wr_addr;
  logic [                  31:0] wr_data;

  assign aw_fire   = s_axi_awvalid && s_axi_awready;
  assign w_fire    = s_axi_wvalid  && s_axi_wready;
  assign wr_commit = (aw_seen || aw_fire) && (w_seen || w_fire) && ~bvalid_q;
  assign wr_addr   = aw_seen ? awaddr_q : s_axi_awaddr;
  assign wr_data   = w_seen  ? wdata_q  : s_axi_wdata;
  assign ar_fire   = s_axi_arvalid && s_axi_arready;

  // Control & configuration registers
  logic [ 3:0] reg_mode;
  logic        reg_empty_eoi;
  logic        reg_use_new_key;
  logic        soft_rst_q;
  logic [31:0] reg_key [0:3];
  logic [ 3:0] reg_bdi_be;
  logic [ 3:0] reg_bdi_type;
  logic        reg_bdi_eot;
  logic        reg_bdi_eoi;
  logic [15:0] reg_xof_out_words;

  // Core sequencing & holding buffers
  logic        start_pending;
  logic        key_load_active;
  logic [ 1:0] key_idx;
  logic [15:0] xof_rem_cnt;

  logic        bdi_buf_valid;
  logic [31:0] bdi_buf_data;
  logic [ 3:0] bdi_buf_be;
  logic [ 3:0] bdi_buf_type;
  logic        bdi_buf_eot;
  logic        bdi_buf_eoi;

  logic        bdo_buf_valid;
  logic [31:0] bdo_buf_data;
  logic [ 3:0] bdo_buf_type;
  logic        bdo_buf_eot;

  // Signals to/from ascon_core
  logic        core_rst;
  logic [31:0] core_key;
  logic        core_key_valid;
  logic        core_key_ready;
  logic [31:0] core_bdi;
  logic [ 3:0] core_bdi_valid;
  logic        core_bdi_ready;
  logic [ 3:0] core_bdi_type;
  logic        core_bdi_eot;
  logic        core_bdi_eoi;
  logic [ 3:0] core_mode;
  logic [31:0] core_bdo;
  logic        core_bdo_valid;
  logic        core_bdo_ready;
  logic [ 3:0] core_bdo_type;
  logic        core_bdo_eot;
  logic        core_bdo_eoo;
  logic        core_auth;
  logic        core_auth_valid;
  logic        core_idle;

  logic mode_is_xof;
  logic wrapper_idle;
  logic [31:0] status_word;

  assign core_rst       = (~s_axi_aresetn) || soft_rst_q;
  assign mode_is_xof    = (reg_mode == M_XOF128) || (reg_mode == M_CXOF128);

  assign core_mode      = start_pending ? reg_mode : M_INVALID;
  assign core_key_valid = key_load_active;
  assign core_key       = reg_key[key_idx];

  assign core_bdi       = bdi_buf_valid ? bdi_buf_data : 32'd0;
  assign core_bdi_valid = bdi_buf_valid ? bdi_buf_be   : 4'd0;
  assign core_bdi_type  = bdi_buf_valid ? bdi_buf_type : D_INVALID;
  assign core_bdi_eot   = bdi_buf_valid ? bdi_buf_eot  : 1'b0;
  assign core_bdi_eoi   = start_pending ? reg_empty_eoi : (bdi_buf_valid ? bdi_buf_eoi : 1'b0);

  assign core_bdo_ready = ~bdo_buf_valid;
  assign core_bdo_eoo   = mode_is_xof && (xof_rem_cnt <= 16'd1);

  assign wrapper_idle   = core_idle && ~start_pending && ~key_load_active && ~bdi_buf_valid && ~bdo_buf_valid;

  assign status_word = {
    19'd0,
    key_load_active,  // [12]
    core_bdi_ready,   // [11]
    bdo_buf_eot,      // [10]
    bdo_buf_type,     // [9:6]
    core_auth_valid,  // [5]
    core_auth,        // [4]
    bdo_buf_valid,    // [3]
    ~bdi_buf_valid,   // [2] bdi_can_write
    ~wrapper_idle,    // [1] busy
    wrapper_idle      // [0] idle
  };

  // Instantiate unified 4-mode Ascon core
  ascon_core u_ascon_core (
      .clk       (s_axi_aclk),
      .rst       (core_rst),
      .key       (core_key),
      .key_valid (core_key_valid),
      .key_ready (core_key_ready),
      .bdi       (core_bdi),
      .bdi_valid (core_bdi_valid),
      .bdi_ready (core_bdi_ready),
      .bdi_type  (core_bdi_type),
      .bdi_eot   (core_bdi_eot),
      .bdi_eoi   (core_bdi_eoi),
      .mode      (core_mode),
      .bdo       (core_bdo),
      .bdo_valid (core_bdo_valid),
      .bdo_ready (core_bdo_ready),
      .bdo_type  (core_bdo_type),
      .bdo_eot   (core_bdo_eot),
      .bdo_eoo   (core_bdo_eoo),
      .auth      (core_auth),
      .auth_valid(core_auth_valid),
      .idle      (core_idle)
  );

  // AXI4-Lite Write & Core Control Logic
  always_ff @(posedge s_axi_aclk) begin
    if (!s_axi_aresetn) begin
      aw_seen           <= 1'b0;
      awaddr_q          <= '0;
      w_seen            <= 1'b0;
      wdata_q           <= 32'd0;
      bvalid_q          <= 1'b0;
      rvalid_q          <= 1'b0;
      rdata_q           <= 32'd0;

      reg_mode          <= M_INVALID;
      reg_empty_eoi     <= 1'b0;
      reg_use_new_key   <= 1'b1;
      soft_rst_q        <= 1'b0;
      reg_key[0]        <= 32'd0;
      reg_key[1]        <= 32'd0;
      reg_key[2]        <= 32'd0;
      reg_key[3]        <= 32'd0;
      reg_bdi_be        <= 4'hF;
      reg_bdi_type      <= D_INVALID;
      reg_bdi_eot       <= 1'b0;
      reg_bdi_eoi       <= 1'b0;
      reg_xof_out_words <= 16'd8; // Default 32 bytes (256 bits)

      start_pending     <= 1'b0;
      key_load_active   <= 1'b0;
      key_idx           <= 2'd0;
      xof_rem_cnt       <= 16'd8;

      bdi_buf_valid     <= 1'b0;
      bdi_buf_data      <= 32'd0;
      bdi_buf_be        <= 4'd0;
      bdi_buf_type      <= D_INVALID;
      bdi_buf_eot       <= 1'b0;
      bdi_buf_eoi       <= 1'b0;

      bdo_buf_valid     <= 1'b0;
      bdo_buf_data      <= 32'd0;
      bdo_buf_type      <= D_INVALID;
      bdo_buf_eot       <= 1'b0;
    end else begin
      // Self-clearing pulses
      soft_rst_q <= 1'b0;
      if (start_pending) begin
        start_pending <= 1'b0;
      end

      // AXI Write Response handshake
      if (bvalid_q && s_axi_bready) begin
        bvalid_q <= 1'b0;
      end

      // AXI Write Address / Data capture
      if (wr_commit) begin
        aw_seen  <= 1'b0;
        w_seen   <= 1'b0;
        bvalid_q <= 1'b1;
      end else begin
        if (aw_fire) begin
          aw_seen  <= 1'b1;
          awaddr_q <= s_axi_awaddr;
        end
        if (w_fire) begin
          w_seen  <= 1'b1;
          wdata_q <= s_axi_wdata;
        end
      end

      // Core key auto-loader progression
      if (key_load_active && core_key_ready) begin
        if (key_idx == 2'd3) begin
          key_load_active <= 1'b0;
          key_idx         <= 2'd0;
        end else begin
          key_idx <= key_idx + 2'd1;
        end
      end

      // Core BDI consumption
      if (bdi_buf_valid && core_bdi_ready) begin
        bdi_buf_valid <= 1'b0;
      end

      // Core BDO capture into holding register
      if (core_bdo_valid && core_bdo_ready) begin
        bdo_buf_valid <= 1'b1;
        bdo_buf_data  <= core_bdo;
        bdo_buf_type  <= core_bdo_type;
        bdo_buf_eot   <= core_bdo_eot;
        if (mode_is_xof && (xof_rem_cnt > 16'd0)) begin
          xof_rem_cnt <= xof_rem_cnt - 16'd1;
        end
      end

      // AXI Read handshake
      if (rvalid_q && s_axi_rready) begin
        rvalid_q <= 1'b0;
      end

      if (ar_fire) begin
        rvalid_q <= 1'b1;
        case (s_axi_araddr[5:2])
          REG_CTRL:          rdata_q <= {24'd0, reg_use_new_key, reg_empty_eoi, 2'b00, reg_mode};
          REG_STATUS:        rdata_q <= status_word;
          REG_BDI_CTRL:      rdata_q <= {22'd0, reg_bdi_eoi, reg_bdi_eot, reg_bdi_type, reg_bdi_be};
          REG_BDO_DATA: begin
            rdata_q <= bdo_buf_data;
            if (bdo_buf_valid) begin
              bdo_buf_valid <= 1'b0;
            end
          end
          REG_XOF_OUT_WORDS: rdata_q <= {16'd0, reg_xof_out_words};
          REG_VERSION:       rdata_q <= 32'hA5C0_0232;
          default:           rdata_q <= 32'd0; // KEY registers are write-only (read as 0)
        endcase
      end

      // AXI Register Write execution
      if (wr_commit) begin
        case (wr_addr[5:2])
          REG_CTRL: begin
            reg_mode        <= wr_data[3:0];
            reg_empty_eoi   <= wr_data[6];
            reg_use_new_key <= wr_data[7];

            if (wr_data[5]) begin
              // Software reset clears core and wrapper buffers
              soft_rst_q      <= 1'b1;
              start_pending   <= 1'b0;
              key_load_active <= 1'b0;
              key_idx         <= 2'd0;
              bdi_buf_valid   <= 1'b0;
              bdo_buf_valid   <= 1'b0;
            end else if (wr_data[4] && core_idle && (wr_data[3:0] != M_INVALID)) begin
              start_pending <= 1'b1;
              bdi_buf_valid <= 1'b0;
              bdo_buf_valid <= 1'b0;
              if ((wr_data[3:0] == M_AEAD128_ENC || wr_data[3:0] == M_AEAD128_DEC) && wr_data[7]) begin
                key_load_active <= 1'b1;
                key_idx         <= 2'd0;
              end else begin
                key_load_active <= 1'b0;
                key_idx         <= 2'd0;
              end
              if (wr_data[3:0] == M_XOF128 || wr_data[3:0] == M_CXOF128) begin
                xof_rem_cnt <= (reg_xof_out_words == 16'd0) ? 16'd1 : reg_xof_out_words;
              end
            end
          end

          REG_KEY0: reg_key[0] <= wr_data;
          REG_KEY1: reg_key[1] <= wr_data;
          REG_KEY2: reg_key[2] <= wr_data;
          REG_KEY3: reg_key[3] <= wr_data;

          REG_BDI_CTRL: begin
            reg_bdi_be   <= wr_data[3:0];
            reg_bdi_type <= wr_data[7:4];
            reg_bdi_eot  <= wr_data[8];
            reg_bdi_eoi  <= wr_data[9];
          end

          REG_BDI_DATA: begin
            bdi_buf_data  <= wr_data;
            bdi_buf_be    <= reg_bdi_be;
            bdi_buf_type  <= reg_bdi_type;
            bdi_buf_eot   <= reg_bdi_eot;
            bdi_buf_eoi   <= reg_bdi_eoi;
            bdi_buf_valid <= 1'b1;
          end

          REG_XOF_OUT_WORDS: begin
            reg_xof_out_words <= wr_data[15:0];
          end

          default: ;
        endcase
      end
    end
  end

endmodule
