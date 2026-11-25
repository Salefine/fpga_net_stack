
/*
 * ip_layer_100g integrates the two halves of the IPv4 layer:
 *
 *   ip_rx_100g: parses/validates the IPv4 header (checksum, destination-IP
 *          filter), strips it, realigns the payload to the transport
 *          boundary, drops the ethernet padding that follows the IP packet
 *          and exports src/dst address + protocol metadata
 *   ip_tx_100g: builds the IPv4 header (length, id, checksum) around the
 *          transport payload and streams the complete IP packet
 *
 * The protocol demux (UDP / ICMP / TCP ...) lives above this module:
 * it switches on ip_type and drives ip_rx_axis_tready; the transport
 * arbiter feeding ip_tx_axis_* selects the sender via ip_send_type.
 */



`resetall
`timescale 1ns / 1ps
`default_nettype wire

module ip_layer_100g(
    input logic  clk,
    input logic  rst,
    /* configuration (from the stack-level address registers) */
    input   wire [31:0]  src_ip_addr,    // tx header source address
    input   wire [31:0]  dst_ip_addr,    // tx header destination address
    input   wire [7:0]   ip_send_type,   // tx protocol number (from the TX arbiter)

    output  wire [31:0]  recv_src_ip_addr,   // source address of the current frame
    output  wire [31:0]  recv_dst_ip_addr,   // destination address of the current frame
    output  wire [15:0]  ip_type,            // protocol number of the current frame
    output  wire [15:0]  ip_payload_len,     // total_length - IHL*4

    /* transport payload from the TX arbiter */
    axis_if.master ip_tx_axis,
    /* IP packets from the ethertype demux (ethertype 0x0800) */
    axis_if.slave  ip_rx_axis,
    /* transport payload + metadata to the protocol demux */
    axis_if.master udp_rx_axis,
    /* complete IP packets to the ethernet TX arbiter */
    axis_if.slave  udp_tx_axis
);

ip_tx_100g ip_tx_inst(
    .ip_send_type(ip_send_type),
    .src_ip_addr (src_ip_addr),
    .dst_ip_addr (dst_ip_addr),

    .clk(clk),
    .rst(rst),

    .udp_tx_axis(udp_tx_axis),
    .ip_tx_axis(ip_tx_axis)

);

ip_rx_100g ip_rx_inst(
    .local_ip_addr   (src_ip_addr),
    .recv_dst_ip_addr(recv_dst_ip_addr),
    .recv_src_ip_addr(recv_src_ip_addr),
    .ip_payload_len  (ip_payload_len),
    .ip_type(ip_type),

    .clk(clk),
    .rst(rst),  	

    .ip_rx_axis (ip_rx_axis),		
    .udp_rx_axis(udp_rx_axis)
);

endmodule
`resetall