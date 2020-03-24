// Copyright 1986-2019 Xilinx, Inc. All Rights Reserved.
// --------------------------------------------------------------------------------
// Tool Version: Vivado v.2019.2 (win64) Build 2708876 Wed Nov  6 21:40:23 MST 2019
// Date        : Sat Mar 21 21:24:53 2020
// Host        : DESKTOP-7PUGGAC running 64-bit major release  (build 9200)
// Command     : write_verilog -force -mode synth_stub
//               D:/FPGA/WF3/src/hardware/project_1.srcs/sources_1/ip/wb_fifo/wb_fifo_stub.v
// Design      : wb_fifo
// Purpose     : Stub declaration of top-level module interface
// Device      : xc7s50csga324-1
// --------------------------------------------------------------------------------

// This empty module with port declaration file causes synthesis tools to infer a black box for IP.
// The synthesis directives are for Synopsys Synplify support to prevent IO buffer insertion.
// Please paste the declaration into a Verilog source file or add the file as an additional source.
(* x_core_info = "fifo_generator_v13_2_5,Vivado 2019.2" *)
module wb_fifo(rst, wr_clk, rd_clk, din, wr_en, rd_en, dout, full, 
  empty)
/* synthesis syn_black_box black_box_pad_pin="rst,wr_clk,rd_clk,din[38:0],wr_en,rd_en,dout[38:0],full,empty" */;
  input rst;
  input wr_clk;
  input rd_clk;
  input [38:0]din;
  input wr_en;
  input rd_en;
  output [38:0]dout;
  output full;
  output empty;
endmodule
