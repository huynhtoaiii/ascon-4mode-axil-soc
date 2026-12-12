// Licensed under the Creative Commons 1.0 Universal License (CC0)
// Adapted from rprimas/ascon-verilog (Robert Primas) for Vivado compatibility.
// Unified NIST SP 800-232 core supporting:
//   - Ascon-AEAD128 (Encrypt & Decrypt)
//   - Ascon-Hash256
//   - Ascon-XOF128
//   - Ascon-CXOF128

`timescale 1 ns / 1 ps

module ascon_core
  import ascon_pkg::*;
(
    input  logic             clk,
    input  logic             rst,
    input  logic [  CCW-1:0] key,
    input  logic             key_valid,
    output logic             key_ready,
    input  logic [  CCW-1:0] bdi,
    input  logic [CCW/8-1:0] bdi_valid,
    output logic             bdi_ready,
    input  logic [      3:0] bdi_type,
    input  logic             bdi_eot,
    input  logic             bdi_eoi,
    input  logic [      3:0] mode,
    output logic [  CCW-1:0] bdo,
    output logic             bdo_valid,
    input  logic             bdo_ready,
    output logic [      3:0] bdo_type,
    output logic             bdo_eot,
    input  logic             bdo_eoo,
    output logic             auth,
    output logic             auth_valid,
    output logic             idle
);

  // Explicit byte-enable masks (avoids Vivado xsim unsized '1 comparison bug)
  localparam logic [CCW/8-1:0] BDI_VALID_ALL  = {(CCW/8){1'b1}};
  localparam logic [CCW/8-1:0] BDI_VALID_NONE = {(CCW/8){1'b0}};

  // FSM states
  localparam logic [4:0]
    INVALID  = 5'd0,
    IDLE     = 5'd1,
    LD_KEY   = 5'd2,
    LD_NPUB  = 5'd3,
    INIT     = 5'd4,
    KADD_2   = 5'd5,
    ABS_AD   = 5'd6,
    PAD_AD   = 5'd7,
    PRO_AD   = 5'd8,
    DOM_SEP  = 5'd9,
    ABS_MSG  = 5'd10,
    PAD_MSG  = 5'd11,
    PRO_MSG  = 5'd12,
    KADD_3   = 5'd13,
    FINAL    = 5'd14,
    KADD_4   = 5'd15,
    SQZ_TAG  = 5'd16,
    SQZ_HASH = 5'd17,
    VER_TAG  = 5'd18;

  // Register signals
  logic [W128-1:0][CCW-1:0]           key_d, key_q;
  logic [LANES-1:0][W64-1:0][CCW-1:0] state_d, state_q;
  logic [3:0] round_cnt_d, word_cnt_d;
  logic [3:0] round_cnt_q, word_cnt_q;
  logic [1:0] hash_cnt_d, hash_cnt_q;
  logic [4:0] fsm_d, fsm_q;
  logic [3:0] mode_d, mode_q;
  logic auth_d, auth_intern_d, auth_valid_d;
  logic auth_q, auth_intern_q, auth_valid_q;
  logic ad_eot_d, ad_pad_d, msg_pad_d, eoi_d;
  logic ad_eot_q, ad_pad_q, msg_pad_q, eoi_q;

  assign idle = (fsm_q == IDLE);

  // Registers (synchronous reset per AMD/Xilinx UG949 eliminates LUTAR-1 warnings)
  always_ff @(posedge clk) begin
    if (rst) begin
      key_q         <= '0;
      state_q       <= '0;
      round_cnt_q   <= 4'd0;
      word_cnt_q    <= 4'd0;
      hash_cnt_q    <= 2'd0;
      fsm_q         <= IDLE;
      auth_q        <= 1'b0;
      auth_intern_q <= 1'b0;
      auth_valid_q  <= 1'b0;
      ad_eot_q      <= 1'b0;
      ad_pad_q      <= 1'b0;
      msg_pad_q     <= 1'b0;
      eoi_q         <= 1'b0;
      mode_q        <= M_INVALID;
    end else begin
      key_q         <= key_d;
      state_q       <= state_d;
      round_cnt_q   <= round_cnt_d;
      word_cnt_q    <= word_cnt_d;
      hash_cnt_q    <= hash_cnt_d;
      fsm_q         <= fsm_d;
      auth_q        <= auth_d;
      auth_intern_q <= auth_intern_d;
      auth_valid_q  <= auth_valid_d;
      ad_eot_q      <= ad_eot_d;
      ad_pad_q      <= ad_pad_d;
      msg_pad_q     <= msg_pad_d;
      eoi_q         <= eoi_d;
      mode_q        <= mode_d;
    end
  end

  // Event signals
  logic last_abs_blk;
  logic add_ad_pad, add_msg_pad;

  logic mode_enc_dec, mode_xof, mode_hash_xof;
  assign mode_enc_dec  = (mode_q == M_AEAD128_ENC) || (mode_q == M_AEAD128_DEC);
  assign mode_xof      = (mode_q == M_XOF128) || (mode_q == M_CXOF128);
  assign mode_hash_xof = (mode_q == M_HASH256) || mode_xof;

  logic idle_done, ld_key, ld_key_done, ld_npub, ld_npub_done, init, init_done, kadd_2_done;
  assign idle_done    = (fsm_q == IDLE) && (mode > 4'd0);
  assign ld_key       = (fsm_q == LD_KEY) && key_valid && key_ready;
  assign ld_key_done  = ld_key && (word_cnt_q == (W128 - 4'd1));
  assign ld_npub      = (fsm_q == LD_NPUB) && bdi_ready;
  assign ld_npub_done = ld_npub && (word_cnt_q == (W128 - 4'd1));
  assign init         = (fsm_q == INIT);
  assign init_done    = init && (round_cnt_q == UROL);
  assign kadd_2_done  = (fsm_q == KADD_2) && (eoi_q || ((bdi_valid != BDI_VALID_NONE) && ((bdi_type == D_AD) || (bdi_type == D_MSG))));

  logic abs_ad, abs_ad_done, pro_ad, pro_ad_done;
  assign abs_ad      = (fsm_q == ABS_AD) && bdi_ready;
  assign abs_ad_done = abs_ad && (last_abs_blk || bdi_eot);
  assign pro_ad      = (fsm_q == PRO_AD);
  assign pro_ad_done = pro_ad && (round_cnt_q == UROL);

  logic dom_sep_done;
  assign dom_sep_done = (fsm_q == DOM_SEP);

  logic abs_msg_part, abs_msg, abs_msg_done, pro_msg, pro_msg_done;
  assign abs_msg_part = (fsm_q == ABS_MSG) && (bdi_type == D_MSG) && (bdi_valid != BDI_VALID_NONE) && bdi_ready;
  assign abs_msg      = abs_msg_part && ((bdo_valid && bdo_ready) || !mode_enc_dec);
  assign abs_msg_done = abs_msg && (last_abs_blk || bdi_eot);
  assign pro_msg      = (fsm_q == PRO_MSG);
  assign pro_msg_done = (round_cnt_q == UROL) && pro_msg;

  logic kadd_3_done, fin, fin_done, kadd_4_done;
  assign kadd_3_done = (fsm_q == KADD_3);
  assign fin         = (fsm_q == FINAL);
  assign fin_done    = (round_cnt_q == UROL) && fin;
  assign kadd_4_done = (fsm_q == KADD_4);

  logic sqz_hash, sqz_hash_done1, sqz_hash_done2, sqz_tag, sqz_tag_done, sqz_xof_done;
  assign sqz_hash       = (fsm_q == SQZ_HASH) && bdo_valid && bdo_ready;
  assign sqz_hash_done1 = (word_cnt_q == (W64 - 4'd1)) && sqz_hash;
  assign sqz_hash_done2 = (mode_q == M_HASH256) && (hash_cnt_q == 2'd3) && sqz_hash_done1;
  assign sqz_xof_done   = mode_xof && sqz_hash && bdo_eoo;
  assign sqz_tag        = (fsm_q == SQZ_TAG) && bdo_valid && bdo_ready;
  assign sqz_tag_done   = (word_cnt_q == (W128 - 4'd1)) && sqz_tag;

  logic ver_tag, ver_tag_done;
  assign ver_tag      = (fsm_q == VER_TAG) && bdi_ready;
  assign ver_tag_done = (word_cnt_q == (W128 - 4'd1)) && ver_tag;

  assign last_abs_blk =
    (abs_ad  && mode_enc_dec          && (word_cnt_q == (W128 - 4'd1))) ||
    (abs_ad  && (mode_q == M_CXOF128) && (word_cnt_q == (W64  - 4'd1))) ||
    (abs_msg && mode_enc_dec          && (word_cnt_q == (W128 - 4'd1))) ||
    (abs_msg && mode_hash_xof         && (word_cnt_q == (W64  - 4'd1)));

  assign add_ad_pad  = (fsm_q == PAD_AD) || (abs_ad && (bdi_valid != BDI_VALID_ALL));
  assign add_msg_pad = (fsm_q == PAD_MSG) || (dom_sep_done && eoi_q) || (abs_msg && (bdi_valid != BDI_VALID_ALL));

  // Utility signals
  logic [3:0] state_idx;
  logic [2:0] lane_idx;
  logic       word_idx;
  logic [CCW-1:0] state_slice_nx, state_slice, bdi_pad;

  assign word_idx    = (CCW == 64) ? 1'b0 : state_idx[0];
  assign lane_idx    = (CCW == 64) ? state_idx[2:0] : state_idx[3:1];
  assign state_slice = (CCW == 64) ? state_q[lane_idx][0] : state_q[lane_idx][word_idx];

  logic [LANES-1:0][W64-1:0][CCW-1:0] asconp_o;

  // Instantiation of Ascon-p permutation
  asconp asconp_i (
      .round_cnt(round_cnt_q),
      .x0_i     (state_q[0]),
      .x1_i     (state_q[1]),
      .x2_i     (state_q[2]),
      .x3_i     (state_q[3]),
      .x4_i     (state_q[4]),
      .x0_o     (asconp_o[0]),
      .x1_o     (asconp_o[1]),
      .x2_o     (asconp_o[2]),
      .x3_o     (asconp_o[3]),
      .x4_o     (asconp_o[4])
  );

  /////////////////////
  // Control Signals //
  /////////////////////

  always_comb begin
    state_slice_nx = '0;
    state_idx      = 4'd0;
    key_ready      = 1'b0;
    bdi_ready      = 1'b0;
    bdo            = '0;
    bdo_valid      = 1'b0;
    bdo_type       = D_INVALID;
    bdo_eot        = 1'b0;
    bdi_pad        = '0;
    auth           = auth_q;
    auth_valid     = auth_valid_q;

    unique case (fsm_q)
      LD_KEY: key_ready = 1'b1;

      LD_NPUB: begin
        state_idx      = word_cnt_q + W192;
        bdi_ready      = (bdi_type == D_NONCE) && (bdi_valid == BDI_VALID_ALL);
        state_slice_nx = bdi;
      end

      ABS_AD: begin
        state_idx      = word_cnt_q;
        bdi_ready      = (bdi_type == D_AD) && (bdi_valid != BDI_VALID_NONE);
        bdi_pad        = pad(bdi, bdi_valid);
        state_slice_nx = state_slice ^ bdi_pad;
      end

      PAD_AD, PAD_MSG: begin
        state_idx = word_cnt_q;
      end

      ABS_MSG: begin
        state_idx = word_cnt_q;
        if (mode_q == M_AEAD128_ENC || mode_hash_xof) begin
          bdi_pad        = pad(bdi, bdi_valid);
          state_slice_nx = state_slice ^ bdi_pad;
          bdo            = mask(state_slice_nx, bdi_valid);
        end else if (mode_q == M_AEAD128_DEC) begin
          bdi_pad        = pad2(bdi, state_slice, bdi_valid);
          state_slice_nx = bdi_pad;
          bdo            = mask(state_slice ^ state_slice_nx, bdi_valid);
        end
        bdi_ready = (bdi_type == D_MSG) && (mode_enc_dec ? bdo_ready : 1'b1);
        bdo_valid = (mode_enc_dec && (bdi_type == D_MSG) && (bdi_valid != BDI_VALID_NONE)) ? 1'b1 : 1'b0;
        bdo_type  = mode_enc_dec ? D_MSG : D_INVALID;
        bdo_eot   = mode_enc_dec ? bdi_eot : 1'b0;
        if (mode_hash_xof) bdo = '0;
      end

      SQZ_TAG: begin
        state_idx = word_cnt_q + W192;
        bdo       = state_slice;
        bdo_valid = 1'b1;
        bdo_type  = D_TAG;
        bdo_eot   = (word_cnt_q == (W128 - 4'd1));
      end

      SQZ_HASH: begin
        state_idx = word_cnt_q;
        bdo       = state_slice;
        bdo_valid = 1'b1;
        bdo_type  = D_HASH;
        bdo_eot   = mode_xof ? bdo_eoo : ((hash_cnt_q == 2'd3) && (word_cnt_q == (W64 - 4'd1)));
      end

      VER_TAG: begin
        state_idx = word_cnt_q + W192;
        bdi_ready = (bdi_type == D_TAG) && (bdi_valid == BDI_VALID_ALL);
      end

      default: ;
    endcase
  end

  //////////////////////////
  // FSM Next State Logic //
  //////////////////////////

  always_comb begin
    fsm_d = fsm_q;

    // Initialize
    if (idle_done) begin
      if (mode == M_AEAD128_ENC || mode == M_AEAD128_DEC) fsm_d = key_valid ? LD_KEY : LD_NPUB;
      if (mode == M_HASH256 || mode == M_XOF128 || mode == M_CXOF128) fsm_d = INIT;
    end
    if (ld_key_done)  fsm_d = LD_NPUB;
    if (ld_npub_done) fsm_d = INIT;
    if (init_done) begin
      if (mode_enc_dec) fsm_d = KADD_2;
      if (mode_q == M_HASH256 || mode_q == M_XOF128) fsm_d = eoi_q ? PAD_MSG : ABS_MSG;
      if (mode_q == M_CXOF128) fsm_d = ABS_AD;
    end
    if (kadd_2_done) begin
      if (eoi_q) fsm_d = DOM_SEP;
      else if (bdi_type == D_AD)  fsm_d = ABS_AD;
      else if (bdi_type == D_MSG) fsm_d = DOM_SEP;
    end

    // Process Associated Data (AEAD) / Customization String (CXOF128)
    if (abs_ad_done) begin
      if (bdi_valid != BDI_VALID_ALL) begin
        fsm_d = PRO_AD;
      end else begin
        if ((word_cnt_q != (W128 - 4'd1)) && mode_enc_dec) fsm_d = PAD_AD;
        else if ((word_cnt_q != (W64 - 4'd1)) && mode_hash_xof) fsm_d = PAD_AD;
        else fsm_d = PRO_AD;
      end
    end
    if (fsm_q == PAD_AD) fsm_d = PRO_AD;
    if (pro_ad_done) begin
      if (ad_eot_q == 1'b0) begin
        fsm_d = ABS_AD;
      end else if (ad_pad_q == 1'b0) begin
        fsm_d = PAD_AD;
      end else begin
        if (mode_enc_dec) fsm_d = DOM_SEP;
        else if (mode_q == M_CXOF128) begin
          fsm_d = ad_eot_q ? (eoi_q ? PAD_MSG : ABS_MSG) : ABS_MSG;
        end
      end
    end
    if (dom_sep_done) fsm_d = eoi_q ? KADD_3 : ABS_MSG;

    // Process Plaintext/Ciphertext (AEAD) / Message (Hash, XOF, CXOF)
    if (abs_msg_done) begin
      if (bdi_valid != BDI_VALID_ALL) begin
        if (mode_hash_xof) fsm_d = FINAL;
        else fsm_d = KADD_3;
      end else begin
        if (mode_enc_dec && (word_cnt_q != (W128 - 4'd1))) fsm_d = PAD_MSG;
        else if ((word_cnt_q != (W64 - 4'd1)) && mode_hash_xof) fsm_d = PAD_MSG;
        else fsm_d = PRO_MSG;
      end
    end
    if (fsm_q == PAD_MSG) begin
      if (mode_hash_xof) fsm_d = FINAL;
      else fsm_d = KADD_3;
    end
    if (pro_msg_done) begin
      if (eoi_q == 1'b0) begin
        fsm_d = ABS_MSG;
      end else if (msg_pad_q == 1'b0) begin
        fsm_d = PAD_MSG;
      end
    end
    if (kadd_3_done) fsm_d = FINAL;
    if (fin_done) begin
      if (mode_q == M_HASH256 || mode_q == M_XOF128 || mode_q == M_CXOF128) fsm_d = SQZ_HASH;
      else fsm_d = KADD_4;
    end

    // Finalize: Squeeze/Verify Tag or Squeeze Hash/XOF
    if (kadd_4_done)    fsm_d = (mode_q == M_AEAD128_DEC) ? VER_TAG : SQZ_TAG;
    if (sqz_hash_done1) fsm_d = FINAL;
    if (sqz_hash_done2) fsm_d = IDLE;
    if (sqz_xof_done)   fsm_d = IDLE;
    if (sqz_tag_done)   fsm_d = IDLE;
    if (ver_tag_done)   fsm_d = IDLE;
  end

  /////////////////////////
  // Ascon State Updates //
  /////////////////////////

  always_comb begin
    state_d = state_q;

    // Absorb padded input
    if (ld_npub || abs_ad || abs_msg) begin
      if (CCW == 64) state_d[lane_idx][0]        = state_slice_nx;
      else           state_d[lane_idx][word_idx] = state_slice_nx;
    end
    // Absorb padding word
    if (fsm_q == PAD_AD || fsm_q == PAD_MSG) begin
      if (CCW == 64) state_d[lane_idx][0]        = state_slice ^ {{(CCW-1){1'b0}}, 1'b1};
      else           state_d[lane_idx][word_idx] = state_slice ^ {{(CCW-1){1'b0}}, 1'b1};
    end
    // State initialization: HASH, XOF, CXOF
    if (idle_done && (mode == M_HASH256 || mode == M_XOF128 || mode == M_CXOF128)) begin
      state_d = '0;
      unique case (mode)
        M_HASH256: state_d[0] = IV_HASH;
        M_XOF128:  state_d[0] = IV_XOF;
        M_CXOF128: state_d[0] = IV_CXOF;
        default:   ;
      endcase
    end
    // State initialization: AEAD ("npub" written during LD_NPUB)
    if (ld_npub_done) begin
      state_d[0] = IV_AEAD;
      state_d[1] = key_q[0 +: W64];
      state_d[2] = key_q[W64 +: W64];
    end
    // Perform Ascon-p permutation
    if (init || pro_ad || pro_msg || fin) begin
      state_d = asconp_o;
    end
    // Key addition 2 / 4
    if (kadd_2_done || kadd_4_done) begin
      state_d[3] = state_q[3] ^ key_q[0 +: W64];
      state_d[4] = state_q[4] ^ key_q[W64 +: W64];
    end
    // Domain separation
    if (dom_sep_done) begin
      state_d[4] = state_q[4] ^ 64'h8000000000000000;
      if (eoi_q) state_d[0] = state_q[0] ^ 64'd1; // Pad empty message
    end
    // Key addition 3
    if (kadd_3_done) begin
      state_d[2] = state_q[2] ^ key_q[0 +: W64];
      state_d[3] = state_q[3] ^ key_q[W64 +: W64];
    end
  end

  ///////////////////////
  // Ascon Key Updates //
  ///////////////////////

  always_comb begin
    key_d = key_q;
    if (ld_key) begin
      key_d[word_cnt_q[(64/CCW)-1:0]] = key;
    end
  end

  /////////////////////
  // Counter Updates //
  /////////////////////

  always_comb begin
    word_cnt_d = word_cnt_q;
    if (ld_key || ld_npub || abs_ad || abs_msg || sqz_tag || sqz_hash || ver_tag) begin
      word_cnt_d = word_cnt_q + 4'd1;
    end
    if (ld_key_done || ld_npub_done || sqz_tag_done || sqz_hash_done1 || ver_tag_done) begin
      word_cnt_d = 4'd0;
    end
    if (abs_ad_done || abs_msg_done) begin
      if ((fsm_d == PAD_AD) || (fsm_d == PAD_MSG)) begin
        word_cnt_d = word_cnt_q + 4'd1;
      end else begin
        word_cnt_d = 4'd0;
      end
    end
    if (sqz_xof_done) word_cnt_d = 4'd0;
    if (fsm_q == PAD_AD)  word_cnt_d = 4'd0;
    if (fsm_q == PAD_MSG) word_cnt_d = 4'd0;
  end

  always_comb begin
    hash_cnt_d = hash_cnt_q;
    if (idle_done) hash_cnt_d = 2'd0;
    if (mode_q == M_HASH256) begin
      if (sqz_hash_done1) hash_cnt_d = hash_cnt_q + 2'd1;
    end
  end

  always_comb begin
    round_cnt_d = round_cnt_q;
    unique case (fsm_d)
      INIT:    round_cnt_d = ROUNDS_A;
      PRO_AD:  round_cnt_d = (mode_q == M_CXOF128) ? ROUNDS_A : ROUNDS_B;
      PRO_MSG: round_cnt_d = mode_hash_xof ? ROUNDS_A : ROUNDS_B;
      FINAL:   round_cnt_d = ROUNDS_A;
      default: ;
    endcase
    if (init || pro_ad || pro_msg || fin) round_cnt_d = round_cnt_q - UROL;
  end

  //////////////////
  // Flag Updates //
  //////////////////

  assign ad_pad_d  = add_ad_pad  ? 1'b1 : (idle_done ? 1'b0 : ad_pad_q);
  assign msg_pad_d = add_msg_pad ? 1'b1 : (idle_done ? 1'b0 : msg_pad_q);

  always_comb begin
    auth_d        = auth_q;
    auth_intern_d = auth_intern_q;
    auth_valid_d  = auth_valid_q;
    ad_eot_d      = ad_eot_q;
    eoi_d         = eoi_q;
    mode_d        = mode_q;

    if (idle_done) begin
      auth_d        = 1'b0;
      auth_intern_d = 1'b0;
      auth_valid_d  = 1'b0;
      ad_eot_d      = 1'b0;
      eoi_d         = bdi_eoi;
      mode_d        = mode;
    end
    if (ld_npub_done) begin
      if (bdi_eoi) eoi_d = 1'b1;
    end
    if (abs_ad_done) begin
      if (bdi_eot) ad_eot_d = 1'b1;
      if (bdi_eoi) eoi_d    = 1'b1;
    end
    if (abs_msg_done && bdi_eoi) eoi_d = 1'b1;
    if (kadd_4_done && (mode_q == M_AEAD128_DEC)) auth_intern_d = 1'b1;
    if (ver_tag) auth_intern_d = auth_intern_d && (bdi == state_slice);
    if (ver_tag_done) begin
      auth_d       = auth_intern_q && auth_intern_d;
      auth_valid_d = 1'b1;
    end
  end

endmodule
