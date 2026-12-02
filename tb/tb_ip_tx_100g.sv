`timescale 1ns / 1ps

`include "define.svh"

//============================================================================
// tb_ip_tx_100g : self-checking testbench for rtl/ip/ip_tx_100g.sv
//
// A 512-bit udp stream (udp header + payload, tkeep/tlast) enters the DUT on
// udp_tx_axis and leaves as complete IPv4 packets on ip_tx_axis. The checker
// rebuilds the packet byte stream from the accepted output beats and verifies
//
//   * every byte in order (20-byte header + the whole datagram) exactly once
//   * tkeep is a contiguous prefix of the beat and ends where the packet ends
//   * tlast is asserted exactly on the last byte of the packet
//   * version/IHL, TOS, total length, flags, TTL, protocol, src and dst address
//   * the header checksum (the ten header words must sum to 0xffff)
//   * an output beat is held unchanged while tvalid=1 and tready=0
//
// Sizes cover the one-beat packet (<= 44 datagram bytes), the carried-20-byte
// closing beat (DAT1) and the steady-state shift (DAT0), up to a 4 KB payload.
//============================================================================

module tb_ip_tx_100g;

localparam integer NFRAME   = 12;
localparam integer MAXBYTES = 4100;

reg clk = 1'b0;
reg rst = 1'b1;
always #5 clk = ~clk;

reg  [7:0]  ip_send_type = 8'h11;          // udp
reg  [31:0] src_ip_addr  = 32'hc0_a8_01_01;
reg  [31:0] dst_ip_addr  = 32'hc0_a8_01_02;

axis_if udp_tx_if();                       // into the dut
axis_if ip_tx_if();                        // out of the dut

integer error_count = 0;
integer frame_sent  = 0;
integer frame_recv  = 0;
integer i;

integer frame_len [0:NFRAME-1];

ip_tx_100g dut (
    .ip_send_type (ip_send_type),
    .src_ip_addr  (src_ip_addr ),
    .dst_ip_addr  (dst_ip_addr ),
    .clk          (clk         ),
    .rst          (rst         ),
    .udp_tx_axis_tdata (udp_tx_if.tdata),
    .udp_tx_axis_tkeep (udp_tx_if.tkeep),
    .udp_tx_axis_tvalid (udp_tx_if.tvalid),
    .udp_tx_axis_tlast (udp_tx_if.tlast),
    .udp_tx_axis_tuser (udp_tx_if.tuser),
    .udp_tx_axis_tready (udp_tx_if.tready),

    .ip_tx_axis_tdata (ip_tx_if.tdata),
    .ip_tx_axis_tkeep (ip_tx_if.tkeep),
    .ip_tx_axis_tvalid (ip_tx_if.tvalid),
    .ip_tx_axis_tlast (ip_tx_if.tlast),
    .ip_tx_axis_tuser (ip_tx_if.tuser),
    .ip_tx_axis_tready (ip_tx_if.tready)
);

//---------------------------------------------------------------------------
// helpers
//---------------------------------------------------------------------------
function [15:0] ocsum(input [15:0] a, input [15:0] b);
    reg [16:0] s;
    begin
        s = {1'b0, a} + {1'b0, b};
        ocsum = s[16] ? (s[15:0] + 16'd1) : s[15:0];
    end
endfunction

// datagram byte pattern (udp header + payload, arbitrary content)
function [7:0] datagram_byte(input integer fidx, input integer pidx);
    datagram_byte = (fidx * 29 + pidx * 7 + (pidx >> 6)) & 8'hff;
endfunction

task automatic build_frame_list;
    begin
        frame_len[0]  =    8;     // udp header only
        frame_len[1]  =   44;     // exactly one 64-byte packet
        frame_len[2]  =   45;     // last byte in the carried 20 bytes (DAT1)
        frame_len[3]  =   52;
        frame_len[4]  =   63;
        frame_len[5]  =   64;     // residual fully valid (DAT1)
        frame_len[6]  =   65;
        frame_len[7]  =  108;     // last beat ends exactly on a beat boundary
        frame_len[8]  =  109;     // ... plus one byte -> DAT1
        frame_len[9]  =  172;
        frame_len[10] = 1500;
        frame_len[11] = 4096;
    end
endtask

//---------------------------------------------------------------------------
// ingress driver: tready is stable over a cycle, so it is sampled at the
// negedge and the beat is retried on the next cycle when it was not taken
//---------------------------------------------------------------------------
task automatic send_frame(input integer fidx, input integer nbytes);
    integer beats;
    integer b;
    integer j;
    integer stall;
    reg [511:0] d;
    reg [63:0]  k;
    reg         l;
    begin
        beats = (nbytes + 63) / 64;
        @(negedge clk);
        for (b = 0; b < beats; b = b + 1) begin
            d = '0;
            k = '0;
            for (j = 0; j < 64; j = j + 1) begin
                if ((b * 64 + j) < nbytes) begin
                    d[j*8 +: 8] = datagram_byte(fidx, b * 64 + j);
                    k[j]        = 1'b1;
                end
            end
            l = (b == beats - 1);

            udp_tx_if.tdata  = d;
            udp_tx_if.tkeep  = k;
            udp_tx_if.tlast  = l;
            udp_tx_if.tvalid = 1'b1;
            stall = 0;
            while (!udp_tx_if.tready) begin
                @(negedge clk);
                stall = stall + 1;
                if (stall > 20000)
                    $fatal(1, "ingress stalled at frame %0d beat %0d", fidx, b);
            end
            @(posedge clk);
            @(negedge clk);
        end
        udp_tx_if.tvalid = 1'b0;
        udp_tx_if.tlast  = 1'b0;
        udp_tx_if.tkeep  = '0;
    end
endtask

//---------------------------------------------------------------------------
// output checker
//---------------------------------------------------------------------------
reg bp_hold = 1'b0;

reg         hold_vld  = 1'b0;
reg [511:0] hold_data;
reg [63:0]  hold_keep;
reg         hold_last;

initial begin
    udp_tx_if.tvalid = 1'b0;
    udp_tx_if.tlast  = 1'b0;
    udp_tx_if.tdata  = '0;
    udp_tx_if.tkeep  = '0;
end

initial begin : out_checker
    integer f_idx;
    integer byte_idx;
    integer total;
    integer j;
    reg [511:0] d;
    reg [63:0]  k;
    reg         l;
    reg [7:0]   exp_byte;
    reg [15:0]  sum;
    reg [15:0]  hw [0:9];

    ip_tx_if.tready = 1'b0;

    forever begin
        @(negedge clk);
        if (rst) begin
            ip_tx_if.tready = 1'b0;
            hold_vld  = 1'b0;
            f_idx     = 0;
            byte_idx  = 0;
        end
        else begin
            ip_tx_if.tready = bp_hold ? 1'b0 : (($urandom_range(0, 3)) != 0);

            if (ip_tx_if.tvalid && ip_tx_if.tready) begin
                hold_vld = 1'b0;
                d = ip_tx_if.tdata;
                k = ip_tx_if.tkeep;
                l = ip_tx_if.tlast;
                total = 20 + frame_len[f_idx];

                // keep pattern: contiguous prefix, ending exactly at the packet end
                for (j = 0; j < 64; j = j + 1) begin
                    if (k[j] !== ((byte_idx + j) < total)) begin
                        error_count = error_count + 1;
                        if (error_count < 20)
                            $display("ERROR %0t frame %0d: keep[%0d]=%b at packet byte %0d of %0d",
                                     $time, f_idx, j, k[j], byte_idx + j, total);
                        j = 64;
                    end
                end

                for (j = 0; j < 64; j = j + 1) begin
                    if (k[j] && (byte_idx < total)) begin
                        if (byte_idx < 20) begin
                            case (byte_idx)
                                0:  exp_byte = 8'h45;
                                1:  exp_byte = 8'h00;
                                2:  exp_byte = total[15:8];
                                3:  exp_byte = total[7:0];
                                6:  exp_byte = 8'h40;                  // DF, no fragment
                                7:  exp_byte = 8'h00;
                                8:  exp_byte = 8'hff;                  // ttl
                                9:  exp_byte = ip_send_type;           // protocol
                                12: exp_byte = src_ip_addr[31:24];
                                13: exp_byte = src_ip_addr[23:16];
                                14: exp_byte = src_ip_addr[15:8];
                                15: exp_byte = src_ip_addr[7:0];
                                16: exp_byte = dst_ip_addr[31:24];
                                17: exp_byte = dst_ip_addr[23:16];
                                18: exp_byte = dst_ip_addr[15:8];
                                19: exp_byte = dst_ip_addr[7:0];
                                default: exp_byte = d[j*8 +: 8];       // id, checksum: checked below
                            endcase
                        end
                        else begin
                            exp_byte = datagram_byte(f_idx, byte_idx - 20);
                        end
                        if (d[j*8 +: 8] !== exp_byte) begin
                            error_count = error_count + 1;
                            if (error_count < 20)
                                $display("ERROR %0t frame %0d packet byte %0d: got %02h expected %02h",
                                         $time, f_idx, byte_idx, d[j*8 +: 8], exp_byte);
                        end
                        byte_idx = byte_idx + 1;
                    end
                end

                if (l !== (byte_idx == total)) begin
                    error_count = error_count + 1;
                    $display("ERROR %0t frame %0d: tlast=%b at packet byte %0d of %0d",
                             $time, f_idx, l, byte_idx, total);
                end

                if (byte_idx == total) begin
                    frame_recv = frame_recv + 1;
                    f_idx      = (f_idx + 1) % NFRAME;
                    byte_idx   = 0;
                end
            end
            else if (ip_tx_if.tvalid) begin
                // downstream stall: the beat must not change
                if (hold_vld &&
                    (ip_tx_if.tdata !== hold_data ||
                     ip_tx_if.tkeep !== hold_keep ||
                     ip_tx_if.tlast !== hold_last)) begin
                    error_count = error_count + 1;
                    $display("ERROR %0t frame %0d byte %0d: beat changed while stalled",
                             $time, f_idx, byte_idx);
                end
                hold_vld  = 1'b1;
                hold_data = ip_tx_if.tdata;
                hold_keep = ip_tx_if.tkeep;
                hold_last = ip_tx_if.tlast;
            end
            else begin
                hold_vld = 1'b0;
            end
        end
    end
end

//---------------------------------------------------------------------------
// header checksum monitor: captures the first beat of every packet and checks
// that the ten header words sum to 0xffff (valid IPv4 header checksum)
//---------------------------------------------------------------------------
initial begin : hdr_checker
    integer f_idx;
    integer j;
    reg [15:0] sum;
    reg [7:0]  hw [0:19];
    reg pkt_active;

    f_idx = 0;
    pkt_active = 1'b0;
    forever begin
        @(negedge clk);
        if (rst) begin
            pkt_active = 1'b0;
        end
        else if (ip_tx_if.tvalid && ip_tx_if.tready) begin
            if (!pkt_active) begin
                // first beat of a packet: verify the IPv4 header checksum
                for (j = 0; j < 20; j = j + 1)
                    hw[j] = ip_tx_if.tdata[j*8 +: 8];
                sum = 16'd0;
                for (j = 0; j < 20; j = j + 2)
                    sum = ocsum(sum, {hw[j], hw[j+1]});
                if (sum != 16'hffff) begin
                    error_count = error_count + 1;
                    $display("ERROR %0t frame %0d: ip header checksum invalid (sum=%04h)",
                             $time, f_idx, sum);
                end
                f_idx = f_idx + 1;
                pkt_active = !ip_tx_if.tlast;
            end
            else if (ip_tx_if.tlast) begin
                pkt_active = 1'b0;
            end
        end
    end
end

//---------------------------------------------------------------------------
// stimulus
//---------------------------------------------------------------------------
initial begin : main
    integer idle;

    build_frame_list();

    repeat (10) @(negedge clk);
    rst = 1'b0;
    repeat (10) @(negedge clk);         // xpm reset recovery

    for (i = 0; i < NFRAME; i = i + 1) begin
        // freeze the downstream port in the middle of the run so the packet
        // builder has to hold its output beats and keep the carried residual
        // bytes intact across a long stall
        if (i == 10) begin
            fork
                begin : stall_driver
                    @(negedge clk);
                    bp_hold = 1'b1;
                    repeat (2000) @(negedge clk);
                    bp_hold = 1'b0;
                end
                send_frame(i, frame_len[i]);
            join
        end
        else begin
            send_frame(i, frame_len[i]);
        end
        frame_sent = frame_sent + 1;
    end

    idle = 0;
    while ((frame_recv < NFRAME) && (idle < 200000)) begin
        @(negedge clk);
        idle = idle + 1;
    end

    if (frame_recv != NFRAME) begin
        error_count = error_count + 1;
        $display("ERROR %0t only %0d of %0d packets received", $time, frame_recv, NFRAME);
    end

    repeat (20) @(negedge clk);
    if (ip_tx_if.tvalid) begin
        error_count = error_count + 1;
        $display("ERROR %0t output still valid after the last packet", $time);
    end

    if (error_count == 0)
        $display("TEST_PASS (%0d packets received)", NFRAME);
    else
        $display("TEST_FAIL with %0d errors", error_count);
    $finish;
end

initial begin : watchdog
    #5000000;
    $fatal(1, "watchdog timeout");
end

endmodule
