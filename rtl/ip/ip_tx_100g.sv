/****************************************************************************
 * @file    ip_tx_100g.sv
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

module ip_tx_100g(
    input  logic [7:0]    ip_send_type,
    input  logic [31:0]   src_ip_addr ,
    input  logic [31:0]   dst_ip_addr ,

    input  logic clk,
    input  logic rst,  
	
    /* ip tx axis interface */			
    axis_if.slave udp_tx_axis,

    /* tx axis interface to frame */			
    axis_if.master ip_tx_axis
);

endmodule

`resetall