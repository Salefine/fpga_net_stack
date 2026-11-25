/****************************************************************************
 * @file    ip_rx_100g.sv
 * @brief  
 * @author  zzhi (zzhi4832@gmail.com)
 * @version 1.0
 * @date    2026-11-22
 * 
 * @par :
 * ___________________________________________________________________________
 * |    Date       |  Version    |       Author     |       Description      |
 * |---------------|-------------|------------------|------------------------|
 * |               |   v1.0      |    zzhi          | ip tx 100g             |
 * |---------------|-------------|------------------|------------------------|
 * 
 * @copyright Copyright (c) 2026 zzhi
 * ***************************************************************************/


`resetall
`timescale 1ns / 1ps
`default_nettype wire

`include "define.svh"

module ip_rx_100g(

    input   logic[31:0]  local_ip_addr   ,
    output  logic[31:0]  recv_dst_ip_addr,
    output  logic[31:0]  recv_src_ip_addr,
    output  logic[15:0]  ip_payload_len  ,
    output  logic[15:0]  ip_type,

    input  logic clk,
    input  logic rst,  
	
    /* ip tx axis interface */			
    axis_if.slave ip_rx_axis,

    /* tx axis interface to frame */			
    axis_if.master udp_rx_axis
);

endmodule

`resetall