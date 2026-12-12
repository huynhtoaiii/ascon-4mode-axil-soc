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

## 2. Xây dựng SoC & Cấu hình địa chỉ (`soc_ascon.bd`)

```mermaid
flowchart LR
    CLK["clk_100MHz / reset_rtl_0"] --> CW["clk_wiz_0 (100 MHz)"] --> MB["microblaze_0 (32-bit)"]
    MB <-->|"ILMB / DLMB"| BRAM["Local BRAM (64 KB)"]
    MB <-->|"M_AXI_DP"| SMC["axi_smc (1S x 3M)"]
    SMC <-->|"M00"| ASC["Ascon IP @ 0x0001_0000"]
    SMC <-->|"M01"| UART["UARTLite @ 0x4060_0000"]
    SMC <-->|"M02"| TMR["AXI Timer @ 0x41C0_0000"]
```

- **Các khối chính (4 chân I/O: `clk_100MHz`, `reset_rtl_0`, `uart_rx`, `uart_tx`):**
  - `clk_wiz_0` + `rst_clk_wiz_0_100M`: cấp xung nhịp `100 MHz` (`10 ns/chu kỳ`) và reset mức thấp.
  - `microblaze_0` + `Local BRAM (64 KB)`: CPU 32-bit Little-Endian cấu hình tối giản (không Cache, không Barrel Shifter / HW Mul / Div).
  - `axi_smc`: kết nối CPU tới 3 ngoại vi AXI4-Lite (`Ascon IP`, `UARTLite`, `AXI Timer`).
- **Bản đồ địa chỉ (`Address Editor`):**

| Khối | Base Address | Range | Vai trò |
| :--- | :---: | :---: | :--- |
| **Local BRAM** (`DLMB` / `ILMB`) | `0x0000_0000` | `64K` (`0x0000_FFFF`) | RAM lệnh & dữ liệu (vừa khít dưới IP Ascon) |
| **IP Ascon 4-Mode** | `0x0001_0000` | `4K` (`0x0001_0FFF`) | 11 thanh ghi (`0x00–0x28`), `VERSION = 0xA5C00232` |
| **AXI Uartlite** | `0x4060_0000` | `64K` (`0x4060_FFFF`) | In kết quả qua UART (`TX_FIFO` tại `+0x04`) |
| **AXI Timer** | `0x41C0_0000` | `64K` (`0x41C0_FFFF`) | Bộ đếm 32-bit đo chu kỳ thật (`TCR0` tại `+0x08`) |

- **Điều khiển IP Ascon:** Ghi `CTRL` (`0x00`) để chọn mode lúc chạy (`1`: AEAD-Enc, `2`: AEAD-Dec, `3`: Hash256, `4`: XOF128, `5`: CXOF128), nạp khóa vào `KEY0..3` (`0x08–0x14`), gửi dữ liệu qua `BDI_CTRL/DATA` (`0x18/0x1C`) và đọc kết quả ở `BDO_DATA` (`0x20`).

---

## 3. Kết quả thực nghiệm (Artix-7 `xc7a200tfbv676-1 @ 100 MHz`)

### Tài nguyên, Định thời & Điện năng (Post-Route)

| Cấu hình | LUT | FF | BRAM | DSP | Fmax | Công suất |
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
