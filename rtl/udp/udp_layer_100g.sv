/****************************************************************************
 * @file    udp_layer_100g.v
 * @brief  
 * @author  zzhi (zzhi4832@gmail.com)
 * @version 1.0
 * @date    2026-10-22
 * 
 * @par :
 * ___________________________________________________________________________
 * |    Date       |  Version    |       Author     |       Description      |
 * |---------------|-------------|------------------|------------------------|
 * |               |   v1.0      |    zzhi          | udp layer              |
 * |---------------|-------------|------------------|------------------------|
 * 
 * @copyright Copyright (c) 2026 zzhi
 * @date    2026-10-22
 * ***************************************************************************/

`resetall
`timescale 1ns / 1ps
`default_nettype wire

`include "define.svh"

module udp_layer_100g(
    input   logic   clk,
    input   logic   rst,

    /* configuration (from the stack-level / VIO registers) */
    input   logic [31:0]  src_ip_addr,         // local address (pseudo-header, tx)
    input   logic [31:0]  dst_ip_addr,         // remote address (pseudo-header, tx)
    input   logic [15:0]  udp_src_port,        // local port (tx source / rx filter)
    input   logic [15:0]  udp_dst_port,        // remote port (tx destination / rx filter)
    input   logic         configure_done,      // ARP resolution completed, tx enabled

    /* receive metadata from the IP layer */
    input   logic [31:0]  recv_dst_ip_addr,    // destination address of the current frame
    input   logic [31:0]  recv_src_ip_addr,    // source address of the current frame

    axis_if.rx_master app_rx_axis,
    axis_if.rx_slave  udp_rx_axis,
    axis_if.master    udp_tx_axis,
    axis_if.slave     app_tx_axis
);

udp_tx_100g tx_inst(
    .src_ip_addr(src_ip_addr),     
    .dst_ip_addr(dst_ip_addr),                                     
    .udp_src_port(udp_src_port),   
    .udp_dst_port(udp_dst_port),    
    .configure_done(configure_done),
	.clk(clk),
    .rst(rst),	  
    .app_tx_axis_if(app_tx_axis),
	.udp_tx_axis_if(udp_tx_axis) 
);

udp_rx_100g rx_inst(
    .recv_src_ip_addr(recv_src_ip_addr),
    .recv_dst_ip_addr(recv_dst_ip_addr),
    .local_udp_port(udp_src_port),
    .dst_udp_port(udp_dst_port),
    .clk(clk),
    .rst(rst),
    .udp_rx_axis_if(udp_rx_axis),
    .app_rx_axis_if(app_rx_axis)
);

endmodule

`resetall