# Unified 4-Mode Ascon (NIST SP 800-232) Hardware Accelerator & Artix-7 MicroBlaze SoC

Thiết kế, kiểm chứng và đánh giá thực nghiệm bộ tăng tốc phần cứng mật mã nhẹ **Ascon theo chuẩn NIST SP 800-232** hỗ trợ đầy đủ **4 chế độ** (**Ascon-AEAD128**, **Ascon-Hash256**, **Ascon-XOF128**, **Ascon-CXOF128**) qua giao tiếp **AXI4-Lite 32-bit**, tích hợp vào hệ thống **SoC MicroBlaze** trên FPGA **Xilinx Artix-7 (`xc7a200tfbv676-1`)** và so sánh hiệu năng **Pure Software vs. HW/SW Co-design**.

---

## 1. Cấu trúc thư mục Repository

```text
.
├── rtl/                        # Mã nguồn RTL (SystemVerilog + Verilog-2001 AXI4-Lite top)
│   ├── ascon_axil_wrapper.v    # Lớp vỏ Verilog-2001 Top cho Vivado Block Design
│   ├── ascon_axil_core.sv      # Cầu nối AXI4-Lite (11 thanh ghi, Key Auto-Loader, BDI/BDO)
│   ├── ascon_core.sv           # Lõi mật mã hợp nhất 4 chế độ (FSM 19 trạng thái)
│   ├── asconp.sv               # Hoán vị Ascon-p 320-bit (UROL=1 vòng/chu kỳ)
│   ├── ascon_pkg.sv            # Định nghĩa hằng số IV, mode, padding/mask
│   └── register.sv             # Thanh ghi đồng bộ
├── sim/                        # Testbench kiểm chứng RTL & đồng mô phỏng toàn SoC
│   ├── tb_ascon_axil.sv        # Testbench kiểm tra nhanh 4 chế độ
│   ├── tb_ascon_axil_kat.sv    # Testbench tự động 200 vector NIST KAT (Behavioral & SDF)
│   └── tb_soc_benchmark.sv     # Testbench toàn SoC MicroBlaze (bắt AXI TX_FIFO in tức thì)
├── sw/                         # Driver C, thư viện Pure SW & ứng dụng đo benchmark
│   ├── ascon_axil_driver.h     # Driver HW/SW Co-design qua thanh ghi AXI4-Lite
│   ├── ascon_sw_ref.h          # Thư viện Pure SW C99 đủ 4 mode (PASS 4.228/4.228 NIST KAT)
│   ├── main_demo.c             # Demo bare-metal 4 chế độ cho Vitis
│   ├── main_benchmark.c        # Benchmark bản chạy trên kit vật lý (16 B .. 4096 B)
│   ├── main_benchmark_sim.c    # Benchmark bản tối ưu cho Vivado xsim (16 B .. 256 B)
│   ├── ascon_bench.elf         # File ELF biên dịch sẵn bằng mb-gcc -O2 (22 KB / 64 KB BRAM)
│   └── mb_baremetal/           # Startup (crt0.S), Linker Script (lscript.ld), xparameters.h
├── kat/                        # 4 bộ vector kiểm chứng chính thức NIST SP 800-232
├── ip_repo/                    # IP đóng gói sẵn chuẩn Vivado (user.org:crypto:ascon_sp800_232_axil:1.0)
├── scripts/                    # Script tự động hóa (tổng hợp OOC, đóng gói IP, dựng SoC)
│   ├── synth_ooc_artix7.tcl    # Tổng hợp & đi dây OOC trên xc7a200tfbv676-1 @ 100 MHz
│   ├── package_ascon_axil.tcl  # Đóng gói IP sạch cho Vivado Block Design
│   ├── create_soc_ascon.tcl    # Tái dựng toàn bộ project MicroBlaze SoC + gắn testbench/ELF
│   └── ascon_ref.py            # Tham chiếu Python NIST SP 800-232
└── reports/                    # Báo cáo Post-Route (Utilization, Timing, Power)
```

---

## 2. Kết quả thực nghiệm trên Artix-7 (`xc7a200tfbv676-1 @ 100 MHz`)

### 2.1. Tài nguyên, Tần số & Điện năng (Post-Implementation)

| Cấu hình | Slice LUTs | Slice FFs | BRAM36 | DSP | WNS (@ 100 MHz) | $F_{\max}$ | Công suất |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| **IP Ascon 4-Mode (OOC Standalone)** | `1.758` (1,31%) | `807` (0,30%) | `0` | `0` | `+0.182 ns` | `101.85 MHz` | `39 mW` dynamic (`161 mW` total) |
| **Toàn hệ thống MicroBlaze SoC** | `3.315` (2,48%) | `2.360` (0,88%) | `4` (16 KB RAM) | `0` | `+0.523 ns` | `105.50 MHz` | `279 mW` total (`32 mW` riêng Ascon IP) |

- **Kiểm chứng NIST KAT:** PASS **200/200** vector ở cả 4 mức (*Behavioral*, *Post-Synthesis*, *Post-Implementation Functional*, và *Post-Implementation Timing SDF*).

### 2.2. So sánh hiệu năng Pure SW vs. HW/SW Co-design (Đo trực tiếp trên Vivado `xsim` bằng `AXI Timer @ 100 MHz`)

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

---

## 3. Hướng dẫn Clone & Chạy lại trên máy khác (Yêu cầu: Vivado 2025.1+)

> **Lưu ý trên Windows PowerShell:** Nếu chưa thêm Vivado vào biến môi trường `PATH`, chạy trước 1 dòng sau (đổi đường dẫn theo máy bạn):
> ```powershell
> $env:PATH = "D:\ProgramFiles\Vivado\2025.1.1\Vivado\bin;D:\ProgramFiles\Vivado\2025.1.1\gnu\microblaze\nt\bin;" + $env:PATH
> ```

### Luồng 1: Chạy kiểm chứng RTL `200/200` NIST KAT (~10 giây)
```bash
xvlog -sv rtl/ascon_pkg.sv rtl/register.sv rtl/asconp.sv rtl/ascon_core.sv rtl/ascon_axil_core.sv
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

### Luồng 3: Tái dựng toàn bộ SoC MicroBlaze & Chạy Benchmark SW vs. HW/SW (`xsim`)
1. Dựng project SoC tự động (tạo `build_soc/Ascon_SoC.xpr`, tự nối Block Design + gắn `tb_soc_benchmark.sv` + nạp sẵn `sw/ascon_bench.elf`):
   ```bash
   vivado -mode batch -source scripts/create_soc_ascon.tcl
   ```
2. Mở `build_soc/Ascon_SoC.xpr` bằng **Vivado** → bấm **`Run Simulation → Run Behavioral Simulation`** → gõ **`run all`** trong **Tcl Console** để thu lại đầy đủ bảng 15/15 phép đo.
3. *(Tùy chọn)* Nếu muốn sửa code C trong `sw/main_benchmark_sim.c` và biên dịch lại `sw/ascon_bench.elf` bằng `mb-gcc` đi kèm Vivado:
   ```powershell
   mb-gcc -mlittle-endian "-mcpu=v11.0" -mxl-soft-mul -mxl-soft-div -O2 -nostdlib -ffreestanding `
     -Isw/mb_baremetal -Isw -T sw/mb_baremetal/lscript.ld `
     sw/mb_baremetal/crt0.S sw/mb_baremetal/libc_min.c sw/main_benchmark_sim.c `
     -lgcc -o sw/ascon_bench.elf
   ```
