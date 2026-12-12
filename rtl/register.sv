// Licensed under the Creative Commons 1.0 Universal License (CC0)
// Adapted from rprimas/ascon-verilog for Vivado synthesis compatibility.

`timescale 1 ns / 1 ps

module register #(
    parameter int unsigned           DATA_WIDTH = 32,
    parameter logic [DATA_WIDTH-1:0] RST_VALUE  = '0
) (
    input  logic                  clk,
    input  logic                  rst,
    input  logic [DATA_WIDTH-1:0] data_d,
    output logic [DATA_WIDTH-1:0] data_q
);

  always_ff @(posedge clk or posedge rst) begin : register_update
    if (rst) begin
      data_q <= RST_VALUE;
    end else begin
      data_q <= data_d;
    end
  end

endmodule
