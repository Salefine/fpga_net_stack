/****************************************************************************
 * @file    ip_rx_100g.sv
 * @brief   IPv4 receive: header parse/check, header strip, 20-byte
 *          realignment, ethernet padding removal, AXI-Stream
 *          valid/ready backpressure on both sides (512 bit datapath)
 * @author  zzhi (zzhi4832@gmail.com)
 * @version 1.1
 * @date    2026-11-26
 * 
 * @par :
 * ___________________________________________________________________________
 * |    Date       |  Version    |       Author     |       Description      |
 * |---------------|-------------|------------------|------------------------|
 * |               |   v1.0      |    zzhi          | ip rx 100g             |
 * |---------------|-------------|------------------|------------------------|
 * |               |   v1.1      |    zzhi          | reference ip_rx.v: add |
 * |               |             |                  | 1. header checksum     |
 * |               |             |                  | 2. dst IP filter / drop|
 * |               |             |                  | 3. ip_payload_len and  |
 * |               |             |                  |    padding trim        |
 * |               |             |                  | 4. input / output      |
 * |               |             |                  |    backpressure        |
 * |               |             |                  | 5. tuser frame error   |
 * 
 * @copyright Copyright (c) 2026 zzhi
 * ***************************************************************************/

`resetall
`timescale 1ns / 1ps
`default_nettype wire

`include "define.svh"

/*
 * 512 bit (64 byte) datapath.  The 20 byte IPv4 header occupies lane 0..19 of
 * the first beat, so the first payload beat only holds the 44 remaining bytes
 * of that beat; every following payload beat is beat aligned with the input
 * stream again.  That is why only the first beat has to be shifted:
 *
 *   input  beat 0 : | header 20B | payload byte 0..43  |
 *   output beat 0 : | payload byte 0..43 |             |   (44 valid lanes)
 *   input  beat 1 : | payload byte 44..107             |
 *   output beat 1 : | payload byte 44..107             |   (no shift)
 */
module ip_rx_100g(

    input   logic[31:0]  local_ip_addr   ,
    output  logic[31:0]  recv_dst_ip_addr,
    output  logic[31:0]  recv_src_ip_addr,
    output  logic[15:0]  ip_payload_len  ,
    output  logic[15:0]  ip_type,

    input  wire  clk,
    input  wire  rst,  
	
    /* ip packets from the ethernet layer (standard axi4-stream) */
    input  wire  [511:0] ip_rx_axis_tdata,
    input  wire  [63:0] ip_rx_axis_tkeep,
    input  wire        ip_rx_axis_tvalid,
    input  wire        ip_rx_axis_tlast,
    input  wire        ip_rx_axis_tuser,
    output wire        ip_rx_axis_tready,

    /* ip payload to the transport layer (standard axi4-stream) */
    output wire  [511:0] udp_rx_axis_tdata,
    output wire  [63:0] udp_rx_axis_tkeep,
    output wire        udp_rx_axis_tvalid,
    output wire        udp_rx_axis_tlast,
    output wire        udp_rx_axis_tuser,
    input  wire        udp_rx_axis_tready
);

typedef enum logic[5:0]{
    RECV_IP_HEADER = 6'b00_0001,
    RECV_IP_PAYLOAD= 6'b00_0010,
    RECV_IP_DROP   = 6'b00_0100,
    RECV_IP_TRIM   = 6'b00_1000
}recv_ip;
recv_ip recv_ip_next , recv_ip_reg = RECV_IP_HEADER;

logic [31:0] recv_src_ip_addr_next, recv_src_ip_addr_reg = 'b0;
logic [31:0] recv_dst_ip_addr_next, recv_dst_ip_addr_reg = 'b0;
logic [15:0] ip_type_next,          ip_type_reg          = 'b0;
logic [15:0] ip_payload_len_next,   ip_payload_len_reg   = 'b0;
logic        ip_cks_ok_next,        ip_cks_ok_reg        = 'b0;

// bytes of IP payload still to be forwarded for the current frame; the
// ethernet padding behind them is dropped instead of being emitted
logic [15:0] ip_payload_rem_next,   ip_payload_rem_reg   = 'b0;

// final payload beat, held back while the padding tail is drained so that a
// frame error reported on the frame's last beat still reaches the output
logic [511:0] ip_rx_eop_tdata_next, ip_rx_eop_tdata_reg = 'b0;
logic [63:0]  ip_rx_eop_tkeep_next, ip_rx_eop_tkeep_reg = 'b0;

/*
 * Output FIFO pointers / status.  Declared before the combinational state
 * machine because it needs out_fifo_full / out_fifo_empty.
 */
localparam  OUTPUT_FIFO_ADDR_WIDTH = 8;

logic [OUTPUT_FIFO_ADDR_WIDTH+1-1:0] out_fifo_wr_ptr_reg = 0;
logic [OUTPUT_FIFO_ADDR_WIDTH+1-1:0] out_fifo_rd_ptr_reg = 0;

wire out_fifo_full  = out_fifo_wr_ptr_reg == (out_fifo_rd_ptr_reg ^ {1'b1, {OUTPUT_FIFO_ADDR_WIDTH{1'b0}}});
wire out_fifo_empty = out_fifo_wr_ptr_reg == out_fifo_rd_ptr_reg;

// datapath of the decoder (one output beat per accepted input beat)
logic [511:0] ip_rx_axis_tdata_init;
logic [63:0]  ip_rx_axis_tkeep_init;
logic         ip_rx_axis_tlast_init;
logic         ip_rx_axis_tuser_init;
logic         ip_rx_axis_tvalid_init;
logic         ip_rx_axis_tready_i;

// registered output (one beat of elasticity in front of the consumer)
logic [511:0] ip_rx_axis_tdata_reg;
logic [63:0]  ip_rx_axis_tkeep_reg;
logic         ip_rx_axis_tlast_reg;
logic         ip_rx_axis_tuser_reg;
logic         ip_rx_axis_tvalid_reg;

assign recv_dst_ip_addr = recv_dst_ip_addr_reg;
assign recv_src_ip_addr = recv_src_ip_addr_reg;
assign ip_type          = ip_type_reg;
assign ip_payload_len   = ip_payload_len_reg;

assign ip_rx_axis_tready = ip_rx_axis_tready_i;

//-----------------------------------------------------------------
// helpers
//-----------------------------------------------------------------
// one's complement (end around carry) 16 bit add
function automatic logic [15:0] checksum_gen
  (
    input logic [15:0] dataina,
    input logic [15:0] datainb
  );
    logic [16:0] sum;
  begin
    sum = {1'b0,dataina[15:0]} + {1'b0,datainb[15:0]};
    checksum_gen = sum[16] ? sum[15:0] + 1 : sum[15:0];
  end
endfunction

// Byte lanes still belonging to the IP payload when rem payload bytes are
// left in the frame; everything past them is ethernet padding.
function automatic logic [63:0] payload_keep
  (
    input logic [15:0] rem
  );
  begin
      if (rem >= 16'd64)     payload_keep = {64{1'b1}};
      else if (rem == 16'd0) payload_keep = 64'd0;
      else                   payload_keep = (64'd1 << rem[5:0]) - 64'd1;
  end
endfunction

// Zero byte lanes not asserted in tkeep.  Keeps don't-care input lanes
// (which may be X in simulation) from ever reaching the output data bus.
function automatic logic [511:0] tkeep_mask
  (
    input logic [511:0] d,
    input logic [63:0]  k
  );
    integer i;
  begin
    tkeep_mask = d;
    for (i = 0; i < 64; i = i + 1) begin
        if (!k[i]) tkeep_mask[i*8 +: 8] = 8'h00;
    end
  end
endfunction

//-----------------------------------------------------------------
// IPv4 header fields, all taken from lane 0..19 of the first beat
//-----------------------------------------------------------------
wire [15:0] hdr_word0 = {ip_rx_axis_tdata[7:0],   ip_rx_axis_tdata[15:8]};   // version/IHL, TOS
wire [15:0] hdr_word1 = {ip_rx_axis_tdata[23:16], ip_rx_axis_tdata[31:24]};  // total length
wire [15:0] hdr_word2 = {ip_rx_axis_tdata[39:32], ip_rx_axis_tdata[47:40]};  // identification
wire [15:0] hdr_word3 = {ip_rx_axis_tdata[55:48], ip_rx_axis_tdata[63:56]};  // flags/fragment
wire [15:0] hdr_word4 = {ip_rx_axis_tdata[71:64], ip_rx_axis_tdata[79:72]};  // ttl, protocol
wire [15:0] hdr_word5 = {ip_rx_axis_tdata[87:80], ip_rx_axis_tdata[95:88]};  // header checksum
wire [15:0] hdr_word6 = {ip_rx_axis_tdata[103:96],  ip_rx_axis_tdata[111:104]};
wire [15:0] hdr_word7 = {ip_rx_axis_tdata[119:112], ip_rx_axis_tdata[127:120]};
wire [15:0] hdr_word8 = {ip_rx_axis_tdata[135:128], ip_rx_axis_tdata[143:136]};
wire [15:0] hdr_word9 = {ip_rx_axis_tdata[151:144], ip_rx_axis_tdata[159:152]};

wire [3:0]  ip_ihl              = ip_rx_axis_tdata[3:0];
wire [15:0] ip_total_length     = hdr_word1;
wire [15:0] ip_payload_len_calc = ip_total_length - {10'h000, ip_ihl, 2'b00};  // total_length - IHL*4
wire [31:0] ip_src_ip_calc      = {ip_rx_axis_tdata[103:96],  ip_rx_axis_tdata[111:104],
                                   ip_rx_axis_tdata[119:112], ip_rx_axis_tdata[127:120]};
wire [31:0] ip_dst_ip_calc      = {ip_rx_axis_tdata[135:128], ip_rx_axis_tdata[143:136],
                                   ip_rx_axis_tdata[151:144], ip_rx_axis_tdata[159:152]};
wire [7:0]  ip_proto_calc       = ip_rx_axis_tdata[79:72];

// the ten header words must sum to 0xffff for a valid IPv4 header
wire [15:0] cks_s01    = checksum_gen(hdr_word0, hdr_word1);
wire [15:0] cks_s23    = checksum_gen(hdr_word2, hdr_word3);
wire [15:0] cks_s45    = checksum_gen(hdr_word4, hdr_word5);
wire [15:0] cks_s67    = checksum_gen(hdr_word6, hdr_word7);
wire [15:0] cks_s89    = checksum_gen(hdr_word8, hdr_word9);
wire [15:0] cks_s0123  = checksum_gen(cks_s01, cks_s23);
wire [15:0] cks_s4567  = checksum_gen(cks_s45, cks_s67);
wire [15:0] ip_cks_sum = checksum_gen(checksum_gen(cks_s0123, cks_s4567), cks_s89);

// header the transport layer can use: no options and a real payload
wire ip_hdr_ok = (ip_ihl == 4'd5) && (ip_total_length >= 16'd20) &&
                 (ip_payload_len_calc != 16'd0);

// payload byte mask for the first beat (only the 44 lanes after the header)
wire [63:0] hdr_beat_keep = payload_keep(ip_payload_len_calc);
always_comb begin 
    recv_ip_next = recv_ip_reg;

    recv_src_ip_addr_next = recv_src_ip_addr_reg;
    recv_dst_ip_addr_next = recv_dst_ip_addr_reg;
    ip_type_next          = ip_type_reg;
    ip_payload_len_next   = ip_payload_len_reg;
    ip_cks_ok_next        = ip_cks_ok_reg;

    ip_payload_rem_next   = ip_payload_rem_reg;
    ip_rx_eop_tdata_next  = ip_rx_eop_tdata_reg;
    ip_rx_eop_tkeep_next  = ip_rx_eop_tkeep_reg;

    ip_rx_axis_tready_i = 1'b0;

    ip_rx_axis_tdata_init  = 512'd0;
    ip_rx_axis_tkeep_init  = 64'd0;
    ip_rx_axis_tlast_init  = 1'b0;
    ip_rx_axis_tuser_init  = 1'b0;
    ip_rx_axis_tvalid_init = 1'b0;

    case(recv_ip_reg)
        //---------------------------------------------------------
        // first beat: 20 byte header in lane 0..19, payload starts at lane
        // 20.  Do not start a new frame until the previous one has been read
        // out completely, keeping ip_type / address outputs stable.
        //---------------------------------------------------------
        RECV_IP_HEADER : begin 
            ip_rx_axis_tready_i = out_fifo_empty && !ip_rx_axis_tvalid_reg;
            if(ip_rx_axis_tvalid & ip_rx_axis_tready_i)begin 
                recv_src_ip_addr_next = ip_src_ip_calc;
                recv_dst_ip_addr_next = ip_dst_ip_calc;
                ip_type_next          = {8'h00, ip_proto_calc};
                ip_payload_len_next   = ip_payload_len_calc;
                ip_cks_ok_next        = (ip_cks_sum == 16'hffff);

                if(ip_rx_axis_tkeep[19:0] != 20'hf_ffff)begin 
                    // frame does not even carry a complete 20 byte header
                    recv_ip_next = RECV_IP_DROP;
                end
                else if(!ip_hdr_ok ||
                        !(ip_dst_ip_calc == local_ip_addr ||
                          ip_dst_ip_calc == 32'hffffffff))begin 
                    // malformed header, or addressed to another host
                    recv_ip_next = RECV_IP_DROP;
                end
                else begin 
                    // emit the 44 payload bytes that follow the header
                    ip_rx_axis_tvalid_init       = 1'b1;
                    ip_rx_axis_tkeep_init[43:0]  = ip_rx_axis_tkeep[63:20]
                                                 & hdr_beat_keep[43:0];
                    ip_rx_axis_tdata_init[351:0] = ip_rx_axis_tdata[511:160];
                    ip_rx_axis_tdata_init        = tkeep_mask(ip_rx_axis_tdata_init,
                                                              ip_rx_axis_tkeep_init);

                    if(ip_payload_len_calc <= 16'd44)begin 
                        // the whole payload fits in this beat
                        ip_payload_rem_next = 16'd0;
                        if(ip_rx_axis_tlast)begin 
                            ip_rx_axis_tlast_init = 1'b1;
                            ip_rx_axis_tuser_init = (ip_cks_sum == 16'hffff &&
                                                     ~ip_rx_axis_tuser) ? 1'b0 : 1'b1;
                            recv_ip_next = RECV_IP_HEADER;
                        end
                        else begin 
                            // ethernet padding follows and the frame error flag
                            // only arrives with the frame's last beat: hold this
                            // beat back until the padding is drained
                            ip_rx_axis_tvalid_init = 1'b0;
                            ip_rx_eop_tdata_next   = ip_rx_axis_tdata_init;
                            ip_rx_eop_tkeep_next   = ip_rx_axis_tkeep_init;
                            recv_ip_next = RECV_IP_TRIM;
                        end
                    end
                    else begin 
                        ip_payload_rem_next = ip_payload_len_calc - 16'd44;
                        recv_ip_next = RECV_IP_PAYLOAD;

                        if(ip_rx_axis_tlast)begin 
                            // frame ended before total_length was reached
                            ip_rx_axis_tlast_init = 1'b1;
                            ip_rx_axis_tuser_init = 1'b1;
                            recv_ip_next = RECV_IP_HEADER;
                        end
                    end
                end
            end
        end

        //---------------------------------------------------------
        // payload body: the input beat is already payload aligned, it only has
        // to be cut at the IP payload length and zero padded
        //---------------------------------------------------------
        RECV_IP_PAYLOAD : begin 
            ip_rx_axis_tready_i = ~out_fifo_full;
            if(ip_rx_axis_tvalid & ip_rx_axis_tready_i)begin 
                ip_rx_axis_tkeep_init  = ip_rx_axis_tkeep & payload_keep(ip_payload_rem_reg);
                ip_rx_axis_tdata_init  = tkeep_mask(ip_rx_axis_tdata, ip_rx_axis_tkeep_init);
                ip_rx_axis_tvalid_init = 1'b1;

                if(ip_payload_rem_reg <= 16'd64)begin 
                    // the IP payload ends inside this beat
                    ip_payload_rem_next = 16'd0;
                    if(ip_rx_axis_tlast)begin 
                        // ...and so does the frame: no padding to drop
                        ip_rx_axis_tlast_init = 1'b1;
                        ip_rx_axis_tuser_init = (ip_cks_ok_reg &&
                                                 ~ip_rx_axis_tuser) ? 1'b0 : 1'b1;
                        recv_ip_next = RECV_IP_HEADER;
                    end
                    else begin 
                        // padding beats follow: hold this final payload beat
                        // until the frame's last beat shows up
                        ip_rx_axis_tvalid_init = 1'b0;
                        ip_rx_eop_tdata_next   = ip_rx_axis_tdata_init;
                        ip_rx_eop_tkeep_next   = ip_rx_axis_tkeep_init;
                        recv_ip_next = RECV_IP_TRIM;
                    end
                end
                else begin 
                    ip_payload_rem_next = ip_payload_rem_reg - 16'd64;
                    if(ip_rx_axis_tlast)begin 
                        // truncated frame: terminate with an error
                        ip_rx_axis_tlast_init = 1'b1;
                        ip_rx_axis_tuser_init = 1'b1;
                        recv_ip_next = RECV_IP_HEADER;
                    end
                    else begin 
                        ip_rx_axis_tlast_init = 1'b0;
                        ip_rx_axis_tuser_init = 1'b0;
                        recv_ip_next = RECV_IP_PAYLOAD;
                    end
                end
            end
        end

        //---------------------------------------------------------
        // the IP payload has been produced already: drain the ethernet padding
        // and terminate the frame only once tlast shows up, so that a frame
        // error on the padding tail still sets tuser
        //---------------------------------------------------------
        RECV_IP_TRIM : begin 
            ip_rx_axis_tready_i = ~out_fifo_full;
            if(ip_rx_axis_tvalid & ip_rx_axis_tready_i)begin 
                if(ip_rx_axis_tlast)begin 
                    ip_rx_axis_tdata_init  = ip_rx_eop_tdata_reg;
                    ip_rx_axis_tkeep_init  = ip_rx_eop_tkeep_reg;
                    ip_rx_axis_tvalid_init = 1'b1;
                    ip_rx_axis_tlast_init  = 1'b1;
                    ip_rx_axis_tuser_init  = (ip_cks_ok_reg &&
                                              ~ip_rx_axis_tuser) ? 1'b0 : 1'b1;
                    recv_ip_next = RECV_IP_HEADER;
                end else begin 
                    recv_ip_next = RECV_IP_TRIM;
                end
            end
        end

        //---------------------------------------------------------
        // consume the remaining beats of a frame that is not for us without
        // writing anything to the output FIFO
        //---------------------------------------------------------
        RECV_IP_DROP : begin 
            ip_rx_axis_tready_i = 1'b1;
            if(ip_rx_axis_tvalid & ip_rx_axis_tready_i)begin 
                recv_ip_next = ip_rx_axis_tlast ? RECV_IP_HEADER : RECV_IP_DROP;
            end
        end

        default : begin 
            recv_ip_next = RECV_IP_HEADER;
        end
    endcase 
end

always_ff @(posedge clk)begin 
    if(rst)begin 
        recv_ip_reg <= RECV_IP_HEADER;

        recv_src_ip_addr_reg <= 'b0;
        recv_dst_ip_addr_reg <= 'b0;
        ip_type_reg          <= 'b0;
        ip_payload_len_reg   <= 'b0;
        ip_cks_ok_reg        <= 'b0;
        ip_payload_rem_reg   <= 'b0;
        ip_rx_eop_tdata_reg  <= 'b0;
        ip_rx_eop_tkeep_reg  <= 'b0;
    end
    else begin 
        recv_ip_reg <= recv_ip_next;

        recv_src_ip_addr_reg <= recv_src_ip_addr_next;
        recv_dst_ip_addr_reg <= recv_dst_ip_addr_next;
        ip_type_reg          <= ip_type_next;
        ip_payload_len_reg   <= ip_payload_len_next;
        ip_cks_ok_reg        <= ip_cks_ok_next;
        ip_payload_rem_reg   <= ip_payload_rem_next;
        ip_rx_eop_tdata_reg  <= ip_rx_eop_tdata_next;
        ip_rx_eop_tkeep_reg  <= ip_rx_eop_tkeep_next;
    end
end
//------------------------------------------------------------------
// Output FIFO / registered output: decouples the decoder from the consumer
// handshake (udp_rx_axis_tready) and adds one stage of elasticity.
// ip_rx_axis_tready follows out_fifo_full, so the input backpressure of the
// consumer is propagated straight back to the ethernet receive path.
//------------------------------------------------------------------
(* ram_style = "distributed", ramstyle = "no_rw_check, mlab" *)
logic [511:0] out_fifo_wdata[2**OUTPUT_FIFO_ADDR_WIDTH-1:0];
(* ram_style = "distributed", ramstyle = "no_rw_check, mlab" *)
logic [63:0]  out_fifo_wstrb[2**OUTPUT_FIFO_ADDR_WIDTH-1:0];
(* ram_style = "distributed", ramstyle = "no_rw_check, mlab" *)
logic         out_fifo_eop[2**OUTPUT_FIFO_ADDR_WIDTH-1:0];
(* ram_style = "distributed", ramstyle = "no_rw_check, mlab" *)
logic         out_fifo_tuser[2**OUTPUT_FIFO_ADDR_WIDTH-1:0];

always_ff @(posedge clk) begin
    ip_rx_axis_tvalid_reg <= ip_rx_axis_tvalid_reg && !udp_rx_axis_tready;

    if (!out_fifo_full && ip_rx_axis_tvalid_init) begin
        out_fifo_wdata[out_fifo_wr_ptr_reg[OUTPUT_FIFO_ADDR_WIDTH-1:0]] <= ip_rx_axis_tdata_init;
        out_fifo_wstrb[out_fifo_wr_ptr_reg[OUTPUT_FIFO_ADDR_WIDTH-1:0]] <= ip_rx_axis_tkeep_init;
        out_fifo_eop[out_fifo_wr_ptr_reg[OUTPUT_FIFO_ADDR_WIDTH-1:0]]   <= ip_rx_axis_tlast_init;
        out_fifo_tuser[out_fifo_wr_ptr_reg[OUTPUT_FIFO_ADDR_WIDTH-1:0]] <= ip_rx_axis_tuser_init;
        out_fifo_wr_ptr_reg <= out_fifo_wr_ptr_reg + 1;
    end

    if (!out_fifo_empty && (!ip_rx_axis_tvalid_reg || udp_rx_axis_tready)) begin
        ip_rx_axis_tdata_reg  <= out_fifo_wdata[out_fifo_rd_ptr_reg[OUTPUT_FIFO_ADDR_WIDTH-1:0]];
        ip_rx_axis_tkeep_reg  <= out_fifo_wstrb[out_fifo_rd_ptr_reg[OUTPUT_FIFO_ADDR_WIDTH-1:0]];
        ip_rx_axis_tlast_reg  <= out_fifo_eop[out_fifo_rd_ptr_reg[OUTPUT_FIFO_ADDR_WIDTH-1:0]];
        ip_rx_axis_tuser_reg  <= out_fifo_tuser[out_fifo_rd_ptr_reg[OUTPUT_FIFO_ADDR_WIDTH-1:0]];
        ip_rx_axis_tvalid_reg <= 1'b1;
        out_fifo_rd_ptr_reg <= out_fifo_rd_ptr_reg + 1;
    end

    if (rst) begin
        out_fifo_wr_ptr_reg   <= 0;
        out_fifo_rd_ptr_reg   <= 0;
        ip_rx_axis_tvalid_reg <= 1'b0;
        ip_rx_axis_tdata_reg  <= 'b0;
        ip_rx_axis_tkeep_reg  <= 'b0;
        ip_rx_axis_tlast_reg  <= 1'b0;
        ip_rx_axis_tuser_reg  <= 1'b0;
    end
end

assign udp_rx_axis_tdata  = ip_rx_axis_tdata_reg;
assign udp_rx_axis_tkeep  = ip_rx_axis_tkeep_reg;
assign udp_rx_axis_tlast  = ip_rx_axis_tlast_reg;
assign udp_rx_axis_tvalid = ip_rx_axis_tvalid_reg;
assign udp_rx_axis_tuser  = ip_rx_axis_tuser_reg;

endmodule

`resetall