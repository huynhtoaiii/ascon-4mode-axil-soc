# Ascon 4-Mode (NIST SP 800-232) AXI4-Lite IP & Artix-7 MicroBlaze SoC

Bộ tăng tốc phần cứng **Ascon chuẩn NIST SP 800-232** hỗ trợ 4 chế độ (**AEAD128**, **Hash256**, **XOF128**, **CXOF128**) qua giao tiếp **AXI4-Lite 32-bit**, tích hợp vào **SoC MicroBlaze** trên **Artix-7 (`xc7a200tfbv676-1 @ 100 MHz`)** và so sánh **Pure SW vs. HW/SW Co-design**.

---

## 1. Cấu trúc thư mục

- `rtl/` — Mã nguồn RTL lõi Ascon 4-mode (`ascon_core.sv`, `asconp.sv`) & vỏ AXI4-Lite (`ascon_axil_core.sv`, `ascon_axil_wrapper.v`).
- `sim/` — Testbench kiểm chứng `200` NIST KAT (`tb_ascon_axil_kat.sv`) & đồng mô phỏng SoC (`tb_soc_benchmark.sv`).
- `sw/` — Driver HW (`ascon_axil_driver.h`), thư viện Pure SW (`ascon_sw_ref.h`), code benchmark (`main_benchmark_sim.c`) & file ELF sẵn (`ascon_bench.elf`).
- `kat/` — 4 bộ vector chuẩn NIST SP 800-232.
- `ip_repo/` — IP đóng gói sẵn cho Vivado (`user.org:crypto:ascon_sp800_232_axil:1.0`).
- `scripts/` — Script Tcl tự động tổng hợp OOC (`synth_ooc_artix7.tcl`), đóng gói IP (`package_ascon_axil.tcl`), dựng toàn bộ SoC (`create_soc_ascon.tcl`).
- `reports/` — Báo cáo Post-Route (`utilization.rpt`, `timing_summary.rpt`, `power.rpt`).

---

## 2. Kiến trúc & Cấu hình SoC (`soc_ascon.bd`)

```mermaid
flowchart LR
    CLK["clk_100MHz / reset_rtl_0"] --> CW["clk_wiz_0 (100 MHz)"] --> MB["microblaze_0 (32-bit)"]
    MB <-->|"ILMB / DLMB"| BRAM["Local BRAM (64 KB)"]
    MB <-->|"M_AXI_DP"| SMC["axi_smc (1S x 3M)"]
    SMC <-->|"M00"| ASC["Ascon IP @ 0x0001_0000"]
    SMC <-->|"M01"| UART["UARTLite @ 0x4060_0000"]
    SMC <-->|"M02"| TMR["AXI Timer @ 0x41C0_0000"]
```

### Bản đồ địa chỉ (`Address Editor`)

| Khối | Bus | Base Address | Range | Chức năng |
| :--- | :---: | :---: | :---: | :--- |
| `dlmb` / `ilmb_bram_if_cntlr` | `LMB` | `0x0000_0000` | `64K` (`0x0000_FFFF`) | RAM lệnh & dữ liệu MicroBlaze |
| `ascon_sp800_232_axil_0` | `M00_AXI` | `0x0001_0000` | `4K` (`0x0001_0FFF`) | IP tăng tốc Ascon 4 chế độ |
| `axi_uartlite_0` | `M01_AXI` | `0x4060_0000` | `64K` (`0x4060_FFFF`) | UART TX/RX (console) |
| `axi_timer_0` | `M02_AXI` | `0x41C0_0000` | `64K` (`0x41C0_FFFF`) | Bộ đếm chu kỳ 32-bit (`100 MHz`) |

### Cấu hình chính
- **`microblaze_0`:** Little-Endian, `Local Memory = 64 KB`, cấu hình tối giản (không Cache, không Barrel Shifter / HW Mul / Div).
- **`clk_wiz_0` & `axi_timer_0`:** Xung nhịp đồng bộ `100 MHz` (`10 ns/chu kỳ`), reset tích cực mức thấp; `axi_timer_0` chỉ bật Timer 0 đếm lên 32-bit.
- **Thanh ghi IP Ascon (`0x0001_0000 + offset`):**
  - `0x00 CTRL` (`mode[3:0]`: `1`=AEAD-Enc, `2`=AEAD-Dec, `3`=Hash256, `4`=XOF128, `5`=CXOF128; `start[4]`; `new_key[7]`)
  - `0x04 STATUS` (`idle[0]`, `bdi_ready[2]`, `bdo_valid[3]`, `auth[4]`, `auth_valid[5]`)
  - `0x08–0x14 KEY0..3` | `0x18 BDI_CTRL` | `0x1C BDI_DATA` | `0x20 BDO_DATA` | `0x24 XOF_OUT_WORDS` | `0x28 VERSION` (`0xA5C00232`)

---

## 3. Kết quả thực nghiệm (Artix-7 `xc7a200tfbv676-1 @ 100 MHz`)

### Tài nguyên, Định thời & Điện năng (Post-Route)

| Cấu hình | LUT | FF | BRAM | DSP | $F_{\max}$ | Công suất |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| **IP Ascon 4-Mode (OOC)** | `1.758` (1,31%) | `807` (0,30%) | `0` | `0` | `101.85 MHz` | `39 mW` dynamic |
| **Toàn SoC MicroBlaze** | `3.315` (2,48%) | `2.360` (0,88%) | `4` (16 KB) | `0` | `105.50 MHz` | `279 mW` total (`32 mW` Ascon) |

- **Kiểm chứng NIST KAT:** PASS **200/200** ở Behavioral, Post-Synthesis, Post-Impl Functional và Post-Impl Timing (SDF).

### So sánh tốc độ Pure SW vs. HW/SW Co-design (`Vivado xsim` + `AXI Timer @ 100 MHz`)

| Chế độ | Byte | SW Cycles | HW/SW Cycles | RTL Cycles | SW (Mbps) | HW/SW (Mbps) | Speedup | Chk |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| **AEAD128-Enc** | `16 / 64 / 256` | `30.512 / 45.792 / 106.907` | `7.607 / 15.046 / 44.807` | `82 / 118 / 262` | `0.41 – 1.91` | `1.68 – 4.57` | **`2.38× – 4.01×`** | `OK` |
| **AEAD128-Dec** | `16 / 64 / 256` | `30.592 / 45.871 / 106.987` | `8.017 / 15.457 / 45.217` | `82 / 118 / 262` | `0.41 – 1.91` | `1.59 – 4.52` | **`2.36× – 3.81×`** | `OK` |
| **Hash256** | `16 / 64 / 256` | `54.303 / 99.808 / 281.823` | `3.710 / 7.861 / 24.470` | `98 / 182 / 518` | `0.23 – 0.72` | `3.45 – 8.36` | **`11.51× – 14.63×`** | `OK` |
| **XOF128** | `16 / 64 / 256` | `54.303 / 99.807 / 281.823` | `3.724 / 7.876 / 24.484` | `98 / 182 / 518` | `0.23 – 0.72` | `3.43 – 8.36` | **`11.51× – 14.58×`** | `OK` |
| **CXOF128** | `16 / 64 / 256` | `77.452 / 122.955 / 304.972` | `5.462 / 9.615 / 26.222` | `140 / 224 / 560` | `0.16 – 0.67` | `2.34 – 7.81` | **`11.63× – 14.18×`** | `OK` |

---

## 4. Hướng dẫn Clone & Chạy lại (Vivado 2025.1+)

*(Trên Windows PowerShell, thêm Vivado vào `PATH` trước nếu cần:)*
```powershell
$env:PATH = "D:\ProgramFiles\Vivado\2025.1.1\Vivado\bin;D:\ProgramFiles\Vivado\2025.1.1\gnu\microblaze\nt\bin;" + $env:PATH
```

**1. Mô phỏng kiểm chứng RTL (`200/200` NIST KAT):**
```bash
xvlog -sv rtl/ascon_pkg.sv rtl/register.sv rtl/asconp.sv rtl/ascon_core.sv rtl/ascon_axil_core.sv
xvlog rtl/ascon_axil_wrapper.v
xvlog -sv sim/tb_ascon_axil_kat.sv
xelab tb_ascon_axil_kat -s kat_sim
xsim kat_sim -runall
```

**2. Tổng hợp OOC & Đóng gói IP:**
```bash
vivado -mode batch -source scripts/synth_ooc_artix7.tcl
vivado -mode batch -source scripts/package_ascon_axil.tcl
```

**3. Dựng lại toàn bộ SoC & Chạy Benchmark SW vs. HW/SW:**
```bash
vivado -mode batch -source scripts/create_soc_ascon.tcl
```
Sau đó mở `build_soc/Ascon_SoC.xpr` trong Vivado → **`Run Simulation → Run Behavioral Simulation`** → gõ **`run all`** trong **Tcl Console**.
