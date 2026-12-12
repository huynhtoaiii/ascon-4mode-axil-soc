# 4-Mode Ascon (NIST SP 800-232) Hardware Accelerator & Artix-7 MicroBlaze SoC

Thiết kế, kiểm chứng và đánh giá thực nghiệm bộ tăng tốc phần cứng mật mã nhẹ **Ascon theo chuẩn NIST SP 800-232** hỗ trợ đầy đủ **4 chế độ** (**Ascon-AEAD128**, **Ascon-Hash256**, **Ascon-XOF128**, **Ascon-CXOF128**) qua giao tiếp **AXI4-Lite 32-bit**, tích hợp vào hệ thống **SoC MicroBlaze** trên FPGA **Xilinx Artix-7 (`xc7a15tcpg236-1`)** và so sánh hiệu năng **Pure Software vs. HW/SW Co-design**.

---

## 1. Cấu trúc thư mục Repository

```text
.
├── rtl/                        # Mã nguồn RTL 
│   ├── ascon_axil_wrapper.v    # Wrapper Verilog-2001 Top cho Vivado Block Design
│   ├── ascon_axil_core.sv      # Wrapper AXI4-Lite 
│   ├── ascon_core.sv           # Lõi mật mã 4 mode
│   ├── asconp.sv               # Hoán vị Ascon-p 320-bit 
│   └── ascon_pkg.sv            # Định nghĩa hằng số IV, mode, padding/mask
├── sim/                        # Testbench kiểm chứng RTL & đồng mô phỏng toàn SoC
│   ├── tb_ascon_axil_kat.sv    # Testbench tự động 200 vector NIST KAT 
│   └── tb_soc_benchmark.sv     # Testbench toàn SoC MicroBlaze 
├── sw/                         # Driver C, thư viện Pure SW & ứng dụng đo benchmark
│   ├── ascon_axil_driver.h     # Driver HW/SW Co-design qua thanh ghi AXI4-Lite
│   ├── ascon_sw_ref.h          # Thư viện Pure SW C99 cho 4 mode 
│   ├── main_benchmark_sim.c    # Benchmark Pure SW vs. HW/SW cho Vivado xsim (16 B .. 256 B)
│   ├── ascon_bench.elf         # File ELF biên dịch sẵn bằng mb-gcc -O2 (22 KB / 64 KB BRAM)
│   └── mb_baremetal/           # Startup (crt0.S), Linker Script (lscript.ld), libc_min.c, xparameters.h
├── kat/                        # 4 bộ vector kiểm chứng chính thức NIST SP 800-232
├── ip_repo/                    # IP đóng gói sẵn chuẩn Vivado
├── scripts/                    # Script tự động hóa (tổng hợp OOC, đóng gói IP, dựng SoC)
│   ├── synth_ooc_artix7.tcl    # Tổng hợp & đi dây OOC trên xc7a15tcpg236-1 @ 100 MHz
│   ├── package_ascon_axil.tcl  # Đóng gói IP sạch cho Vivado Block Design
│   └── create_soc_ascon.tcl    # Tái dựng toàn bộ project MicroBlaze SoC + gắn testbench/ELF
└── reports/                    # Báo cáo Post-Route trên xc7a15tcpg236-1 (OOC IP & toàn SoC)
```

---

## 2. Kiến trúc & Cấu hình Hệ thống SoC MicroBlaze (`soc_ascon.bd`)

### 2.1. Sơ đồ khối SoC trên Artix-7 (`xc7a15tcpg236-1 @ 100 MHz`)

```mermaid
flowchart LR
    subgraph PINS["4 Chân I/O vật lý"]
        CLK["clk_100MHz"]
        RST["reset_rtl_0 (Active-Low)"]
        UARTP["uart_rtl_0 (RX/TX)"]
    end

    subgraph SOC["soc_ascon.bd (Artix-7 xc7a15tcpg236-1)"]
        CW["clk_wiz_0 (MMCM 100 MHz)"]
        PSR["rst_clk_wiz_0_100M"]
        MB["microblaze_0 (32-bit Little-Endian)"]
        LMB["Local Memory BRAM (64 KB)"]
        MDM["mdm_1 (Debug)"]
        SMC["axi_smc (1S x 3M AXI4-Lite)"]
        ASC["ascon_sp800_232_axil_0\n@ 0x0001_0000 (4K)"]
        UART["axi_uartlite_0\n@ 0x4060_0000 (64K)"]
        TMR["axi_timer_0 (32-bit)\n@ 0x41C0_0000 (64K)"]
    end

    CLK --> CW
    RST --> CW
    RST --> PSR
    CW -->|"clk_out1 (100 MHz)"| PSR
    CW -->|"100 MHz"| MB
    PSR -->|"mb_reset / aresetn"| MB
    MB <-->|"ILMB / DLMB"| LMB
    MDM <-->|"DEBUG"| MB
    MB <-->|"M_AXI_DP"| SMC
    SMC <-->|"M00_AXI"| ASC
    SMC <-->|"M01_AXI"| UART
    SMC <-->|"M02_AXI"| TMR
    UART <--> UARTP
```

### 2.2. Address map hệ thống (`Address Editor`)

| Không gian địa chỉ (Master) | Khối / Slave Segment | Base Address | High Address | Range | Vai trò |
| :--- | :--- | :---: | :---: | :---: | :--- |
| `/microblaze_0/Data` | `dlmb_bram_if_cntlr/SLMB/Mem` | `0x0000_0000` | `0x0000_FFFF` | `64K` | RAM dữ liệu (`.data`, `.bss`, stack) của MicroBlaze |
| `/microblaze_0/Instruction` | `ilmb_bram_if_cntlr/SLMB/Mem` | `0x0000_0000` | `0x0000_FFFF` | `64K` | Bộ nhớ lệnh (`.vectors`, `.text`) của MicroBlaze |
| `/microblaze_0/Data` | `ascon_sp800_232_axil_0/S_AXI/reg0` | `0x0001_0000` | `0x0001_0FFF` | `4K` | Bộ tăng tốc phần cứng Ascon 4 mode (AXI4-Lite) |
| `/microblaze_0/Data` | `axi_uartlite_0/S_AXI/Reg` | `0x4060_0000` | `0x4060_FFFF` | `64K` | Giao tiếp nối tiếp UART (`TX_FIFO` tại `0x4060_0004`) |
| `/microblaze_0/Data` | `axi_timer_0/S_AXI/Reg` | `0x41C0_0000` | `0x41C0_FFFF` | `64K` | Bộ đếm chu kỳ phần cứng 32-bit (`TCR0` tại `0x41C0_0008`) |

> **Thiết kế phân vùng địa chỉ:** `Local Memory` được cấu hình đúng **`64K` (`0x0000_0000 – 0x0000_FFFF`)** để vừa chứa chương trình benchmark (`~22 KB` cho bản `xsim`, `~42 KB` cho bản kit `4096 B`) vừa nằm dưới `ascon_sp800_232_axil_0` (`0x0001_0000`) mà không chồng lấn địa chỉ.

### 2.3. Cấu hình chi tiết các khối IP trong SoC

- **`microblaze_0` (`xilinx.com:ip:microblaze:11.0`):**
  - Kiến trúc tối giản (*Minimal Area*): `C_ENDIANNESS = 1` (Little-Endian), `C_BASE_VECTORS = 0x00000000`, `C_USE_BARREL = 0`, `C_USE_HW_MUL = 0`, `C_USE_DIV = 0`, `C_USE_FPU = 0`, `Cache = None`, `Debug Only` (`mdm_1`).
  - Các cờ biên dịch `mb-gcc` tương ứng: `-mlittle-endian "-mcpu=v11.0" -mxl-soft-mul -mxl-soft-div -O2`.
- **`clk_wiz_0` (`6.0`) & `rst_clk_wiz_0_100M`:**
  - Xung nhịp đầu vào & đầu ra đồng bộ **`100 MHz`** (`1 cycle = 10 ns`), reset tích cực mức thấp (`ACTIVE_LOW`).
- **`axi_smc` (`AXI SmartConnect 1.0`):**
  - Cấu hình `NUM_SI = 1`, `NUM_MI = 3` (Low-Area Mode), kết nối `microblaze_0/M_AXI_DP` tới 3 ngoại vi AXI4-Lite (`M00`: Ascon, `M01`: Uartlite, `M02`: Timer).
- **`axi_timer_0` (`AXI Timer 2.0`):**
  - Tắt Timer 2 (`CONFIG.enable_timer2 = 0`) để tiết kiệm tài nguyên; Timer 0 chạy chế độ **Up-Counter 32-bit tự do ở `100 MHz`** (đo tối đa `42,95 giây` trước khi tràn) dùng để bấm giờ chính xác từng chu kỳ cho cả Pure SW và HW/SW Co-design.

### 2.4. Register map nội bộ của IP Ascon (`Base = 0x0001_0000`)

| Offset | Tên thanh ghi | R/W | Mô tả trường bit |
| :---: | :--- | :---: | :--- |
| `0x00` | `CTRL` | R/W | `[3:0]` `mode` (`1`: AEAD-Enc, `2`: AEAD-Dec, `3`: Hash256, `4`: XOF128, `5`: CXOF128); `[4]` `start`; `[5]` `soft_rst`; `[6]` `empty_eoi`; `[7]` `use_new_key` |
| `0x04` | `STATUS` | R | `[0]` `idle`; `[1]` `busy`; `[2]` `bdi_ready`; `[3]` `bdo_valid`; `[4]` `auth`; `[5]` `auth_valid` |
| `0x08–0x14` | `KEY0..KEY3` | W | Khóa bí mật 128-bit (4 từ 32-bit little-endian, tự động nạp vào lõi bởi Key Auto-Loader) |
| `0x18` | `BDI_CTRL` | R/W | `[3:0]` `bdi_be` (mặt nạ byte hợp lệ); `[7:4]` `type` (`1`: Nonce, `2`: AD/Z, `3`: Msg, `4`: Tag); `[8]` `eot`; `[9]` `eoi` |
| `0x1C` | `BDI_DATA` | W | Ghi 1 từ dữ liệu đầu vào 32-bit vào BDI Holding Buffer |
| `0x20` | `BDO_DATA` | R | Đọc 1 từ dữ liệu đầu ra 32-bit (Ciphertext / Tag / Hash / XOF) |
| `0x24` | `XOF_OUT_WORDS` | R/W | Số lượng từ 32-bit cần xuất cho `XOF128` / `CXOF128` (tự bật `bdo_eoo` ở từ cuối) |
| `0x28` | `VERSION` | R | Mã định danh phần cứng cố định: **`0xA5C00232`** |

---

## 3. Kết quả thực nghiệm trên Artix-7 (`xc7a15tcpg236-1 @ 100 MHz`)

### 3.1. Tài nguyên, Tần số & Điện năng (Kiểm tra trên Post-Implementation)

| Cấu hình (`xc7a15tcpg236-1`) | Slice LUTs (`10.400`) | Slice FFs (`20.800`) | BRAM36 (`25`) | DSP (`45`) | WNS (@ 100 MHz) | Fmax | Công suất (Dynamic / Static / Total) |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| **IP Ascon 4-Mode (OOC Standalone)** | `1.792` (`17,23%`) | `807` (`3,88%`) | `0` (`0%`) | `0` (`0%`) | `+0.575 ns` | **`106.10 MHz`** | `26 mW` / `68 mW` / **`95 mW`** |
| **Toàn SoC MicroBlaze (`64 KB` + Timer)** | `3.619` (`34,80%`) | `2.588` (`12,44%`) | `16` (`64,00%`) | `0` (`0%`) | `+0.448 ns` | **`104.69 MHz`** | `151 mW` / `69 mW` / **`220 mW`** |

**Phân bổ tài nguyên & công suất động từng khối trong SoC (`reports/soc_utilization_hier.rpt`, `reports/soc_power.rpt`):**

| Khối trong SoC | LUTs | FFs | BRAM36 | Công suất động | Ghi chú |
| :--- | :---: | :---: | :---: | :---: | :--- |
| `ascon_sp800_232_axil_0` | `1.759` (`16,91%`) | `807` (`3,88%`) | `0` | **`21 mW`** | Lõi Ascon 4 mode + AXI4-Lite |
| `microblaze_0` | `1.050` (`10,10%`) | `929` (`4,47%`) | `0` | `13 mW` | CPU 32-bit cấu hình tối giản |
| `microblaze_0_local_memory` | `0` | `0` | `16` (`64,0%`) | `3 mW` | `64 KB` Local RAM (ILMB/DLMB) |
| `axi_smc` | `388` (`3,73%`) | `409` (`1,97%`) | `0` | `4 mW` | AXI SmartConnect (1S × 3M) |
| `axi_timer_0` | `196` (`1,88%`) | `172` (`0,83%`) | `0` | `2 mW` | Bộ đếm chu kỳ 32-bit @ 100 MHz |
| `axi_uartlite_0` + `mdm_1` | `185` (`1,78%`) | `219` (`1,05%`) | `0` | `<1 mW` | UART console + JTAG Debug |
| `clk_wiz_0` (MMCM) | `0` | `0` | `0` | `106 mW` | Sinh xung 100 MHz ổn định |

- **Kiểm chứng NIST KAT & Methodology:** PASS **200/200** vector ở cả 4 mức (*Behavioral*, *Post-Synthesis*, *Post-Implementation Functional* & *Timing SDF*); toàn SoC đạt **`0 Critical Warnings`**, sử dụng **`4 / 106` chân I/O (`3,77%`)**, nhiệt độ mối nối **`26,1°C`**.

### 3.2. So sánh hiệu năng & năng lượng Pure SW vs. HW/SW Co-design (Đo trực tiếp trên Vivado `xsim` bằng `AXI Timer @ 100 MHz`)

| Chế độ | Kích thước | SW Cycles | HW/SW Cycles | Lõi RTL Cycles | SW (CpB) | HW/SW (CpB) | SW (Mbps) | HW/SW (Mbps) | Speedup (`SW/HWSW`) | Kiểm tra |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| **AEAD128-Enc** | `16 B` | `30.512` | `7.607` | `82` | `1907.00` | `475.43` | `0.41` | `1.68` | **`4.01×`** | `OK` |
| **AEAD128-Enc** | `64 B` | `45.792` | `15.046` | `118` | `715.50` | `235.09` | `1.11` | `3.40` | **`3.04×`** | `OK` |
| **AEAD128-Enc** | `256 B` | `106.907` | `44.807` | `262` | `417.60` | `175.02` | `1.91` | `4.57` | **`2.38×`** | `OK` |
| **AEAD128-Dec** | `16 B` | `30.592` | `8.017` | `82` | `1912.00` | `501.06` | `0.41` | `1.59` | **`3.81×`** | `OK` |
| **AEAD128-Dec** | `64 B` | `45.871` | `15.457` | `118` | `716.73` | `241.51` | `1.11` | `3.31` | **`2.96×`** | `OK` |
| **AEAD128-Dec** | `256 B` | `106.987` | `45.217` | `262` | `417.91` | `176.62` | `1.91` | `4.52` | **`2.36×`** | `OK` |
| **Hash256** | `16 B` | `54.303` | `3.710` | `98` | `3393.93` | `231.87` | `0.23` | `3.45` | **`14.63×`** | `OK` |
| **Hash256** | `64 B` | `99.808` | `7.861` | `182` | `1559.50` | `122.82` | `0.51` | `6.51` | **`12.69×`** | `OK` |
| **Hash256** | `256 B` | `281.823` | `24.470` | `518` | `1100.87` | `95.58` | `0.72` | `8.36` | **`11.51×`** | `OK` |
| **XOF128** | `16 B` | `54.303` | `3.724` | `98` | `3393.93` | `232.75` | `0.23` | `3.43` | **`14.58×`** | `OK` |
| **XOF128** | `64 B` | `99.807` | `7.876` | `182` | `1559.48` | `123.06` | `0.51` | `6.50` | **`12.67×`** | `OK` |
| **XOF128** | `256 B` | `281.823` | `24.484` | `518` | `1100.87` | `95.64` | `0.72` | `8.36` | **`11.51×`** | `OK` |
| **CXOF128** | `16 B` | `77.452` | `5.462` | `140` | `4840.75` | `341.37` | `0.16` | `2.34` | **`14.18×`** | `OK` |
| **CXOF128** | `64 B` | `122.955` | `9.615` | `224` | `1921.17` | `150.23` | `0.41` | `5.32` | **`12.78×`** | `OK` |
| **CXOF128** | `256 B` | `304.972` | `26.222` | `560` | `1191.29` | `102.42` | `0.67` | `7.81` | **`11.63×`** | `OK` |

- **Tăng tốc thực tế (`HW/SW` qua `AXI4-Lite`):** Nhóm **Hash256 / XOF128 / CXOF128** đạt **`11,51× – 14,63×`** (lên tới `8,36 Mbps`), nhóm **AEAD128** đạt **`2,36× – 4,01×`** (lên tới `4,57 Mbps`).
- **Tiềm năng lõi RTL & nút thắt giao tiếp:** Lõi RTL thuần nhanh hơn Pure SW **`408× – 545×`** ở gói `256 B`; phần lớn độ trễ HW/SW nằm ở khâu CPU polling thanh ghi `AXI4-Lite` từng từ 32-bit.
- **Hiệu quả năng lượng trên `xc7a15tcpg236-1` (`Energy/Byte`):** Thêm IP Ascon chỉ tăng `+21 mW` (`199 mW → 220 mW`, `+10,6%`), nhưng thời gian thực thi giảm mạnh giúp năng lượng tiêu thụ trên mỗi byte giảm **`3,63×`** ở `AEAD128-Enc (16 B)` (`3.795 → 1.046 nJ/B`) và giảm **`10,4×`** ở `Hash256 (256 B)` (`2.191 → 210 nJ/B`).

---

## 4. Hướng dẫn Clone & Chạy lại trên máy khác (Yêu cầu: Vivado 2025.1+)
> ```powershell
> $VIVADO = "C:\Xilinx\Vivado\2025.1"   # Thay bằng thư mục cài Vivado trên máy bạn
> $env:PATH = "$VIVADO\bin;$VIVADO\..\gnu\microblaze\nt\bin;" + $env:PATH
> ```

### Luồng 1: Chạy kiểm chứng RTL
```bash
xvlog -sv rtl/ascon_pkg.sv rtl/asconp.sv rtl/ascon_core.sv rtl/ascon_axil_core.sv
xvlog rtl/ascon_axil_wrapper.v
xvlog -sv sim/tb_ascon_axil_kat.sv
xelab tb_ascon_axil_kat -s kat_sim
xsim kat_sim -runall
```

### Luồng 2: Tổng hợp & Đi dây OOC trên Artix-7 + Đóng gói IP
```bash
vivado -mode batch -source scripts/synth_ooc_artix7.tcl
vivado -mode batch -source scripts/package_ascon_axil.tcl
```

### Luồng 3: Xây dựng toàn bộ SoC MicroBlaze & Chạy Benchmark SW vs. HW/SW (`xsim`)
1. Xây dựng project SoC:
   ```bash
   vivado -mode batch -source scripts/create_soc_ascon.tcl
   ```
2. Mở `build_soc/Ascon_SoC.xpr` bằng **Vivado** → bấm **`Run Simulation → Run Behavioral Simulation`** → gõ **`run all`** trong **Tcl Console** để thu lại đầy đủ bảng so sánh.
3. *(Tùy chọn)* Nếu muốn sửa code C trong `sw/main_benchmark_sim.c` và biên dịch lại `sw/ascon_bench.elf` bằng `mb-gcc` đi kèm Vivado:
   ```powershell
   mb-gcc -mlittle-endian "-mcpu=v11.0" -mxl-soft-mul -mxl-soft-div -O2 -nostdlib -ffreestanding `
     -Isw/mb_baremetal -Isw -T sw/mb_baremetal/lscript.ld `
     sw/mb_baremetal/crt0.S sw/mb_baremetal/libc_min.c sw/main_benchmark_sim.c `
     -lgcc -o sw/ascon_bench.elf
   ```

---

## 5. Tài liệu tham khảo (References)

1. **NIST SP 800-232** — *Ascon-Based Lightweight Cryptography Standards for Constrained Devices: Authenticated Encryption, Hash, and Extendable Output Functions*, National Institute of Standards and Technology (NIST): https://csrc.nist.gov/pubs/sp/800/232/final
2. **Ascon Official Website & Specification (IAIK, TU Graz)** — C. Dobraunig, M. Eichlseder, F. Mendel, M. Schläffer: https://ascon.iaik.tugraz.at/
3. **Ascon Hardware RTL Base (`rprimas/ascon-verilog`)** — R. Primas, *Hardware Implementations of Ascon*: https://github.com/rprimas/ascon-verilog *(lõi RTL cơ sở được port sang Vivado 2025.1, hiệu chỉnh reset đồng bộ / `xsim`, bọc cầu nối AXI4-Lite 32-bit và tích hợp vào SoC MicroBlaze Artix-7 trong dự án này)*.
4. **AMD / Xilinx Documentation:**
   - *UG984* — MicroBlaze Processor Reference Guide
   - *PG079* — AXI Timer v2.0 LogiCORE IP Product Guide
   - *PG142* — AXI UART Lite v2.0 LogiCORE IP Product Guide
   - *UG949* — UltraFast Design Methodology Guide for FPGAs and SoCs

