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

    /* application receive (standard axi4-stream) */
    output wire  [511:0] app_rx_axis_tdata,
    output wire  [63:0] app_rx_axis_tkeep,
    output wire        app_rx_axis_tvalid,
    output wire        app_rx_axis_tlast,
    output wire        app_rx_axis_tuser,
    input  wire        app_rx_axis_tready,

    /* udp datagrams from the ip layer */
    input  wire  [511:0] udp_rx_axis_tdata,
    input  wire  [63:0] udp_rx_axis_tkeep,
    input  wire        udp_rx_axis_tvalid,
    input  wire        udp_rx_axis_tlast,
    input  wire        udp_rx_axis_tuser,
    output wire        udp_rx_axis_tready,

    /* udp datagrams to the ip layer */
    output wire  [511:0] udp_tx_axis_tdata,
    output wire  [63:0] udp_tx_axis_tkeep,
    output wire        udp_tx_axis_tvalid,
    output wire        udp_tx_axis_tlast,
    output wire        udp_tx_axis_tuser,
    input  wire        udp_tx_axis_tready,

    /* application transmit */
    input  wire  [511:0] app_tx_axis_tdata,
    input  wire  [63:0] app_tx_axis_tkeep,
    input  wire        app_tx_axis_tvalid,
    input  wire        app_tx_axis_tlast,
    input  wire        app_tx_axis_tuser,
    output wire        app_tx_axis_tready
);

udp_tx_100g tx_inst(
    .src_ip_addr(src_ip_addr),     
    .dst_ip_addr(dst_ip_addr),                                     
    .udp_src_port(udp_src_port),   
    .udp_dst_port(udp_dst_port),    
    .configure_done(configure_done),
	.clk(clk),
    .rst(rst),	  
    /* application payload (standard axi4-stream) */
    .app_tx_axis_tdata(app_tx_axis_tdata),
    .app_tx_axis_tkeep(app_tx_axis_tkeep),
    .app_tx_axis_tvalid(app_tx_axis_tvalid),
    .app_tx_axis_tlast(app_tx_axis_tlast),
    .app_tx_axis_tuser(app_tx_axis_tuser),
    .app_tx_axis_tready(app_tx_axis_tready),

    /* udp datagrams to the ip layer */
    .udp_tx_axis_tdata(udp_tx_axis_tdata),
    .udp_tx_axis_tkeep(udp_tx_axis_tkeep),
    .udp_tx_axis_tvalid(udp_tx_axis_tvalid),
    .udp_tx_axis_tlast(udp_tx_axis_tlast),
    .udp_tx_axis_tuser(udp_tx_axis_tuser),
    .udp_tx_axis_tready(udp_tx_axis_tready)
);

udp_rx_100g rx_inst(
    .recv_src_ip_addr(recv_src_ip_addr),
    .recv_dst_ip_addr(recv_dst_ip_addr),
    .local_udp_port(udp_src_port),
    .dst_udp_port(udp_dst_port),
    .clk(clk),
    .rst(rst),
    /* udp datagrams from the ip layer */
    .udp_rx_axis_tdata(udp_rx_axis_tdata),
    .udp_rx_axis_tkeep(udp_rx_axis_tkeep),
    .udp_rx_axis_tvalid(udp_rx_axis_tvalid),
    .udp_rx_axis_tlast(udp_rx_axis_tlast),
    .udp_rx_axis_tuser(udp_rx_axis_tuser),
    .udp_rx_axis_tready(udp_rx_axis_tready),

    /* udp payload to the application */
    .app_rx_axis_tdata(app_rx_axis_tdata),
    .app_rx_axis_tkeep(app_rx_axis_tkeep),
    .app_rx_axis_tvalid(app_rx_axis_tvalid),
    .app_rx_axis_tlast(app_rx_axis_tlast),
    .app_rx_axis_tuser(app_rx_axis_tuser),
    .app_rx_axis_tready(app_rx_axis_tready)
);

endmodule

`resetall