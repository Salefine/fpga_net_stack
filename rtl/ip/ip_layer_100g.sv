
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

    /* complete IP packets to the ethernet TX arbiter (standard axi4-stream) */
    output wire  [511:0] ip_tx_axis_tdata,
    output wire  [63:0] ip_tx_axis_tkeep,
    output wire        ip_tx_axis_tvalid,
    output wire        ip_tx_axis_tlast,
    output wire        ip_tx_axis_tuser,
    input  wire        ip_tx_axis_tready,

    /* IP packets from the ethertype demux */
    input  wire  [511:0] ip_rx_axis_tdata,
    input  wire  [63:0] ip_rx_axis_tkeep,
    input  wire        ip_rx_axis_tvalid,
    input  wire        ip_rx_axis_tlast,
    input  wire        ip_rx_axis_tuser,
    output wire        ip_rx_axis_tready,

    /* transport payload to the protocol demux */
    output wire  [511:0] udp_rx_axis_tdata,
    output wire  [63:0] udp_rx_axis_tkeep,
    output wire        udp_rx_axis_tvalid,
    output wire        udp_rx_axis_tlast,
    output wire        udp_rx_axis_tuser,
    input  wire        udp_rx_axis_tready,

    /* transport payload from the TX arbiter */
    input  wire  [511:0] udp_tx_axis_tdata,
    input  wire  [63:0] udp_tx_axis_tkeep,
    input  wire        udp_tx_axis_tvalid,
    input  wire        udp_tx_axis_tlast,
    input  wire        udp_tx_axis_tuser,
    output wire        udp_tx_axis_tready
);

ip_tx_100g ip_tx_inst(
    .ip_send_type(ip_send_type),
    .src_ip_addr (src_ip_addr),
    .dst_ip_addr (dst_ip_addr),

    .clk(clk),
    .rst(rst),

    /* transport payload (standard axi4-stream) */
    .udp_tx_axis_tdata(udp_tx_axis_tdata),
    .udp_tx_axis_tkeep(udp_tx_axis_tkeep),
    .udp_tx_axis_tvalid(udp_tx_axis_tvalid),
    .udp_tx_axis_tlast(udp_tx_axis_tlast),
    .udp_tx_axis_tuser(udp_tx_axis_tuser),
    .udp_tx_axis_tready(udp_tx_axis_tready),

    /* complete ip packets to the ethernet tx arbiter */
    .ip_tx_axis_tdata(ip_tx_axis_tdata),
    .ip_tx_axis_tkeep(ip_tx_axis_tkeep),
    .ip_tx_axis_tvalid(ip_tx_axis_tvalid),
    .ip_tx_axis_tlast(ip_tx_axis_tlast),
    .ip_tx_axis_tuser(ip_tx_axis_tuser),
    .ip_tx_axis_tready(ip_tx_axis_tready)

);

ip_rx_100g ip_rx_inst(
    .local_ip_addr   (src_ip_addr),
    .recv_dst_ip_addr(recv_dst_ip_addr),
    .recv_src_ip_addr(recv_src_ip_addr),
    .ip_payload_len  (ip_payload_len),
    .ip_type(ip_type),

    .clk(clk),
    .rst(rst),  	

    /* ip packets from the ethertype demux */
    .ip_rx_axis_tdata(ip_rx_axis_tdata),
    .ip_rx_axis_tkeep(ip_rx_axis_tkeep),
    .ip_rx_axis_tvalid(ip_rx_axis_tvalid),
    .ip_rx_axis_tlast(ip_rx_axis_tlast),
    .ip_rx_axis_tuser(ip_rx_axis_tuser),
    .ip_rx_axis_tready(ip_rx_axis_tready),

    /* transport payload to the protocol demux */
    .udp_rx_axis_tdata(udp_rx_axis_tdata),
    .udp_rx_axis_tkeep(udp_rx_axis_tkeep),
    .udp_rx_axis_tvalid(udp_rx_axis_tvalid),
    .udp_rx_axis_tlast(udp_rx_axis_tlast),
    .udp_rx_axis_tuser(udp_rx_axis_tuser),
    .udp_rx_axis_tready(udp_rx_axis_tready)
);

endmodule
`resetall