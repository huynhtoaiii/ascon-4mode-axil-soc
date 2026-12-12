`timescale 1ns / 1ps

/**
 * Full-SoC RTL Co-Simulation Testbench for Pure SW vs. HW/SW Co-design Benchmark
 * Instantiates soc_ascon_wrapper (MicroBlaze + 64KB BRAM + AXI Timer + Ascon IP + UART)
 *
 * How it works:
 *   1. Associate your compiled Vitis .elf file with microblaze_0 under Simulation Sources
 *      (Vivado -> Tools -> Associate ELF Files... -> Simulation Sources -> microblaze_0).
 *   2. Add this file as a Simulation Source and Set as Top.
 *   3. Click Run Simulation -> Run Behavioral Simulation -> Run All.
 *   4. Characters written by MicroBlaze to AXI Uartlite TX_FIFO (offset 0x04) are snooped
 *      directly from the AXI bus and printed immediately to the Vivado Tcl Console
 *      (0 baudrate delay!). Simulation ends automatically when CPU sends EOT (0x04).
 */
module tb_soc_benchmark;

    reg  clk_100MHz  = 1'b0;
    reg  reset_rtl_0 = 1'b0;  // Active-low reset
    reg  uart_rxd    = 1'b1;
    wire uart_txd;

    /* 100 MHz system clock (10 ns period) */
    always #5 clk_100MHz = ~clk_100MHz;

    /* Instantiate the full Artix-7 MicroBlaze SoC Block Design wrapper */
    soc_ascon_wrapper dut (
        .clk_100MHz     (clk_100MHz),
        .reset_rtl_0    (reset_rtl_0),
        .uart_rtl_0_rxd (uart_rxd),
        .uart_rtl_0_txd (uart_txd)
    );

    initial begin
        $display("=== [tb_soc_benchmark] Starting Full-SoC MicroBlaze Co-Simulation @ 100 MHz ===");
        reset_rtl_0 = 1'b0;
        #250;
        reset_rtl_0 = 1'b1;
        $display("=== [tb_soc_benchmark] Reset released, waiting for clk_wiz_0 lock & MicroBlaze boot... ===");
    end

    /* Snoop AXI4-Lite writes to axi_uartlite_0 (axi_smc_M01_AXI) for instant console print */
    reg aw_is_tx = 1'b0;

    always @(posedge dut.soc_ascon_i.microblaze_0_Clk) begin
        if (!dut.soc_ascon_i.rst_clk_wiz_0_100M_peripheral_aresetn) begin
            aw_is_tx <= 1'b0;
        end else begin
            /* Track AXI Write Address handshake to TX_FIFO (offset 0x4) */
            if (dut.soc_ascon_i.axi_smc_M01_AXI_AWVALID &&
                dut.soc_ascon_i.axi_smc_M01_AXI_AWREADY) begin
                aw_is_tx <= (dut.soc_ascon_i.axi_smc_M01_AXI_AWADDR[3:0] == 4'h4);
            end

            /* Capture AXI Write Data handshake */
            if (dut.soc_ascon_i.axi_smc_M01_AXI_WVALID &&
                dut.soc_ascon_i.axi_smc_M01_AXI_WREADY) begin
                if (aw_is_tx ||
                    (dut.soc_ascon_i.axi_smc_M01_AXI_AWVALID &&
                     dut.soc_ascon_i.axi_smc_M01_AXI_AWADDR[3:0] == 4'h4)) begin
                    if (dut.soc_ascon_i.axi_smc_M01_AXI_WDATA[7:0] == 8'h04) begin
                        $display("\n=== [tb_soc_benchmark] Received EOT (0x04) at time %0t ns. Finishing simulation. ===", $time);
                        $finish;
                    end else begin
                        $write("%c", dut.soc_ascon_i.axi_smc_M01_AXI_WDATA[7:0]);
                    end
                end
                aw_is_tx <= 1'b0;
            end
        end
    end

endmodule
