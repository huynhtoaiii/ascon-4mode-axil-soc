// Official NIST SP 800-232 KAT-File Self-Checking Testbench over AXI4-Lite
// Automatically reads and verifies all 4 NIST KAT files in kat/:
//   1. kat/LWC_AEAD_KAT_128_128.txt  (Tests BOTH Encrypt AND Decrypt + Tag Verify!)
//   2. kat/LWC_HASH_KAT_128_256.txt  (Ascon-Hash256, 32-byte digest)
//   3. kat/LWC_XOF_KAT_128_512.txt   (Ascon-XOF128,  64-byte extendable output)
//   4. kat/LWC_CXOF_KAT_128_512.txt  (Ascon-CXOF128, customization Z + 64-byte output)
//
// Adjust MAX_*_TESTS below (set to 9999 to run the entire ~4,200+ NIST KAT suite).

`timescale 1 ns / 1 ps

module tb_ascon_axil_kat #(
    parameter string KAT_DIR        = "d:/Antigravity/Ascon/kat",
    parameter int    MAX_AEAD_TESTS = 50,   // Full file has 1089 vectors
    parameter int    MAX_HASH_TESTS = 50,   // Full file has 1025 vectors
    parameter int    MAX_XOF_TESTS  = 50,   // Full file has 1025 vectors
    parameter int    MAX_CXOF_TESTS = 50    // Full file has 1089 vectors
);

  localparam int unsigned ADDR_W    = 6;
  localparam int          MAX_BYTES = 1040;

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

  // Segment types
  localparam logic [3:0]
    D_NONCE = 4'd1,
    D_AD    = 4'd2,
    D_MSG   = 4'd3,
    D_TAG   = 4'd4;

  // Clock & Reset
  logic        aclk;
  logic        aresetn;

  // AXI4-Lite Interface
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

  // Shared byte buffers (module scope for Vivado xsim compatibility)
  byte unsigned buf_key   [0:MAX_BYTES-1];
  byte unsigned buf_nonce [0:MAX_BYTES-1];
  byte unsigned buf_pt    [0:MAX_BYTES-1];
  byte unsigned buf_ad    [0:MAX_BYTES-1];
  byte unsigned buf_ct    [0:MAX_BYTES-1];
  byte unsigned buf_msg   [0:MAX_BYTES-1];
  byte unsigned buf_z     [0:MAX_BYTES-1];
  byte unsigned buf_zseg  [0:MAX_BYTES-1];
  byte unsigned buf_md    [0:MAX_BYTES-1];
  byte unsigned buf_got   [0:MAX_BYTES-1];

  int total_pass = 0;
  int total_fail = 0;

  // 100 MHz clock
  initial aclk = 1'b0;
  always #5 aclk = ~aclk;

  // DUT: Verilog-2001 AXI4-Lite Top Wrapper
  // (No parameter override so it works identically for Behavioral, Post-Synth & Post-Impl netlists)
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
        if (guard > 5000) begin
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
        if (guard > 5000) begin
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
        if (guard > 5000) begin
          $display("FATAL: Timeout waiting for bdo_valid! STATUS=0x%08X", st);
          $finish;
        end
      end while (!st[3]);
      axil_read(REG_BDO_DATA, word);
    end
  endtask

  // =========================================================================
  // Hex String Parser (reads hex digits after '=' in NIST KAT lines)
  // =========================================================================
  function automatic int hex_nibble(input byte c);
    if (c >= "0" && c <= "9")      return c - "0";
    else if (c >= "A" && c <= "F") return c - "A" + 10;
    else if (c >= "a" && c <= "f") return c - "a" + 10;
    else                           return -1;
  endfunction

  task automatic parse_hex_after_eq(
      input  string        line,
      output byte unsigned out_arr [0:MAX_BYTES-1],
      output int           nbytes
  );
    int idx, len, hi, lo, nib;
    bit found_eq, have_hi;
    begin
      nbytes   = 0;
      found_eq = 1'b0;
      have_hi  = 1'b0;
      hi       = 0;
      len      = line.len();
      for (idx = 0; idx < len; idx++) begin
        if (!found_eq) begin
          if (line.getc(idx) == "=") found_eq = 1'b1;
        end else begin
          nib = hex_nibble(line.getc(idx));
          if (nib >= 0) begin
            if (!have_hi) begin
              hi      = nib;
              have_hi = 1'b1;
            end else begin
              lo = nib;
              if (nbytes < MAX_BYTES) begin
                out_arr[nbytes] = byte'((hi << 4) | lo);
                nbytes++;
              end
              have_hi = 1'b0;
            end
          end
        end
      end
    end
  endtask

  function automatic int parse_count(input string line);
    int val, idx, c;
    bit found_eq;
    val      = 0;
    found_eq = 1'b0;
    for (idx = 0; idx < line.len(); idx++) begin
      c = line.getc(idx);
      if (!found_eq) begin
        if (c == "=") found_eq = 1'b1;
      end else if (c >= "0" && c <= "9") begin
        val = val * 10 + (c - "0");
      end
    end
    return val;
  endfunction

  function automatic bit starts_with(input string line, input string prefix);
    int i;
    if (line.len() < prefix.len()) return 1'b0;
    for (i = 0; i < prefix.len(); i++) begin
      if (line.getc(i) != prefix.getc(i)) return 1'b0;
    end
    return 1'b1;
  endfunction

  function automatic int open_kat_file(input string fname);
    int fd;
    string full_path;
    full_path = {KAT_DIR, "/", fname};
    fd = $fopen(full_path, "r");
    if (fd == 0) begin
      fd = $fopen({"kat/", fname}, "r");
    end
    if (fd == 0) begin
      $display("[ERROR] Cannot open KAT file: %s (also tried kat/%s)", full_path, fname);
    end
    return fd;
  endfunction

  // Pack up to 4 bytes (little-endian) into a 32-bit word
  function automatic logic [31:0] pack_le32(
      input byte unsigned arr [0:MAX_BYTES-1],
      input int           offset,
      input int           nbytes
  );
    logic [31:0] w;
    int i;
    w = 32'd0;
    for (i = 0; i < nbytes; i++) begin
      w[i*8 +: 8] = arr[offset + i];
    end
    return w;
  endfunction

  // Send a byte buffer as a segment of type dtype; optionally capture output bytes into buf_got
  task automatic send_segment(
      input byte unsigned src [0:MAX_BYTES-1],
      input int           nbytes,
      input logic [3:0]   dtype,
      input logic         eoi_on_last,
      input logic         capture_bdo
  );
    int off, chunk, b;
    logic [31:0] w_in, w_out;
    logic [ 3:0] be;
    logic        is_last;
    begin
      off = 0;
      while (off < nbytes) begin
        chunk   = ((nbytes - off) >= 4) ? 4 : (nbytes - off);
        be      = (chunk == 4) ? 4'hF : ((4'd1 << chunk) - 4'd1);
        is_last = ((off + chunk) >= nbytes);
        w_in    = pack_le32(src, off, chunk);
        push_bdi(w_in, be, dtype, is_last, is_last && eoi_on_last);
        if (capture_bdo) begin
          pop_bdo(w_out);
          for (b = 0; b < chunk; b++) begin
            buf_got[off + b] = w_out[b*8 +: 8];
          end
        end
        off += chunk;
      end
    end
  endtask

  // =========================================================================
  // 1. Run NIST KAT for Ascon-AEAD128 (Encrypt + Decrypt)
  // =========================================================================
  task automatic run_kat_aead128();
    int fd, rc, cnt, tested, fails;
    int key_len, nonce_len, pt_len, ad_len, ct_len;
    int i, b;
    string line;
    logic [31:0] w, st;
    bit mismatch;
    begin
      $display("\n================ KAT 1: Ascon-AEAD128 (Enc & Dec) ================");
      fd = open_kat_file("LWC_AEAD_KAT_128_128.txt");
      if (fd == 0) begin
        total_fail++;
        return;
      end

      tested = 0;
      fails  = 0;
      cnt    = 0;

      while (!$feof(fd) && tested < MAX_AEAD_TESTS) begin
        line = "";
        rc = $fgets(line, fd);
        if (rc == 0) break;

        if (starts_with(line, "Count")) begin
          cnt = parse_count(line);
        end else if (starts_with(line, "Key")) begin
          parse_hex_after_eq(line, buf_key, key_len);
        end else if (starts_with(line, "Nonce")) begin
          parse_hex_after_eq(line, buf_nonce, nonce_len);
        end else if (starts_with(line, "PT")) begin
          parse_hex_after_eq(line, buf_pt, pt_len);
        end else if (starts_with(line, "AD")) begin
          parse_hex_after_eq(line, buf_ad, ad_len);
        end else if (starts_with(line, "CT")) begin
          parse_hex_after_eq(line, buf_ct, ct_len);

          // --- A. Encrypt ---
          wait_idle();
          for (i = 0; i < 4; i++) axil_write(REG_KEY0 + 6'(i * 4), pack_le32(buf_key, i * 4, 4));
          axil_write(REG_CTRL, {24'd0, 1'b1, 1'b0, 1'b0, 1'b1, M_AEAD128_ENC});

          send_segment(buf_nonce, 16, D_NONCE, (ad_len == 0 && pt_len == 0), 1'b0);
          if (ad_len > 0) send_segment(buf_ad, ad_len, D_AD, (pt_len == 0), 1'b0);
          if (pt_len > 0) send_segment(buf_pt, pt_len, D_MSG, 1'b1, 1'b1);

          // Read 16-byte Tag right after CT
          for (i = 0; i < 4; i++) begin
            pop_bdo(w);
            for (b = 0; b < 4; b++) buf_got[pt_len + i*4 + b] = w[b*8 +: 8];
          end
          wait_idle();

          mismatch = 1'b0;
          for (i = 0; i < ct_len; i++) begin
            if (buf_got[i] !== buf_ct[i]) mismatch = 1'b1;
          end

          // --- B. Decrypt (reusing key!) ---
          axil_write(REG_CTRL, {24'd0, 1'b0, 1'b0, 1'b0, 1'b1, M_AEAD128_DEC});
          send_segment(buf_nonce, 16, D_NONCE, (ad_len == 0 && pt_len == 0), 1'b0);
          if (ad_len > 0) send_segment(buf_ad, ad_len, D_AD, (pt_len == 0), 1'b0);
          if (pt_len > 0) send_segment(buf_ct, pt_len, D_MSG, 1'b1, 1'b1);

          // Send 16-byte Tag (stored in buf_ct[pt_len .. pt_len+15])
          for (i = 0; i < 4; i++) begin
            w = pack_le32(buf_ct, pt_len + i*4, 4);
            push_bdi(w, 4'hF, D_TAG, (i == 3), 1'b0);
          end
          wait_idle();
          axil_read(REG_STATUS, st);

          for (i = 0; i < pt_len; i++) begin
            if (buf_got[i] !== buf_pt[i]) mismatch = 1'b1;
          end
          if (st[5:4] !== 2'b11) mismatch = 1'b1; // auth_valid=1, auth=1

          if (mismatch) begin
            $display("[FAIL] AEAD128 Count=%0d (AD=%0dB, PT=%0dB) STATUS=0x%08X", cnt, ad_len, pt_len, st);
            fails++;
            total_fail++;
          end else begin
            total_pass++;
          end
          tested++;
        end
      end

      $fclose(fd);
      $display("AEAD128 KAT Summary: %0d/%0d PASSED (Enc + Dec verified)", tested - fails, tested);
    end
  endtask

  // =========================================================================
  // 2. Run NIST KAT for Ascon-Hash256 & Ascon-XOF128
  // =========================================================================
  task automatic run_kat_hash_or_xof(
      input string      label,
      input string      fname,
      input logic [3:0] mode_sel,
      input int         max_tests
  );
    int fd, rc, cnt, tested, fails;
    int msg_len, md_len, nwords, i, b;
    string line;
    logic [31:0] w;
    bit mismatch;
    begin
      $display("\n================ KAT: %s (%s) ================", label, fname);
      fd = open_kat_file(fname);
      if (fd == 0) begin
        total_fail++;
        return;
      end

      tested = 0;
      fails  = 0;
      cnt    = 0;

      while (!$feof(fd) && tested < max_tests) begin
        line = "";
        rc = $fgets(line, fd);
        if (rc == 0) break;

        if (starts_with(line, "Count")) begin
          cnt = parse_count(line);
        end else if (starts_with(line, "Msg")) begin
          parse_hex_after_eq(line, buf_msg, msg_len);
        end else if (starts_with(line, "MD")) begin
          parse_hex_after_eq(line, buf_md, md_len);
          nwords = (md_len + 3) / 4;

          wait_idle();
          if (mode_sel == M_XOF128) begin
            axil_write(REG_XOF_OUT_WORDS, nwords);
          end
          axil_write(REG_CTRL, {24'd0, 1'b0, (msg_len == 0), 1'b0, 1'b1, mode_sel});

          if (msg_len > 0) begin
            send_segment(buf_msg, msg_len, D_MSG, 1'b1, 1'b0);
          end

          for (i = 0; i < nwords; i++) begin
            pop_bdo(w);
            for (b = 0; b < 4; b++) begin
              if ((i*4 + b) < md_len) buf_got[i*4 + b] = w[b*8 +: 8];
            end
          end
          wait_idle();

          mismatch = 1'b0;
          for (i = 0; i < md_len; i++) begin
            if (buf_got[i] !== buf_md[i]) mismatch = 1'b1;
          end

          if (mismatch) begin
            $display("[FAIL] %s Count=%0d (Msg=%0dB, Out=%0dB)", label, cnt, msg_len, md_len);
            fails++;
            total_fail++;
          end else begin
            total_pass++;
          end
          tested++;
        end
      end

      $fclose(fd);
      $display("%s KAT Summary: %0d/%0d PASSED", label, tested - fails, tested);
    end
  endtask

  // =========================================================================
  // 3. Run NIST KAT for Ascon-CXOF128
  // =========================================================================
  task automatic run_kat_cxof128();
    int fd, rc, cnt, tested, fails;
    int msg_len, z_len, md_len, nwords, i, b;
    longint unsigned z_bits;
    string line;
    logic [31:0] w;
    bit mismatch;
    begin
      $display("\n================ KAT 4: Ascon-CXOF128 ================");
      fd = open_kat_file("LWC_CXOF_KAT_128_512.txt");
      if (fd == 0) begin
        total_fail++;
        return;
      end

      tested = 0;
      fails  = 0;
      cnt    = 0;

      while (!$feof(fd) && tested < MAX_CXOF_TESTS) begin
        line = "";
        rc = $fgets(line, fd);
        if (rc == 0) break;

        if (starts_with(line, "Count")) begin
          cnt = parse_count(line);
        end else if (starts_with(line, "Msg")) begin
          parse_hex_after_eq(line, buf_msg, msg_len);
        end else if (starts_with(line, "Z")) begin
          parse_hex_after_eq(line, buf_z, z_len);
        end else if (starts_with(line, "MD")) begin
          parse_hex_after_eq(line, buf_md, md_len);
          nwords = (md_len + 3) / 4;

          // Build single D_AD segment: 64-bit LE bit-length of Z + Z bytes
          z_bits = longint'(z_len) * 64'd8;
          for (i = 0; i < 8; i++)     buf_zseg[i]     = byte'((z_bits >> (i * 8)) & 64'hFF);
          for (i = 0; i < z_len; i++) buf_zseg[8 + i] = buf_z[i];

          wait_idle();
          axil_write(REG_XOF_OUT_WORDS, nwords);
          axil_write(REG_CTRL, {24'd0, 1'b0, 1'b0, 1'b0, 1'b1, M_CXOF128});

          send_segment(buf_zseg, 8 + z_len, D_AD, (msg_len == 0), 1'b0);
          if (msg_len > 0) begin
            send_segment(buf_msg, msg_len, D_MSG, 1'b1, 1'b0);
          end

          for (i = 0; i < nwords; i++) begin
            pop_bdo(w);
            for (b = 0; b < 4; b++) begin
              if ((i*4 + b) < md_len) buf_got[i*4 + b] = w[b*8 +: 8];
            end
          end
          wait_idle();

          mismatch = 1'b0;
          for (i = 0; i < md_len; i++) begin
            if (buf_got[i] !== buf_md[i]) mismatch = 1'b1;
          end

          if (mismatch) begin
            $display("[FAIL] CXOF128 Count=%0d (Z=%0dB, Msg=%0dB, Out=%0dB)", cnt, z_len, msg_len, md_len);
            fails++;
            total_fail++;
          end else begin
            total_pass++;
          end
          tested++;
        end
      end

      $fclose(fd);
      $display("CXOF128 KAT Summary: %0d/%0d PASSED", tested - fails, tested);
    end
  endtask

  // =========================================================================
  // Main Simulation Entry
  // =========================================================================
  initial begin
    logic [31:0] ver;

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

    axil_read(REG_VERSION, ver);
    $display("DUT Version = 0x%08X", ver);
    if (ver !== 32'hA5C0_0232) begin
      $display("[FAIL] Unexpected IP version!");
      total_fail++;
    end

    run_kat_aead128();
    run_kat_hash_or_xof("Ascon-Hash256", "LWC_HASH_KAT_128_256.txt", M_HASH256, MAX_HASH_TESTS);
    run_kat_hash_or_xof("Ascon-XOF128",  "LWC_XOF_KAT_128_512.txt",  M_XOF128,  MAX_XOF_TESTS);
    run_kat_cxof128();

    $display("\n==================================================================");
    $display("FINAL NIST SP 800-232 KAT RESULT: %0d PASSED, %0d FAILED", total_pass, total_fail);
    $display("==================================================================");
    $finish;
  end

endmodule
