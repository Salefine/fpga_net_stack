/****************************************************************************
 * @file    fpga_udp_100g.sv
 * @brief   100 Gbps UDP/IPv4 stack: ARP + IPv4 + UDP (+ optional ICMP)
 * @author  zzhi (zzhi4832@gmail.com)
 * @version 1.0
 * @date    2025-01-22
 * 
 * @par :
 * ___________________________________________________________________________
 * |    Date       |  Version    |       Author     |       Description      |
 * |---------------|-------------|------------------|------------------------|
 * |               |   v1.0      |    zzhi          | fpga udp stack 100Gbps |
 * |---------------|-------------|------------------|------------------------|
 * 
 * @copyright Copyright (c) 2026 zzhi
 * ***************************************************************************/

`resetall
`timescale 1ns / 1ps
`default_nettype none

`include "define.svh"

/*
 * Receive path
 *
 *   mac_rx_axis -> eth_axis_layer (strip the ethernet header)
 *                          |
 *                  ethertype demux
 *                  |              |
 *             arp_layer      ip_layer_100g (checksum, dst-IP filter,
 *                  |          |             padding trim)
 *                  |     ip_type demux
 *                  |     |             |
 *                  |  udp_layer_100g  icmp_layer
 *                  |     |             |
 *                  |  app_rx_axis      |
 *                  |                   |
 * Transmit path    |                   |
 *   udp_layer_100g -> IP TX arbiter <--+
 *                          |
 *                    ip_layer_100g (add the IPv4 header)
 *                          |
 *                    MAC TX arbiter <-- arp_layer
 *                          |
 *                  eth_axis_layer (add the ethernet header) -> mac_tx_axis
 *
 * The datapath is 512 bit (64 bytes per beat) throughout, which is what the
 * udp_rx_100g / udp_tx_100g / ip_rx_100g / ip_tx_100g halves are written for.
 * The ethernet pad of short frames is stripped by ip_rx_100g, so the
 * transport layer only ever sees the real UDP/ICMP payload.
 *
 * Application side note: both directions carry AXI4-Stream backpressure
 * (udp_rx_100g freezes its input while its output FIFO is nearly full, and
 * lowers its own input tready accordingly), so the application may stall
 * app_rx_axis without losing payload beats.
 *
 * Interface style: every port of this stack is a plain AXI4-Stream bundle
 * (<name>_tdata/_tkeep/_tvalid/_tlast/_tuser/_tready), i.e. no SystemVerilog
 * interface is used, so the stack connects directly to Xilinx IP
 * (axis_data_fifo, axi_dma, ...).  512 bit data / 64 bit keep.
 */
module fpga_udp_100g #(
    // AXI4-Stream datapath width.  512 bit = 64 bytes per beat, i.e. 100 Gbps
    // at the ~156 MHz the 100G MAC runs at.  KEEP_WIDTH >= 28 is required by
    // the single-beat ARP header snoop below.
    parameter integer DATA_WIDTH = 512,
    parameter integer KEEP_WIDTH = DATA_WIDTH / 8,

    // instantiate the ICMP echo responder
    parameter integer ICMP_EN    = 1,

    // ARP request retry / timeout, in clock cycles
    parameter integer REQUEST_RETRY_COUNT    = 4,
    parameter integer REQUEST_RETRY_INTERVAL = 125000000*2,
    parameter integer REQUEST_TIMEOUT        = 125000000*30
)(
    input   wire    clk,
    input   wire    rst,

    /* descriptor: a single pulse latches the addresses below and starts the
     * ARP resolution of dst_ip_addr */
    input   wire    desc_axis_tvalid,
    output  wire    desc_axis_tready,
    output  wire    configuration_done,

    input   wire [31:0]  src_ip_addr,
    input   wire [31:0]  gateway_ip_addr,
    input   wire [31:0]  subnet_mask,
    input   wire [31:0]  dst_ip_addr,
    input   wire [47:0]  src_mac_addr,
    input   wire [15:0]  udp_src_port,
    input   wire [15:0]  udp_dst_port,

    /* application side: received payload out, transmit payload in */
    /* application receive (standard axi4-stream) */
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 app_rx_axis TDATA" *)
    output wire  [DATA_WIDTH-1:0] app_rx_axis_tdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 app_rx_axis TKEEP" *)
    output wire  [KEEP_WIDTH-1:0] app_rx_axis_tkeep,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 app_rx_axis TVALID" *)
    output wire        app_rx_axis_tvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 app_rx_axis TLAST" *)
    output wire        app_rx_axis_tlast,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 app_rx_axis TUSER" *)
    output wire        app_rx_axis_tuser,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 app_rx_axis TREADY" *)
    input  wire        app_rx_axis_tready,

    /* application transmit */
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 app_tx_axis TDATA" *)
    input  wire  [DATA_WIDTH-1:0] app_tx_axis_tdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 app_tx_axis TKEEP" *)
    input  wire  [KEEP_WIDTH-1:0] app_tx_axis_tkeep,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 app_tx_axis TVALID" *)
    input  wire        app_tx_axis_tvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 app_tx_axis TLAST" *)
    input  wire        app_tx_axis_tlast,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 app_tx_axis TUSER" *)
    input  wire        app_tx_axis_tuser,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 app_tx_axis TREADY" *)
    output wire        app_tx_axis_tready,

    /* MAC receive */
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 mac_rx_axis TDATA" *)
    input  wire  [DATA_WIDTH-1:0] mac_rx_axis_tdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 mac_rx_axis TKEEP" *)
    input  wire  [KEEP_WIDTH-1:0] mac_rx_axis_tkeep,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 mac_rx_axis TVALID" *)
    input  wire        mac_rx_axis_tvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 mac_rx_axis TLAST" *)
    input  wire        mac_rx_axis_tlast,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 mac_rx_axis TUSER" *)
    input  wire        mac_rx_axis_tuser,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 mac_rx_axis TREADY" *)
    output wire        mac_rx_axis_tready,

    /* MAC transmit */
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 mac_tx_axis TDATA" *)
    output wire  [DATA_WIDTH-1:0] mac_tx_axis_tdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 mac_tx_axis TKEEP" *)
    output wire  [KEEP_WIDTH-1:0] mac_tx_axis_tkeep,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 mac_tx_axis TVALID" *)
    output wire        mac_tx_axis_tvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 mac_tx_axis TLAST" *)
    output wire        mac_tx_axis_tlast,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 mac_tx_axis TUSER" *)
    output wire        mac_tx_axis_tuser,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 mac_tx_axis TREADY" *)
    input  wire        mac_tx_axis_tready
);

localparam [15:0] ETHERTYPE_IP  = 16'h0800;
localparam [15:0] ETHERTYPE_ARP = 16'h0806;
localparam [15:0] IP_PROTO_ICMP = 16'h0001;
localparam [15:0] IP_PROTO_UDP  = 16'h0011;

//=============================================================================
// descriptor + ARP resolution / configuration
//=============================================================================
reg         desc_axis_tready_reg = 1'b0;
reg  [31:0] src_ip_addr_reg = 32'd0;
reg  [31:0] dst_ip_addr_reg = 32'd0;
reg  [47:0] src_mac_addr_reg = 48'd0;

reg         arp_request_start = 1'b0;
reg         arp_request_valid = 1'b0;
reg  [31:0] arp_request_ip    = 32'd0;
reg         configuration_done_reg = 1'b0;
reg         arp_response_ready     = 1'b0;
reg  [47:0] arp_resolved_mac_reg   = 48'd0;

wire        arp_request_ready;
wire        arp_response_valid;
wire        arp_response_error;
wire [47:0] arp_response_mac;

assign desc_axis_tready   = desc_axis_tready_reg;
assign configuration_done = configuration_done_reg;

always @(posedge clk) begin
    if (rst) begin
        desc_axis_tready_reg <= 1'b0;
        src_ip_addr_reg      <= 32'd0;
        dst_ip_addr_reg      <= 32'd0;
        src_mac_addr_reg     <= 48'd0;
        arp_request_start    <= 1'b0;
    end else if (desc_axis_tready_reg & desc_axis_tvalid) begin
        desc_axis_tready_reg <= 1'b0;
        arp_request_start    <= 1'b0;
    end else if (desc_axis_tvalid) begin
        desc_axis_tready_reg <= 1'b1;
        arp_request_start    <= 1'b1;
        src_ip_addr_reg      <= src_ip_addr;
        dst_ip_addr_reg      <= dst_ip_addr;
        src_mac_addr_reg     <= src_mac_addr;
    end
end

always @(posedge clk) begin
    if (rst) begin
        arp_request_valid <= 1'b0;
        arp_request_ip    <= 32'd0;
    end else if (arp_request_valid && arp_request_ready) begin
        arp_request_valid <= 1'b0;
        arp_request_ip    <= 32'd0;
    end else if (arp_request_start) begin
        arp_request_valid <= 1'b1;
        arp_request_ip    <= dst_ip_addr;
    end
end

always @(posedge clk) begin
    if (rst) begin
        configuration_done_reg <= 1'b0;
        arp_response_ready     <= 1'b0;
    end else if (desc_axis_tready_reg & desc_axis_tvalid) begin
        configuration_done_reg <= 1'b0;
    end else if (arp_response_valid && arp_response_ready) begin
        arp_response_ready <= 1'b0;
        // a failed resolution (retries exhausted) must not report the
        // configuration as done: the transmit path would have no target MAC
        if (!arp_response_error)
            configuration_done_reg <= 1'b1;
    end else if (arp_response_valid) begin
        arp_response_ready <= 1'b1;
    end
end

// arp_layer holds arp_response_mac stable through the valid/ready handshake;
// capture it on the successful handshake and keep it until the next successful
// resolution.  It is the ethernet destination MAC of every IP frame.
always @(posedge clk) begin
    if (rst) begin
        arp_resolved_mac_reg <= 48'd0;
    end else if (arp_response_valid && arp_response_ready && !arp_response_error) begin
        arp_resolved_mac_reg <= arp_response_mac;
    end
end

//=============================================================================
// ethernet frame receive: header strip + ethertype demux
//=============================================================================
wire [47:0] eth_rx_dest_mac;
wire [47:0] eth_rx_src_mac;
wire [15:0] eth_rx_type;

wire [DATA_WIDTH-1:0] mac2frame_tdata;
wire [KEEP_WIDTH-1:0] mac2frame_tkeep;
wire                  mac2frame_tvalid;
wire                  mac2frame_tlast;
wire                  mac2frame_tready;
wire                  mac2frame_tuser;

// ARP path (28 byte ARP packet only, see arp_layer)
wire [DATA_WIDTH-1:0] frame2arp_tdata;
wire [KEEP_WIDTH-1:0] frame2arp_tkeep;
wire                  frame2arp_tvalid;
wire                  frame2arp_tlast;
wire                  frame2arp_tready;
wire                  frame2arp_tuser;

wire [DATA_WIDTH-1:0] arp_tx_tdata;
wire [KEEP_WIDTH-1:0] arp_tx_tkeep;
wire                  arp_tx_tvalid;
wire                  arp_tx_tlast;
wire                  arp_tx_tready;
wire                  arp_tx_tuser;

// IP path: bridged onto u_ip_rx_if for ip_layer_100g
wire [DATA_WIDTH-1:0] frame2ip_tdata;
wire [KEEP_WIDTH-1:0] frame2ip_tkeep;
wire                  frame2ip_tvalid;
wire                  frame2ip_tlast;
wire                  frame2ip_tuser;
wire                  frame2ip_tready;

assign frame2arp_tdata  = (eth_rx_type == ETHERTYPE_ARP) ? mac2frame_tdata  : {DATA_WIDTH{1'b0}};
assign frame2arp_tkeep  = (eth_rx_type == ETHERTYPE_ARP) ? mac2frame_tkeep  : {KEEP_WIDTH{1'b0}};
assign frame2arp_tvalid = (eth_rx_type == ETHERTYPE_ARP) ? mac2frame_tvalid : 1'b0;
assign frame2arp_tlast  = (eth_rx_type == ETHERTYPE_ARP) ? mac2frame_tlast  : 1'b0;
assign frame2arp_tuser  = (eth_rx_type == ETHERTYPE_ARP) ? mac2frame_tuser  : 1'b0;

assign frame2ip_tdata  = (eth_rx_type == ETHERTYPE_IP) ? mac2frame_tdata  : {DATA_WIDTH{1'b0}};
assign frame2ip_tkeep  = (eth_rx_type == ETHERTYPE_IP) ? mac2frame_tkeep  : {KEEP_WIDTH{1'b0}};
assign frame2ip_tvalid = (eth_rx_type == ETHERTYPE_IP) ? mac2frame_tvalid : 1'b0;
assign frame2ip_tlast  = (eth_rx_type == ETHERTYPE_IP) ? mac2frame_tlast  : 1'b0;
assign frame2ip_tuser  = (eth_rx_type == ETHERTYPE_IP) ? mac2frame_tuser  : 1'b0;

// Any ethertype the stack does not terminate on (IPv6, LLDP, ...) is drained:
// holding tready low would wedge eth_axis_rx and stall the receive path for
// good.  The two muxes above gate tvalid, so the payload is simply discarded.
assign mac2frame_tready = (eth_rx_type == ETHERTYPE_ARP) ? frame2arp_tready :
                          (eth_rx_type == ETHERTYPE_IP ) ? frame2ip_tready  :
                          1'b1;

//=============================================================================
// ARP TX ethernet header derivation
//
// eth_arb_mux_v1 samples the descriptor of its ARP input port when the first
// payload beat is accepted, so the destination MAC must be known one cycle
// earlier.  It is derived from the ARP packet itself:
//   - a request / inarp-request (OPER 1/9) goes to the broadcast address: it
//     is sent precisely because the target MAC is still unknown;
//   - a reply (OPER 2/8) goes to the requester whose MAC was latched while
//     snooping the incoming request that arp_layer answers.
// arp_resolved_mac_reg is NOT usable here: it holds the MAC resolved for the
// UDP destination, which is unrelated to both cases.
//
// At 512 bit a complete 28 byte ARP packet - padded frames included - arrives
// in the first beat, so the whole header is decoded in one cycle.
//=============================================================================
// the 28 byte ARP packet occupies bytes 0..27 of the first beat
wire [223:0] arp_in_hdr = frame2arp_tdata[223:0];

wire [15:0] arp_in_htype = {arp_in_hdr[7:0],   arp_in_hdr[15:8] };   // byte 0-1
wire [15:0] arp_in_ptype = {arp_in_hdr[23:16], arp_in_hdr[31:24]};   // byte 2-3
wire [7:0]  arp_in_hlen  = arp_in_hdr[39:32];                        // byte 4
wire [7:0]  arp_in_plen  = arp_in_hdr[47:40];                        // byte 5
wire [15:0] arp_in_oper  = {arp_in_hdr[55:48], arp_in_hdr[63:56]};   // byte 6-7
wire [47:0] arp_in_sha   = {arp_in_hdr[71:64],   arp_in_hdr[79:72],  arp_in_hdr[87:80],
                            arp_in_hdr[95:88],   arp_in_hdr[103:96], arp_in_hdr[111:104]};
wire [47:0] arp_in_tha   = {arp_in_hdr[151:144], arp_in_hdr[159:152], arp_in_hdr[167:160],
                            arp_in_hdr[175:168], arp_in_hdr[183:176], arp_in_hdr[191:184]};
wire [31:0] arp_in_tpa   = {arp_in_hdr[199:192], arp_in_hdr[207:200],
                            arp_in_hdr[215:208], arp_in_hdr[223:216]};

reg         arp_req_match   = 1'b0;   // (IN)ARP request: Ethernet/IPv4, 6/4, oper=request
reg         arp_reply_match = 1'b0;   // ARP reply whose THA is our MAC
reg  [31:0] arp_rx_tpa      = 32'd0;
reg  [47:0] arp_rx_sha      = 48'd0;
reg  [47:0] arp_reply_dest_mac_reg = 48'hffffffffffff;
wire [15:0] m_eth_type;
wire arp_rx_beat = frame2arp_tvalid && frame2arp_tready;

always @(posedge clk) begin
    if (rst) begin
        arp_req_match   <= 1'b0;
        arp_reply_match <= 1'b0;
        arp_rx_tpa      <= 32'd0;
        arp_rx_sha      <= 48'd0;
    end else if (arp_rx_beat) begin
        arp_req_match   <= (arp_in_htype == 16'h0001)     // HTYPE = ethernet
                        && (arp_in_ptype == 16'h0800)     // PTYPE = IPv4
                        && (arp_in_hlen  == 8'd6)         // HLEN
                        && (arp_in_plen  == 8'd4)         // PLEN
                        && (arp_in_oper  == 16'h0001);    // OPER = request
        arp_reply_match <= (arp_in_oper == 16'h0008)      // OPER = reply
                        && (arp_in_tha  == src_mac_addr_reg);
        arp_rx_sha      <= arp_in_sha;
        arp_rx_tpa      <= arp_in_tpa;
    end
end

// Evaluate the learning decision one cycle after the header beat, from
// registers only: real peers pad ARP frames to the 60 byte minimum, so the
// header must be decoded before any trailing padding can disturb it.
reg arp_rx_valid_reg = 1'b0;

always @(posedge clk) begin
    if (rst) begin
        arp_rx_valid_reg       <= 1'b0;
        arp_reply_dest_mac_reg <= 48'hffffffffffff;
    end else begin
        arp_rx_valid_reg <= arp_rx_beat;
        if (arp_rx_valid_reg
            && ((arp_req_match && (arp_rx_tpa == src_ip_addr_reg)) || arp_reply_match)) begin
            arp_reply_dest_mac_reg <= arp_rx_sha;
        end
    end
end

// OPER of the outgoing ARP packet sits in bytes 6-7 of its first beat
wire [15:0] arp_tx_oper = {arp_tx_tdata[55:48], arp_tx_tdata[63:56]};

wire [47:0] arp_tx_dest_mac = (arp_tx_oper == 16'h0002 || arp_tx_oper == 16'h0009)
                              ? arp_reply_dest_mac_reg
                              : 48'hffffffffffff;

//=============================================================================
// internal AXI4-Stream channels (plain wires)
//=============================================================================
// IPv4 packets from the ethertype demux -> ip_layer_100g
wire [DATA_WIDTH-1:0] u_ip_rx_tdata;
wire [KEEP_WIDTH-1:0] u_ip_rx_tkeep;
wire                  u_ip_rx_tvalid;
wire                  u_ip_rx_tlast;
wire                  u_ip_rx_tuser;
wire                  u_ip_rx_tready;

// transport payload from ip_layer_100g -> ip_type demux
wire [DATA_WIDTH-1:0] u_ip_payload_tdata;
wire [KEEP_WIDTH-1:0] u_ip_payload_tkeep;
wire                  u_ip_payload_tvalid;
wire                  u_ip_payload_tlast;
wire                  u_ip_payload_tuser;
wire                  u_ip_payload_tready;

// UDP datagrams -> udp_layer_100g
wire [DATA_WIDTH-1:0] u_udp_rx_tdata;
wire [KEEP_WIDTH-1:0] u_udp_rx_tkeep;
wire                  u_udp_rx_tvalid;
wire                  u_udp_rx_tlast;
wire                  u_udp_rx_tuser;
wire                  u_udp_rx_tready;

// received payload -> application
wire [DATA_WIDTH-1:0] u_app_rx_tdata;
wire [KEEP_WIDTH-1:0] u_app_rx_tkeep;
wire                  u_app_rx_tvalid;
wire                  u_app_rx_tlast;
wire                  u_app_rx_tuser;
wire                  u_app_rx_tready;

// application payload -> udp_layer_100g
wire [DATA_WIDTH-1:0] u_app_tx_tdata;
wire [KEEP_WIDTH-1:0] u_app_tx_tkeep;
wire                  u_app_tx_tvalid;
wire                  u_app_tx_tlast;
wire                  u_app_tx_tuser;
wire                  u_app_tx_tready;

// UDP datagrams -> IP TX arbiter
wire [DATA_WIDTH-1:0] u_udp_tx_tdata;
wire [KEEP_WIDTH-1:0] u_udp_tx_tkeep;
wire                  u_udp_tx_tvalid;
wire                  u_udp_tx_tlast;
wire                  u_udp_tx_tuser;
wire                  u_udp_tx_tready;

// IP TX arbiter -> ip_layer_100g
wire [DATA_WIDTH-1:0] u_trans2ip_tdata;
wire [KEEP_WIDTH-1:0] u_trans2ip_tkeep;
wire                  u_trans2ip_tvalid;
wire                  u_trans2ip_tlast;
wire                  u_trans2ip_tuser;
wire                  u_trans2ip_tready;

// complete IPv4 packets from ip_layer_100g -> MAC TX arbiter
wire [DATA_WIDTH-1:0] u_ip_frame_tdata;
wire [KEEP_WIDTH-1:0] u_ip_frame_tkeep;
wire                  u_ip_frame_tvalid;
wire                  u_ip_frame_tlast;
wire                  u_ip_frame_tuser;
wire                  u_ip_frame_tready;


assign u_ip_rx_tdata  = frame2ip_tdata;
assign u_ip_rx_tkeep  = frame2ip_tkeep;
assign u_ip_rx_tvalid = frame2ip_tvalid;
assign u_ip_rx_tlast  = frame2ip_tlast;
assign u_ip_rx_tuser  = frame2ip_tuser;
assign frame2ip_tready   = u_ip_rx_tready;

// application side bridging
assign app_rx_axis_tdata  = u_app_rx_tdata;
assign app_rx_axis_tkeep  = u_app_rx_tkeep;
assign app_rx_axis_tvalid = u_app_rx_tvalid;
assign app_rx_axis_tlast  = u_app_rx_tlast;
assign app_rx_axis_tuser  = u_app_rx_tuser;
assign u_app_rx_tready = app_rx_axis_tready;

assign u_app_tx_tdata  = app_tx_axis_tdata;
assign u_app_tx_tkeep  = app_tx_axis_tkeep;
assign u_app_tx_tvalid = app_tx_axis_tvalid;
assign u_app_tx_tlast  = app_tx_axis_tlast;
assign u_app_tx_tuser  = app_tx_axis_tuser;
assign app_tx_axis_tready = u_app_tx_tready;

//=============================================================================
// IP layer + protocol demux
//=============================================================================
wire [15:0] ip_type;
wire [31:0] recv_dst_ip_addr;
wire [31:0] recv_src_ip_addr;

// ICMP path (flat ports, icmp_layer is not an axis_if module)
wire [DATA_WIDTH-1:0] ip2icmp_tdata;
wire [KEEP_WIDTH-1:0] ip2icmp_tkeep;
wire                  ip2icmp_tvalid;
wire                  ip2icmp_tlast;
wire                  ip2icmp_tuser;
wire                  ip2icmp_tready;

wire [DATA_WIDTH-1:0] icmp2ip_tdata;
wire [KEEP_WIDTH-1:0] icmp2ip_tkeep;
wire                  icmp2ip_tvalid;
wire                  icmp2ip_tlast;
wire                  icmp2ip_tready;

assign u_udp_rx_tdata  = (ip_type == IP_PROTO_UDP) ? u_ip_payload_tdata  : {DATA_WIDTH{1'b0}};
assign u_udp_rx_tkeep  = (ip_type == IP_PROTO_UDP) ? u_ip_payload_tkeep  : {KEEP_WIDTH{1'b0}};
assign u_udp_rx_tvalid = (ip_type == IP_PROTO_UDP) ? u_ip_payload_tvalid : 1'b0;
assign u_udp_rx_tlast  = (ip_type == IP_PROTO_UDP) ? u_ip_payload_tlast  : 1'b0;
assign u_udp_rx_tuser  = (ip_type == IP_PROTO_UDP) ? u_ip_payload_tuser  : 1'b0;

assign ip2icmp_tdata  = (ip_type == IP_PROTO_ICMP) ? u_ip_payload_tdata  : {DATA_WIDTH{1'b0}};
assign ip2icmp_tkeep  = (ip_type == IP_PROTO_ICMP) ? u_ip_payload_tkeep  : {KEEP_WIDTH{1'b0}};
assign ip2icmp_tvalid = (ip_type == IP_PROTO_ICMP) ? u_ip_payload_tvalid : 1'b0;
assign ip2icmp_tlast  = (ip_type == IP_PROTO_ICMP) ? u_ip_payload_tlast  : 1'b0;
assign ip2icmp_tuser  = (ip_type == IP_PROTO_ICMP) ? u_ip_payload_tuser  : 1'b0;

// IPv4 protocols other than UDP/ICMP are drained the same way as unknown
// ethertypes: tready low here would wedge ip_rx_100g permanently.
assign u_ip_payload_tready = (ip_type == IP_PROTO_UDP) ? u_udp_rx_tready :
                                (ICMP_EN && ip_type == IP_PROTO_ICMP) ? ip2icmp_tready :
                                1'b1;

ip_layer_100g ip_layer_inst (
    .clk (clk),
    .rst (rst),

    /* configuration */
    .src_ip_addr  (src_ip_addr_reg),
    .dst_ip_addr  (dst_ip_addr_reg),
    .ip_send_type (m_eth_type[7:0]),

    .recv_src_ip_addr (recv_src_ip_addr),
    .recv_dst_ip_addr (recv_dst_ip_addr),
    .ip_type          (ip_type         ),
    .ip_payload_len   (                ),

    /* complete IPv4 packets -> MAC TX arbiter */
    .ip_tx_axis_tdata(u_ip_frame_tdata),
    .ip_tx_axis_tkeep(u_ip_frame_tkeep),
    .ip_tx_axis_tvalid(u_ip_frame_tvalid),
    .ip_tx_axis_tlast(u_ip_frame_tlast),
    .ip_tx_axis_tuser(u_ip_frame_tuser),
    .ip_tx_axis_tready(u_ip_frame_tready),
    /* IPv4 packets <- ethertype demux */
    .ip_rx_axis_tdata(u_ip_rx_tdata),
    .ip_rx_axis_tkeep(u_ip_rx_tkeep),
    .ip_rx_axis_tvalid(u_ip_rx_tvalid),
    .ip_rx_axis_tlast(u_ip_rx_tlast),
    .ip_rx_axis_tuser(u_ip_rx_tuser),
    .ip_rx_axis_tready(u_ip_rx_tready),
    /* transport payload -> protocol demux */
    .udp_rx_axis_tdata(u_ip_payload_tdata),
    .udp_rx_axis_tkeep(u_ip_payload_tkeep),
    .udp_rx_axis_tvalid(u_ip_payload_tvalid),
    .udp_rx_axis_tlast(u_ip_payload_tlast),
    .udp_rx_axis_tuser(u_ip_payload_tuser),
    .udp_rx_axis_tready(u_ip_payload_tready),
    /* transport payload <- IP TX arbiter */
    .udp_tx_axis_tdata(u_trans2ip_tdata),
    .udp_tx_axis_tkeep(u_trans2ip_tkeep),
    .udp_tx_axis_tvalid(u_trans2ip_tvalid),
    .udp_tx_axis_tlast(u_trans2ip_tlast),
    .udp_tx_axis_tuser(u_trans2ip_tuser),
    .udp_tx_axis_tready(u_trans2ip_tready)
);

//=============================================================================
// ICMP echo responder (optional)
//=============================================================================
generate
if (ICMP_EN) begin : g_icmp_on

    icmp_layer #(
        .ICMP_LAYER_TDATA_WIDTH (DATA_WIDTH),
        .ICMP_LAYER_TKEEP_WIDTH (KEEP_WIDTH)
    ) icmp_layer_inst (
        .clk (clk),
        .rst (rst),

        .icmp_not_empty (),

        .icmp_rx_axis_tdata  (ip2icmp_tdata ),
        .icmp_rx_axis_tkeep  (ip2icmp_tkeep ),
        .icmp_rx_axis_tvalid (ip2icmp_tvalid),
        .icmp_rx_axis_tlast  (ip2icmp_tlast ),
        .icmp_rx_axis_tuser  (ip2icmp_tuser ),
        .icmp_rx_axis_tready (ip2icmp_tready),

        .icmp_tx_axis_tdata  (icmp2ip_tdata ),
        .icmp_tx_axis_tkeep  (icmp2ip_tkeep ),
        .icmp_tx_axis_tvalid (icmp2ip_tvalid),
        .icmp_tx_axis_tlast  (icmp2ip_tlast ),
        .icmp_tx_axis_tready (icmp2ip_tready)
    );

end else begin : g_icmp_off

    // no responder: drain incoming ICMP and keep the arbiter port idle
    assign ip2icmp_tready = 1'b1;
    assign icmp2ip_tdata  = {DATA_WIDTH{1'b0}};
    assign icmp2ip_tkeep  = {KEEP_WIDTH{1'b0}};
    assign icmp2ip_tvalid = 1'b0;
    assign icmp2ip_tlast  = 1'b0;

end
endgenerate

//=============================================================================
// UDP layer
//=============================================================================
udp_layer_100g udp_layer_inst (
    .clk (clk),
    .rst (rst),

    /* configuration (latched at the descriptor so that the UDP pseudo header
     * and the IPv4 header of a frame always carry the same addresses) */
    .src_ip_addr    (src_ip_addr_reg),
    .dst_ip_addr    (dst_ip_addr_reg),
    .udp_src_port   (udp_src_port   ),
    .udp_dst_port   (udp_dst_port   ),
    .configure_done (configuration_done),

    /* receive metadata from the IP layer */
    .recv_dst_ip_addr (recv_dst_ip_addr),
    .recv_src_ip_addr (recv_src_ip_addr),

    .app_rx_axis_tdata  (u_app_rx_tdata ),
    .app_rx_axis_tkeep  (u_app_rx_tkeep ),
    .app_rx_axis_tvalid (u_app_rx_tvalid),
    .app_rx_axis_tlast  (u_app_rx_tlast ),
    .app_rx_axis_tuser  (u_app_rx_tuser ),
    .app_rx_axis_tready (u_app_rx_tready),

    .udp_rx_axis_tdata  (u_udp_rx_tdata ),
    .udp_rx_axis_tkeep  (u_udp_rx_tkeep ),
    .udp_rx_axis_tvalid (u_udp_rx_tvalid),
    .udp_rx_axis_tlast  (u_udp_rx_tlast ),
    .udp_rx_axis_tuser  (u_udp_rx_tuser ),
    .udp_rx_axis_tready (u_udp_rx_tready),

    .udp_tx_axis_tdata  (u_udp_tx_tdata ),
    .udp_tx_axis_tkeep  (u_udp_tx_tkeep ),
    .udp_tx_axis_tvalid (u_udp_tx_tvalid),
    .udp_tx_axis_tlast  (u_udp_tx_tlast ),
    .udp_tx_axis_tuser  (u_udp_tx_tuser ),
    .udp_tx_axis_tready (u_udp_tx_tready),

    .app_tx_axis_tdata  (u_app_tx_tdata ),
    .app_tx_axis_tkeep  (u_app_tx_tkeep ),
    .app_tx_axis_tvalid (u_app_tx_tvalid),
    .app_tx_axis_tlast  (u_app_tx_tlast ),
    .app_tx_axis_tuser  (u_app_tx_tuser ),
    .app_tx_axis_tready (u_app_tx_tready)
);

//=============================================================================
// IP level TX arbiter: transport (UDP 0x11) and ICMP (optional, 0x01)
//
// The "ethertype" descriptor of this arbiter is the IPv4 protocol number; it
// is sampled with the first payload beat and handed to ip_tx_100g as
// ip_send_type.  The destination MAC is not used at this level (the IPv4
// header is built downstream), but the arbiter still forwards it towards the
// MAC TX arbiter, so it carries the ARP resolved peer.
//=============================================================================
wire [47:0] m_eth_dest_mac;
wire [47:0] m_eth_src_mac;


wire [DATA_WIDTH-1:0] frame_tx_tdata;
wire [KEEP_WIDTH-1:0] frame_tx_tkeep;
wire                  frame_tx_tvalid;
wire                  frame_tx_tlast;
wire                  frame_tx_tready;

eth_arb_mux_v1 #(
    .S_COUNT     (2          ),
    .DATA_WIDTH  (DATA_WIDTH ),
    .KEEP_ENABLE (1          ),
    .ID_ENABLE   (0          ),
    .DEST_ENABLE (0          ),
    .USER_ENABLE (1          ),
    .USER_WIDTH  (1          ),
    .ARB_TYPE_ROUND_ROBIN   (0),
    .ARB_LSB_HIGH_PRIORITY  (1)
) eth_arb_ip_inst (
    .clk (clk),
    .rst (rst),

    /* port 1: UDP, port 0: ICMP (the LSB port wins when both are pending) */
    .s_eth_dest_mac ({arp_resolved_mac_reg, arp_resolved_mac_reg}),
    .s_eth_src_mac  ({src_mac_addr_reg    , src_mac_addr_reg    }),
    .s_eth_type     ({IP_PROTO_UDP        , IP_PROTO_ICMP       }),

    .s_eth_payload_axis_tdata  ({u_udp_tx_tdata , icmp2ip_tdata }),
    .s_eth_payload_axis_tkeep  ({u_udp_tx_tkeep , icmp2ip_tkeep }),
    .s_eth_payload_axis_tvalid ({u_udp_tx_tvalid, icmp2ip_tvalid}),
    .s_eth_payload_axis_tready ({u_udp_tx_tready, icmp2ip_tready}),
    .s_eth_payload_axis_tlast  ({u_udp_tx_tlast , icmp2ip_tlast }),
    .s_eth_payload_axis_tuser  ({1'b0              , 1'b0          }),
    .s_eth_payload_axis_tid    (0),
    .s_eth_payload_axis_tdest  (0),

    .m_eth_dest_mac            (m_eth_dest_mac ),
    .m_eth_src_mac             (m_eth_src_mac  ),
    .m_eth_type                (m_eth_type     ),
    .m_eth_payload_axis_tdata  (frame_tx_tdata ),
    .m_eth_payload_axis_tkeep  (frame_tx_tkeep ),
    .m_eth_payload_axis_tvalid (frame_tx_tvalid),
    .m_eth_payload_axis_tready (frame_tx_tready),
    .m_eth_payload_axis_tlast  (frame_tx_tlast ),
    .m_eth_payload_axis_tuser  (),
    .m_eth_payload_axis_tid    (),
    .m_eth_payload_axis_tdest  ()
);

assign u_trans2ip_tdata  = frame_tx_tdata;
assign u_trans2ip_tkeep  = frame_tx_tkeep;
assign u_trans2ip_tvalid = frame_tx_tvalid;
assign u_trans2ip_tlast  = frame_tx_tlast;
assign u_trans2ip_tuser  = 1'b0;
assign frame_tx_tready      = u_trans2ip_tready;

//=============================================================================
// MAC level TX arbiter: IPv4 (0x0800) and ARP (0x0806)
//=============================================================================
wire [47:0] eth_dest_mac;
wire [47:0] eth_src_mac;
wire [15:0] eth_type;

wire [DATA_WIDTH-1:0] frame2mac_tdata;
wire [KEEP_WIDTH-1:0] frame2mac_tkeep;
wire                  frame2mac_tvalid;
wire                  frame2mac_tlast;
wire                  frame2mac_tready;
wire                  frame2mac_tuser;

eth_arb_mux_v1 #(
    .S_COUNT     (2          ),
    .DATA_WIDTH  (DATA_WIDTH ),
    .KEEP_ENABLE (1          ),
    .ID_ENABLE   (0          ),
    .DEST_ENABLE (0          ),
    .USER_ENABLE (1          ),
    .USER_WIDTH  (1          ),
    .ARB_TYPE_ROUND_ROBIN   (0),
    .ARB_LSB_HIGH_PRIORITY  (1)
) eth_arb_mac_inst (
    .clk (clk),
    .rst (rst),

    /* port 1: IPv4 frames, port 0: ARP (ARP wins when both are pending) */
    .s_eth_dest_mac ({m_eth_dest_mac , arp_tx_dest_mac}),
    .s_eth_src_mac  ({m_eth_src_mac  , src_mac_addr_reg}),
    .s_eth_type     ({ETHERTYPE_IP   , ETHERTYPE_ARP  }),

    .s_eth_payload_axis_tdata  ({u_ip_frame_tdata , arp_tx_tdata }),
    .s_eth_payload_axis_tkeep  ({u_ip_frame_tkeep , arp_tx_tkeep }),
    .s_eth_payload_axis_tvalid ({u_ip_frame_tvalid, arp_tx_tvalid}),
    .s_eth_payload_axis_tready ({u_ip_frame_tready, arp_tx_tready}),
    .s_eth_payload_axis_tlast  ({u_ip_frame_tlast , arp_tx_tlast }),
    .s_eth_payload_axis_tuser  ({1'b0                , arp_tx_tuser }),
    .s_eth_payload_axis_tid    (0),
    .s_eth_payload_axis_tdest  (0),

    .m_eth_dest_mac            (eth_dest_mac     ),
    .m_eth_src_mac             (eth_src_mac      ),
    .m_eth_type                (eth_type         ),
    .m_eth_payload_axis_tdata  (frame2mac_tdata ),
    .m_eth_payload_axis_tkeep  (frame2mac_tkeep ),
    .m_eth_payload_axis_tvalid (frame2mac_tvalid),
    .m_eth_payload_axis_tready (frame2mac_tready),
    .m_eth_payload_axis_tlast  (frame2mac_tlast ),
    .m_eth_payload_axis_tuser  (frame2mac_tuser ),
    .m_eth_payload_axis_tid    (),
    .m_eth_payload_axis_tdest  ()
);

//=============================================================================
// ethernet layer: header strip (RX) and header insert (TX)
//=============================================================================
eth_axis_layer #(
    .DATA_WIDTH (DATA_WIDTH)
) eth_axis_layer_inst (
    .clk (clk),
    .rst (rst),

    .s_axis_tdata  (mac_rx_axis_tdata ),
    .s_axis_tkeep  (mac_rx_axis_tkeep ),
    .s_axis_tvalid (mac_rx_axis_tvalid),
    .s_axis_tready (mac_rx_axis_tready),
    .s_axis_tlast  (mac_rx_axis_tlast ),
    .s_axis_tuser  (mac_rx_axis_tuser ),

    .m_eth_dest_mac (eth_rx_dest_mac),
    .m_eth_src_mac  (eth_rx_src_mac ),
    .m_eth_type     (eth_rx_type    ),

    .m_eth_payload_axis_tdata  (mac2frame_tdata ),
    .m_eth_payload_axis_tkeep  (mac2frame_tkeep ),
    .m_eth_payload_axis_tvalid (mac2frame_tvalid),
    .m_eth_payload_axis_tready (mac2frame_tready),
    .m_eth_payload_axis_tlast  (mac2frame_tlast ),
    .m_eth_payload_axis_tuser  (mac2frame_tuser ),

    .rx_busy (),
    .error_header_early_termination (),

    .s_eth_dest_mac (eth_dest_mac),
    .s_eth_src_mac  (eth_src_mac ),
    .s_eth_type     (eth_type    ),

    .s_eth_payload_axis_tdata  (frame2mac_tdata ),
    .s_eth_payload_axis_tkeep  (frame2mac_tkeep ),
    .s_eth_payload_axis_tvalid (frame2mac_tvalid),
    .s_eth_payload_axis_tready (frame2mac_tready),
    .s_eth_payload_axis_tlast  (frame2mac_tlast ),
    .s_eth_payload_axis_tuser  (frame2mac_tuser ),

    .m_axis_tdata  (mac_tx_axis_tdata ),
    .m_axis_tkeep  (mac_tx_axis_tkeep ),
    .m_axis_tvalid (mac_tx_axis_tvalid),
    .m_axis_tready (mac_tx_axis_tready),
    .m_axis_tlast  (mac_tx_axis_tlast ),
    .m_axis_tuser  (mac_tx_axis_tuser ),

    .tx_busy ()
);

//=============================================================================
// ARP
//=============================================================================
arp_layer #(
    .DATA_WIDTH             (DATA_WIDTH ),
    .KEEP_ENABLE            (1          ),
    .KEEP_WIDTH             (KEEP_WIDTH ),
    .CACHE_ADDR_WIDTH       (5          ),
    .REQUEST_RETRY_COUNT    (REQUEST_RETRY_COUNT   ),
    .REQUEST_RETRY_INTERVAL (REQUEST_RETRY_INTERVAL),
    .REQUEST_TIMEOUT        (REQUEST_TIMEOUT       )
) arp_inst (
    .clk (clk),
    .rst (rst),

    /* ARP packets from the ethertype demux */
    .s_arp_axis_tdata  (frame2arp_tdata ),
    .s_arp_axis_tkeep  (frame2arp_tkeep ),
    .s_arp_axis_tvalid (frame2arp_tvalid),
    .s_arp_axis_tready (frame2arp_tready),
    .s_arp_axis_tlast  (frame2arp_tlast ),
    .s_arp_axis_tuser  (frame2arp_tuser ),

    /* ARP packets to the MAC TX arbiter */
    .m_arp_axis_tdata  (arp_tx_tdata ),
    .m_arp_axis_tkeep  (arp_tx_tkeep ),
    .m_arp_axis_tvalid (arp_tx_tvalid),
    .m_arp_axis_tready (arp_tx_tready),
    .m_arp_axis_tlast  (arp_tx_tlast ),
    .m_arp_axis_tuser  (arp_tx_tuser ),

    /* resolution of the UDP destination */
    .arp_request_valid  (arp_request_valid ),
    .arp_request_ready  (arp_request_ready ),
    .arp_request_ip     (arp_request_ip    ),
    .arp_response_valid (arp_response_valid),
    .arp_response_ready (arp_response_ready),
    .arp_response_error (arp_response_error),
    .arp_response_mac   (arp_response_mac  ),

    /* configuration */
    .local_mac   (src_mac_addr_reg),
    .local_ip    (src_ip_addr_reg ),
    .gateway_ip  (gateway_ip_addr ),
    .subnet_mask (subnet_mask     ),
    .clear_cache (1'b0            )
);

endmodule

`resetall
