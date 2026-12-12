// Self-Checking AXI4-Lite Testbench for Unified 4-Mode NIST SP 800-232 Ascon IP
// Verifies all 4 official modes against golden vectors from scripts/gen_vectors.py:
//   1a. Ascon-AEAD128 Encrypt (AD=5B, PT=13B, non-aligned)
//   1b. Ascon-AEAD128 Decrypt (Valid Tag -> auth=1)
//   1c. Ascon-AEAD128 Decrypt (Corrupted Tag -> auth=0)
//   2.  Ascon-Hash256 (Msg=11B)
//   3.  Ascon-Hash256 (Empty Msg=0B via CTRL.empty_eoi)
//   4.  Ascon-XOF128  (Msg=9B, Out=40B / 10 words)
//   5.  Ascon-CXOF128 (Z="SoC-Artix7", Msg="CustomXOF128", Out=32B / 8 words)
//
// Run in Vivado Simulator (xsim) or any SystemVerilog simulator.

`timescale 1 ns / 1 ps

module tb_ascon_axil;

  localparam int unsigned ADDR_W = 6;

  // Register offsets
  localparam logic [5:0]
    REG_CTRL          = 6'h00,
    REG_STATUS        = 6'h04,
    REG_KEY0          = 6'h08,
    REG_KEY1          = 6'h0C,
    REG_KEY2          = 6'h10,
    REG_KEY3          = 6'h14,
    REG_BDI_CTRL      = 6'h18,
    REG_BDI_DATA      = 6'h1C,
    REG_BDO_DATA      = 6'h20,
    REG_XOF_OUT_WORDS = 6'h24,
    REG_VERSION       = 6'h28;

  // Modes
  localparam logic [3:0]
    M_AEAD128_ENC = 4'd1,
    M_AEAD128_DEC = 4'd2,
    M_HASH256     = 4'd3,
    M_XOF128      = 4'd4,
    M_CXOF128     = 4'd5;

  // BDI segment types
  localparam logic [3:0]
    D_NONCE = 4'd1,
    D_AD    = 4'd2,
    D_MSG   = 4'd3,
    D_TAG   = 4'd4;

  // Clock & Reset
  logic        aclk;
  logic        aresetn;

  // AXI4-Lite Signals
  logic [ 5:0] s_axi_awaddr;
  logic [ 2:0] s_axi_awprot;
  logic        s_axi_awvalid;
  logic        s_axi_awready;
  logic [31:0] s_axi_wdata;
  logic [ 3:0] s_axi_wstrb;
  logic        s_axi_wvalid;
  logic        s_axi_wready;
  logic [ 1:0] s_axi_bresp;
  logic        s_axi_bvalid;
  logic        s_axi_bready;
  logic [ 5:0] s_axi_araddr;
  logic [ 2:0] s_axi_arprot;
  logic        s_axi_arvalid;
  logic        s_axi_arready;
  logic [31:0] s_axi_rdata;
  logic [ 1:0] s_axi_rresp;
  logic        s_axi_rvalid;
  logic        s_axi_rready;

  int err_cnt = 0;

  // 100 MHz clock
  initial aclk = 1'b0;
  always #5 aclk = ~aclk;

  // DUT: Pure Verilog-2001 AXI4-Lite Top Wrapper
  // (No parameter override so it works for Behavioral, Post-Synth & Post-Impl netlists)
  ascon_axil_wrapper dut (
      .s_axi_aclk   (aclk),
      .s_axi_aresetn(aresetn),
      .s_axi_awaddr (s_axi_awaddr),
      .s_axi_awprot (s_axi_awprot),
      .s_axi_awvalid(s_axi_awvalid),
      .s_axi_awready(s_axi_awready),
      .s_axi_wdata  (s_axi_wdata),
      .s_axi_wstrb  (s_axi_wstrb),
      .s_axi_wvalid (s_axi_wvalid),
      .s_axi_wready (s_axi_wready),
      .s_axi_bresp  (s_axi_bresp),
      .s_axi_bvalid (s_axi_bvalid),
      .s_axi_bready (s_axi_bready),
      .s_axi_araddr (s_axi_araddr),
      .s_axi_arprot (s_axi_arprot),
      .s_axi_arvalid(s_axi_arvalid),
      .s_axi_arready(s_axi_arready),
      .s_axi_rdata  (s_axi_rdata),
      .s_axi_rresp  (s_axi_rresp),
      .s_axi_rvalid (s_axi_rvalid),
      .s_axi_rready (s_axi_rready)
  );

  // =========================================================================
  // AXI4-Lite Bus Helper Tasks
  // Note: #2 ns drive offset after posedge avoids hold violations against
  // internal FPGA clock-tree delay (~1 ns) during Post-Impl Timing Simulation.
  // =========================================================================
  task automatic axil_write(input logic [5:0] addr, input logic [31:0] data);
    begin
      @(posedge aclk);
      #2;
      s_axi_awaddr  <= addr;
      s_axi_awprot  <= 3'b000;
      s_axi_awvalid <= 1'b1;
      s_axi_wdata   <= data;
      s_axi_wstrb   <= 4'hF;
      s_axi_wvalid  <= 1'b1;
      s_axi_bready  <= 1'b1;

      // Wait for AW and W handshakes
      fork
        begin
          do @(posedge aclk); while (!s_axi_awready);
          #2;
          s_axi_awvalid <= 1'b0;
        end
        begin
          do @(posedge aclk); while (!s_axi_wready);
          #2;
          s_axi_wvalid <= 1'b0;
        end
      join

      // Wait for B response
      do @(posedge aclk); while (!s_axi_bvalid);
      #2;
      s_axi_bready <= 1'b0;
    end
  endtask

  task automatic axil_read(input logic [5:0] addr, output logic [31:0] data);
    begin
      @(posedge aclk);
      #2;
      s_axi_araddr  <= addr;
      s_axi_arprot  <= 3'b000;
      s_axi_arvalid <= 1'b1;
      s_axi_rready  <= 1'b1;

      do @(posedge aclk); while (!s_axi_arready);
      #2;
      s_axi_arvalid <= 1'b0;

      do @(posedge aclk); while (!s_axi_rvalid);
      data = s_axi_rdata;
      #2;
      s_axi_rready <= 1'b0;
    end
  endtask

  task automatic wait_idle();
    logic [31:0] st;
    int guard = 0;
    begin
      do begin
        axil_read(REG_STATUS, st);
        guard++;
        if (guard > 2000) begin
          $display("FATAL: Timeout waiting for IDLE! STATUS=0x%08X", st);
          $finish;
        end
      end while (!st[0]);
    end
  endtask

  task automatic push_bdi(
      input logic [31:0] word,
      input logic [ 3:0] be,
      input logic [ 3:0] dtype,
      input logic        eot,
      input logic        eoi
  );
    logic [31:0] st;
    int guard = 0;
    begin
      do begin
        axil_read(REG_STATUS, st);
        guard++;
        if (guard > 2000) begin
          $display("FATAL: Timeout waiting for bdi_can_write! STATUS=0x%08X", st);
          $finish;
        end
      end while (!st[2]);
      axil_write(REG_BDI_CTRL, {22'd0, eoi, eot, dtype, be});
      axil_write(REG_BDI_DATA, word);
    end
  endtask

  task automatic pop_bdo(output logic [31:0] word);
    logic [31:0] st;
    int guard = 0;
    begin
      do begin
        axil_read(REG_STATUS, st);
        guard++;
        if (guard > 2000) begin
          $display("FATAL: Timeout waiting for bdo_valid! STATUS=0x%08X", st);
          $finish;
        end
      end while (!st[3]);
      axil_read(REG_BDO_DATA, word);
    end
  endtask

  task automatic check_eq(input string label, input logic [31:0] got, input logic [31:0] exp);
    begin
      if (got !== exp) begin
        $display("[FAIL] %s: got 0x%08X, expected 0x%08X", label, got, exp);
        err_cnt++;
      end else begin
        $display("[PASS] %s: 0x%08X", label, got);
      end
    end
  endtask

  // =========================================================================
  // Golden Test Vectors (NIST SP 800-232, generated by scripts/gen_vectors.py)
  // =========================================================================
  logic [31:0] key_v   [0:3] = '{32'h03020100, 32'h07060504, 32'h0B0A0908, 32'h0F0E0D0C};
  logic [31:0] nonce_v [0:3] = '{32'h13121110, 32'h17161514, 32'h1B1A1918, 32'h1F1E1D1C};
  logic [31:0] ad_v    [0:1] = '{32'h4F435341, 32'h0000004E};
  logic [ 3:0] ad_be   [0:1] = '{4'hF, 4'h1};
  logic [31:0] pt_v    [0:3] = '{32'h69747241, 32'h412D3778, 32'h4C344958, 32'h00000021};
  logic [ 3:0] pt_be   [0:3] = '{4'hF, 4'hF, 4'hF, 4'h1};
  logic [31:0] ct_exp  [0:3] = '{32'h48754568, 32'h94FE7F47, 32'h6D1F25F5, 32'h00000008};
  logic [31:0] tag_exp [0:3] = '{32'h4B6DA42F, 32'h3A4E2D09, 32'h5D788BEC, 32'h110DF95E};

  logic [31:0] h_msg   [0:2] = '{32'h6F637341, 32'h61482D6E, 32'h00216873};
  logic [ 3:0] h_be    [0:2] = '{4'hF, 4'hF, 4'h7};
  logic [31:0] h_exp   [0:7] = '{
    32'h3B4ADAC5, 32'hAC01C62F, 32'hA92E71C7, 32'hA948475A,
    32'hFAF99BD8, 32'h6894012D, 32'h1FCBF468, 32'h531C2DB8
  };

  logic [31:0] he_exp  [0:7] = '{
    32'h85E53B0B, 32'h986B2F0F, 32'h8F9FF2CA, 32'h649BA8DE,
    32'hAA70FAA1, 32'h838F9B24, 32'hAA3BD59B, 32'hB2924D30
  };

  logic [31:0] x_msg   [0:2] = '{32'h31464F58, 32'h542D3832, 32'h00000042};
  logic [ 3:0] x_be    [0:2] = '{4'hF, 4'hF, 4'h1};
  logic [31:0] x_exp   [0:9] = '{
    32'hDEC874A4, 32'hC1D66FF7, 32'h459F9E87, 32'hC2C50A33, 32'h6832F952,
    32'h15483362, 32'h7093A1DF, 32'h96D630AC, 32'hF1396349, 32'hFD5DD8FA
  };

  logic [31:0] cz_seg  [0:4] = '{32'h00000050, 32'h00000000, 32'h2D436F53, 32'h69747241, 32'h00003778};
  logic [ 3:0] cz_be   [0:4] = '{4'hF, 4'hF, 4'hF, 4'hF, 4'h3};
  logic [31:0] c_msg   [0:2] = '{32'h74737543, 32'h4F586D6F, 32'h38323146};
  logic [31:0] c_exp   [0:7] = '{
    32'hFFD18104, 32'h25A36C76, 32'h546F9324, 32'hB151B72E,
    32'h18EDAB8D, 32'h01584644, 32'hCCCA47E1, 32'hE02F7EE2
  };

  // =========================================================================
  // Main Test Sequence
  // =========================================================================
  initial begin
    logic [31:0] rd, st;

    // Init signals
    aresetn       = 1'b0;
    s_axi_awaddr  = '0;
    s_axi_awprot  = '0;
    s_axi_awvalid = 1'b0;
    s_axi_wdata   = '0;
    s_axi_wstrb   = '0;
    s_axi_wvalid  = 1'b0;
    s_axi_bready  = 1'b0;
    s_axi_araddr  = '0;
    s_axi_arprot  = '0;
    s_axi_arvalid = 1'b0;
    s_axi_rready  = 1'b0;

    // Hold reset > 100 ns to clear Xilinx 7-Series GSR pulse during Timing Simulation
    repeat (15) @(posedge aclk);
    #2;
    aresetn = 1'b1;
    repeat (5) @(posedge aclk);

    // Check IP Version
    axil_read(REG_VERSION, rd);
    check_eq("IP_VERSION", rd, 32'hA5C0_0232);

    // -----------------------------------------------------------------------
    // TEST 1a: Ascon-AEAD128 Encrypt
    // -----------------------------------------------------------------------
    $display("\n--- TEST 1a: Ascon-AEAD128 Encrypt ---");
    wait_idle();
    for (int i = 0; i < 4; i++) axil_write(REG_KEY0 + 6'(i * 4), key_v[i]);
    axil_write(REG_CTRL, {24'd0, 1'b1, 1'b0, 1'b0, 1'b1, M_AEAD128_ENC});

    for (int i = 0; i < 4; i++) push_bdi(nonce_v[i], 4'hF, D_NONCE, (i == 3), 1'b0);
    for (int i = 0; i < 2; i++) push_bdi(ad_v[i], ad_be[i], D_AD, (i == 1), 1'b0);
    for (int i = 0; i < 4; i++) begin
      push_bdi(pt_v[i], pt_be[i], D_MSG, (i == 3), (i == 3));
      pop_bdo(rd);
      check_eq($sformatf("AEAD128_ENC CT[%0d]", i), rd, ct_exp[i]);
    end
    for (int i = 0; i < 4; i++) begin
      pop_bdo(rd);
      check_eq($sformatf("AEAD128_ENC TAG[%0d]", i), rd, tag_exp[i]);
    end
    wait_idle();

    // -----------------------------------------------------------------------
    // TEST 1b: Ascon-AEAD128 Decrypt (Valid Tag, reusing Key!)
    // -----------------------------------------------------------------------
    $display("\n--- TEST 1b: Ascon-AEAD128 Decrypt (Valid Tag, Reuse Key) ---");
    axil_write(REG_CTRL, {24'd0, 1'b0, 1'b0, 1'b0, 1'b1, M_AEAD128_DEC});

    for (int i = 0; i < 4; i++) push_bdi(nonce_v[i], 4'hF, D_NONCE, (i == 3), 1'b0);
    for (int i = 0; i < 2; i++) push_bdi(ad_v[i], ad_be[i], D_AD, (i == 1), 1'b0);
    for (int i = 0; i < 4; i++) begin
      push_bdi(ct_exp[i], pt_be[i], D_MSG, (i == 3), (i == 3));
      pop_bdo(rd);
      check_eq($sformatf("AEAD128_DEC PT[%0d]", i), rd, pt_v[i]);
    end
    for (int i = 0; i < 4; i++) push_bdi(tag_exp[i], 4'hF, D_TAG, (i == 3), 1'b0);

    wait_idle();
    axil_read(REG_STATUS, st);
    check_eq("AEAD128_DEC AUTH_VALID+AUTH (Valid Tag)", {30'd0, st[5], st[4]}, 32'h0000_0003);

    // -----------------------------------------------------------------------
    // TEST 1c: Ascon-AEAD128 Decrypt (Bad Tag -> auth must be 0)
    // -----------------------------------------------------------------------
    $display("\n--- TEST 1c: Ascon-AEAD128 Decrypt (Corrupted Tag) ---");
    axil_write(REG_CTRL, {24'd0, 1'b0, 1'b0, 1'b0, 1'b1, M_AEAD128_DEC});

    for (int i = 0; i < 4; i++) push_bdi(nonce_v[i], 4'hF, D_NONCE, (i == 3), 1'b0);
    for (int i = 0; i < 2; i++) push_bdi(ad_v[i], ad_be[i], D_AD, (i == 1), 1'b0);
    for (int i = 0; i < 4; i++) begin
      push_bdi(ct_exp[i], pt_be[i], D_MSG, (i == 3), (i == 3));
      pop_bdo(rd);
    end
    for (int i = 0; i < 4; i++) begin
      push_bdi((i == 0) ? (tag_exp[i] ^ 32'h1) : tag_exp[i], 4'hF, D_TAG, (i == 3), 1'b0);
    end
    wait_idle();
    axil_read(REG_STATUS, st);
    check_eq("AEAD128_DEC AUTH_VALID=1, AUTH=0 (Bad Tag)", {30'd0, st[5], st[4]}, 32'h0000_0002);

    // -----------------------------------------------------------------------
    // TEST 2: Ascon-Hash256 (11-byte Message)
    // -----------------------------------------------------------------------
    $display("\n--- TEST 2: Ascon-Hash256 (11 bytes) ---");
    axil_write(REG_CTRL, {24'd0, 1'b0, 1'b0, 1'b0, 1'b1, M_HASH256});
    for (int i = 0; i < 3; i++) push_bdi(h_msg[i], h_be[i], D_MSG, (i == 2), (i == 2));
    for (int i = 0; i < 8; i++) begin
      pop_bdo(rd);
      check_eq($sformatf("HASH256[%0d]", i), rd, h_exp[i]);
    end
    wait_idle();

    // -----------------------------------------------------------------------
    // TEST 3: Ascon-Hash256 (Empty Message, 0 bytes)
    // -----------------------------------------------------------------------
    $display("\n--- TEST 3: Ascon-Hash256 (Empty 0 bytes) ---");
    axil_write(REG_CTRL, {24'd0, 1'b0, 1'b1, 1'b0, 1'b1, M_HASH256});
    for (int i = 0; i < 8; i++) begin
      pop_bdo(rd);
      check_eq($sformatf("HASH256_EMPTY[%0d]", i), rd, he_exp[i]);
    end
    wait_idle();

    // -----------------------------------------------------------------------
    // TEST 4: Ascon-XOF128 (9-byte Msg -> 40-byte / 10-word Output)
    // -----------------------------------------------------------------------
    $display("\n--- TEST 4: Ascon-XOF128 (9B -> 40B) ---");
    axil_write(REG_XOF_OUT_WORDS, 32'd10);
    axil_write(REG_CTRL, {24'd0, 1'b0, 1'b0, 1'b0, 1'b1, M_XOF128});
    for (int i = 0; i < 3; i++) push_bdi(x_msg[i], x_be[i], D_MSG, (i == 2), (i == 2));
    for (int i = 0; i < 10; i++) begin
      pop_bdo(rd);
      check_eq($sformatf("XOF128[%0d]", i), rd, x_exp[i]);
    end
    wait_idle();

    // -----------------------------------------------------------------------
    // TEST 5: Ascon-CXOF128 (Z="SoC-Artix7", Msg="CustomXOF128", Out=32B)
    // -----------------------------------------------------------------------
    $display("\n--- TEST 5: Ascon-CXOF128 (Z=10B, Msg=12B -> 32B) ---");
    axil_write(REG_XOF_OUT_WORDS, 32'd8);
    axil_write(REG_CTRL, {24'd0, 1'b0, 1'b0, 1'b0, 1'b1, M_CXOF128});
    for (int i = 0; i < 5; i++) push_bdi(cz_seg[i], cz_be[i], D_AD, (i == 4), 1'b0);
    for (int i = 0; i < 3; i++) push_bdi(c_msg[i], 4'hF, D_MSG, (i == 2), (i == 2));
    for (int i = 0; i < 8; i++) begin
      pop_bdo(rd);
      check_eq($sformatf("CXOF128[%0d]", i), rd, c_exp[i]);
    end
    wait_idle();

    $display("\n==================================================================");
    if (err_cnt == 0) begin
      $display("ALL 4 ASCON NIST SP 800-232 MODES PASSED OVER AXI4-LITE (0 errors)!");
    end else begin
      $display("TEST FAILED WITH %0d ERROR(S)!", err_cnt);
    end
    $display("==================================================================");
    $finish;
  end

endmodule
