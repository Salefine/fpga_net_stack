`timescale 1ns / 1ps

`include "define.svh"

//============================================================================
// tb_ip_rx_100g : self-checking testbench for rtl/ip/ip_rx_100g.sv
//
// A 512-bit ip frame stream (20 byte ipv4 header + payload + ethernet padding)
// enters on ip_rx_axis; the payload alone must appear on udp_rx_axis.  The
// checker rebuilds the output byte stream and verifies
//
//   * the payload bytes in order, exactly ip_payload_len of them
//   * tkeep is a contiguous prefix ending exactly at the payload end
//   * tlast on the last payload byte, tuser only for corrupt frames
//   * ip_payload_len / ip_type / src address metadata per frame
//   * frames with a foreign destination address are dropped silently
//   * frames with a malformed header (IHL != 5) are dropped silently
//   * both directions of backpressure:
//       - udp_rx_axis.tready stalls the output and must hold the beat
//       - ip_rx_axis.tready drops when the output fifo fills up
//============================================================================

module tb_ip_rx_100g;

localparam [31:0] LOCAL_IP = 32'hc0_a8_01_01;
localparam [31:0] PEER_IP  = 32'hc0_a8_01_02;
localparam [31:0] OTHER_IP = 32'hc0_a8_01_77;
localparam [7:0]  PROTO_UDP = 8'h11;

reg clk = 1'b0;
reg rst = 1'b1;
always #5 clk = ~clk;

reg [31:0] local_ip_addr = LOCAL_IP;

axis_if ip_rx_if();      // into the dut
axis_if udp_rx_if();     // out of the dut

integer error_count = 0;
integer frame_recv  = 0;
integer frame_drop  = 0;
integer i;

ip_rx_100g dut (
    .local_ip_addr    (local_ip_addr),
    .recv_dst_ip_addr (),
    .recv_src_ip_addr (),
    .ip_payload_len   (),
    .ip_type          (),
    .clk              (clk),
    .rst              (rst),
    .ip_rx_axis_tdata (ip_rx_if.tdata),
    .ip_rx_axis_tkeep (ip_rx_if.tkeep),
    .ip_rx_axis_tvalid (ip_rx_if.tvalid),
    .ip_rx_axis_tlast (ip_rx_if.tlast),
    .ip_rx_axis_tuser (ip_rx_if.tuser),
    .ip_rx_axis_tready (ip_rx_if.tready),

    .udp_rx_axis_tdata (udp_rx_if.tdata),
    .udp_rx_axis_tkeep (udp_rx_if.tkeep),
    .udp_rx_axis_tvalid (udp_rx_if.tvalid),
    .udp_rx_axis_tlast (udp_rx_if.tlast),
    .udp_rx_axis_tuser (udp_rx_if.tuser),
    .udp_rx_axis_tready (udp_rx_if.tready)
);

//-----------------------------------------------------------------------------
// expected output frames: only the frames that must reach udp_rx_axis are
// queued here, in the order they are sent
//-----------------------------------------------------------------------------
integer recv_len [0:63];
integer recv_pat [0:63];
integer recv_err [0:63];
integer recv_n = 0;

task automatic expect_frame(input integer len, input integer pat, input integer err);
    begin
        recv_len[recv_n] = len;
        recv_pat[recv_n] = pat;
        recv_err[recv_n] = err;
        recv_n = recv_n + 1;
    end
endtask

//-----------------------------------------------------------------------------
// helpers
//-----------------------------------------------------------------------------
function [15:0] ocsum(input [15:0] a, input [15:0] b);
    reg [16:0] s;
    begin
        s = {1'b0, a} + {1'b0, b};
        ocsum = s[16] ? (s[15:0] + 16'd1) : s[15:0];
    end
endfunction

function [7:0] payload_byte(input integer pat, input integer pidx);
    payload_byte = (pat * 31 + pidx * 5 + (pidx >> 7)) & 8'hff;
endfunction

//-----------------------------------------------------------------------------
// input driver
//-----------------------------------------------------------------------------
reg [7:0] frm [0:65535];

task automatic send_frame(input integer pat,
                          input integer payload_len,
                          input [31:0]  dst_ip,
                          input         bad_cks,
                          input         in_tuser,
                          input         bad_ihl);
    integer i, j, b;
    integer frame_len;
    integer beats;
    reg [15:0] total_length;
    reg [15:0] cks;
    reg [15:0] w [0:9];
    reg [511:0] d;
    reg [63:0]  k;
    reg         l;
    reg         u;
    integer stall;
    begin
        // ethernet pads short frames up to 46 bytes
        total_length = 20 + payload_len;
        frame_len    = (total_length < 46) ? 46 : total_length;
        for (i = 0; i < frame_len; i = i + 1)
            frm[i] = 8'h00;

        // ipv4 header
        frm[0]  = bad_ihl ? 8'h46 : 8'h45;     // version / IHL
        frm[1]  = 8'h00;
        frm[2]  = total_length[15:8];
        frm[3]  = total_length[7:0];
        frm[4]  = 8'h00;
        frm[5]  = 8'h01;
        frm[6]  = 8'h40;
        frm[7]  = 8'h00;
        frm[8]  = 8'h40;                       // ttl
        frm[9]  = PROTO_UDP;
        frm[10] = 8'h00;
        frm[11] = 8'h00;
        frm[12] = PEER_IP[31:24];
        frm[13] = PEER_IP[23:16];
        frm[14] = PEER_IP[15:8];
        frm[15] = PEER_IP[7:0];
        frm[16] = dst_ip[31:24];
        frm[17] = dst_ip[23:16];
        frm[18] = dst_ip[15:8];
        frm[19] = dst_ip[7:0];

        for (i = 0; i < 10; i = i + 1)
            w[i] = {frm[2*i], frm[2*i+1]};
        cks = 16'd0;
        for (i = 0; i < 10; i = i + 1)
            cks = ocsum(cks, w[i]);
        cks = ~cks;
        if (bad_cks) cks = cks + 16'd1;
        frm[10] = cks[15:8];
        frm[11] = cks[7:0];

        // payload
        for (i = 0; i < payload_len; i = i + 1)
            frm[20 + i] = payload_byte(pat, i);

        beats = (frame_len + 63) / 64;

        @(negedge clk);
        for (b = 0; b < beats; b = b + 1) begin
            d = '0;
            k = '0;
            for (j = 0; j < 64; j = j + 1) begin
                if ((b * 64 + j) < frame_len) begin
                    d[j*8 +: 8] = frm[b * 64 + j];
                    k[j]        = 1'b1;
                end
            end
            l = (b == beats - 1);
            u = in_tuser && l;

            ip_rx_if.tdata  = d;
            ip_rx_if.tkeep  = k;
            ip_rx_if.tlast  = l;
            ip_rx_if.tuser  = u;
            ip_rx_if.tvalid = 1'b1;
            stall = 0;
            while (!ip_rx_if.tready) begin
                @(negedge clk);
                stall = stall + 1;
                if (stall > 200000)
                    $fatal(1, "input stalled at pattern %0d beat %0d", pat, b);
            end
            @(posedge clk);
            @(negedge clk);
        end
        ip_rx_if.tvalid = 1'b0;
        ip_rx_if.tlast  = 1'b0;
        ip_rx_if.tuser  = 1'b0;
        ip_rx_if.tkeep  = '0;
    end
endtask

//-----------------------------------------------------------------------------
// output checker
//-----------------------------------------------------------------------------
reg bp_hold = 1'b0;
reg         hold_vld  = 1'b0;
reg [511:0] hold_data;
reg [63:0]  hold_keep;
reg         hold_last;
reg         hold_user;

integer in_stall_cnt = 0;      // cycles with ip_rx_axis.tready low

initial begin
    ip_rx_if.tvalid = 1'b0;
    ip_rx_if.tlast  = 1'b0;
    ip_rx_if.tuser  = 1'b0;
    ip_rx_if.tdata  = '0;
    ip_rx_if.tkeep  = '0;
end

// input backpressure monitor: the DUT has to deassert tready when its output
// fifo fills up, and the source beat has to stay stable until it is taken
always @(posedge clk) begin
    if (!rst && ip_rx_if.tvalid && !ip_rx_if.tready)
        in_stall_cnt = in_stall_cnt + 1;
end

initial begin : out_checker
    integer f_idx;
    integer byte_idx;
    integer exp_len;
    integer pat;
    integer j;
    integer beat_lanes;
    reg [511:0] d;
    reg [63:0]  k;
    reg         l;
    reg         u;
    reg [7:0]   exp_byte;

    udp_rx_if.tready = 1'b0;

    forever begin
        @(negedge clk);
        if (rst) begin
            udp_rx_if.tready = 1'b0;
            hold_vld = 1'b0;
            f_idx    = 0;
            byte_idx = 0;
        end
        else begin
            udp_rx_if.tready = bp_hold ? 1'b0 : (($urandom_range(0, 3)) != 0);

            if (udp_rx_if.tvalid && udp_rx_if.tready) begin
                hold_vld = 1'b0;
                d = udp_rx_if.tdata;
                k = udp_rx_if.tkeep;
                l = udp_rx_if.tlast;
                u = udp_rx_if.tuser;
                exp_len = recv_len[f_idx];
                pat     = recv_pat[f_idx];

                // metadata must describe the frame that is being forwarded
                if (byte_idx == 0) begin
                    if (dut.ip_payload_len !== exp_len[15:0]) begin
                        error_count = error_count + 1;
                        $display("ERROR %0t frame %0d: ip_payload_len=%0d expected %0d",
                                 $time, f_idx, dut.ip_payload_len, exp_len);
                    end
                    if (dut.ip_type !== {8'h00, PROTO_UDP}) begin
                        error_count = error_count + 1;
                        $display("ERROR %0t frame %0d: ip_type=%04h", $time, f_idx, dut.ip_type);
                    end
                    if (dut.recv_src_ip_addr !== PEER_IP) begin
                        error_count = error_count + 1;
                        $display("ERROR %0t frame %0d: src=%08h", $time, f_idx, dut.recv_src_ip_addr);
                    end
                end

                // keep: contiguous prefix.  The first beat of a frame only
                // holds the 44 bytes that follow the 20 byte ip header, every
                // later beat is a full 64 byte beat.
                beat_lanes = (byte_idx == 0) ? ((exp_len < 44) ? exp_len : 44)
                                             : ((exp_len - byte_idx < 64) ? (exp_len - byte_idx) : 64);
                for (j = 0; j < 64; j = j + 1) begin
                    if (k[j] !== (j < beat_lanes)) begin
                        error_count = error_count + 1;
                        if (error_count < 20)
                            $display("ERROR %0t frame %0d: keep[%0d]=%b at payload byte %0d of %0d",
                                     $time, f_idx, j, k[j], byte_idx + j, exp_len);
                        j = 64;
                    end
                end

                for (j = 0; j < 64; j = j + 1) begin
                    if (k[j] && (byte_idx < exp_len)) begin
                        exp_byte = payload_byte(pat, byte_idx);
                        if (d[j*8 +: 8] !== exp_byte) begin
                            error_count = error_count + 1;
                            if (error_count < 20)
                                $display("ERROR %0t frame %0d payload byte %0d: got %02h expected %02h",
                                         $time, f_idx, byte_idx, d[j*8 +: 8], exp_byte);
                        end
                        byte_idx = byte_idx + 1;
                    end
                end

                if (l !== (byte_idx == exp_len)) begin
                    error_count = error_count + 1;
                    $display("ERROR %0t frame %0d: tlast=%b at payload byte %0d of %0d",
                             $time, f_idx, l, byte_idx, exp_len);
                end
                if (l && (u !== (recv_err[f_idx] != 0))) begin
                    error_count = error_count + 1;
                    $display("ERROR %0t frame %0d: tuser=%b expected %0d",
                             $time, f_idx, u, recv_err[f_idx]);
                end

                if (byte_idx == exp_len) begin
                    frame_recv = frame_recv + 1;
                    f_idx      = f_idx + 1;
                    byte_idx   = 0;
                end
            end
            else if (udp_rx_if.tvalid) begin
                // downstream stall: the beat must not change
                if (hold_vld &&
                    (udp_rx_if.tdata !== hold_data ||
                     udp_rx_if.tkeep !== hold_keep ||
                     udp_rx_if.tlast !== hold_last ||
                     udp_rx_if.tuser !== hold_user)) begin
                    error_count = error_count + 1;
                    $display("ERROR %0t frame %0d byte %0d: beat changed while stalled",
                             $time, f_idx, byte_idx);
                end
                hold_vld  = 1'b1;
                hold_data = udp_rx_if.tdata;
                hold_keep = udp_rx_if.tkeep;
                hold_last = udp_rx_if.tlast;
                hold_user = udp_rx_if.tuser;
            end
            else begin
                hold_vld = 1'b0;
            end
        end
    end
end

//-----------------------------------------------------------------------------
// stimulus
//-----------------------------------------------------------------------------
integer idle;
integer base_recv;
integer pat_id;

task automatic run_frame(input integer len, input [31:0] dst, input integer bad_cks,
                         input integer in_tuser, input integer bad_ihl, input integer drop);
    begin
        base_recv = frame_recv;
        pat_id    = pat_id + 1;
        if (!drop)
            expect_frame(len, pat_id, (bad_cks || in_tuser));
        send_frame(pat_id, len, dst, bad_cks[0], in_tuser[0], bad_ihl[0]);

        if (drop) begin
            repeat (40) @(negedge clk);
            if (frame_recv != base_recv) begin
                error_count = error_count + 1;
                $display("ERROR %0t len %0d: dropped frame produced output", $time, len);
            end
            frame_drop = frame_drop + 1;
        end
        else begin
            idle = 0;
            while ((frame_recv == base_recv) && (idle < 200000)) begin
                @(negedge clk);
                idle = idle + 1;
            end
            if (frame_recv == base_recv) begin
                error_count = error_count + 1;
                $display("ERROR %0t len %0d: no output produced", $time, len);
            end
            repeat (40) @(negedge clk);
        end
    end
endtask

initial begin : main
    pat_id = 0;

    repeat (10) @(negedge clk);
    rst = 1'b0;
    repeat (10) @(negedge clk);

    // payload ends inside the header beat (udp header only)
    run_frame(   8, LOCAL_IP, 0, 0, 0, 0);
    // exactly one 64 byte ip packet
    run_frame(  44, LOCAL_IP, 0, 0, 0, 0);
    // one byte on the second beat
    run_frame(  45, LOCAL_IP, 0, 0, 0, 0);
    run_frame(  56, LOCAL_IP, 0, 0, 0, 0);
    // whole second beat
    run_frame(  64, LOCAL_IP, 0, 0, 0, 0);
    // exact beat boundaries
    run_frame( 108, LOCAL_IP, 0, 0, 0, 0);
    run_frame( 109, LOCAL_IP, 0, 0, 0, 0);
    run_frame( 172, LOCAL_IP, 0, 0, 0, 0);
    // long frames
    run_frame(1000, LOCAL_IP, 0, 0, 0, 0);
    run_frame(4000, LOCAL_IP, 0, 0, 0, 0);
    // corrupt header checksum -> tuser on the last beat
    run_frame(  60, LOCAL_IP, 1, 0, 0, 0);
    // ethernet frame error on the padding tail -> tuser
    run_frame(  20, LOCAL_IP, 0, 1, 0, 0);
    // foreign destination address -> dropped
    run_frame( 100, OTHER_IP, 0, 0, 0, 1);
    // malformed header (IHL != 5) -> dropped
    run_frame(  60, LOCAL_IP, 0, 0, 1, 1);
    // normal traffic again after the drops
    run_frame( 300, LOCAL_IP, 0, 0, 0, 0);

    // deep output stall: the 512 entry output fifo fills up and the decoder
    // must propagate the backpressure to ip_rx_axis.tready without losing a
    // beat (the checker verifies the whole 32 kB payload)
    pat_id = pat_id + 1;
    expect_frame(40000, pat_id, 0);
    fork
        begin : stall_driver
            @(negedge clk);
            bp_hold = 1'b1;
            repeat (6000) @(negedge clk);
            bp_hold = 1'b0;
        end
        send_frame(pat_id, 40000, LOCAL_IP, 1'b0, 1'b0, 1'b0);
    join

    idle = 0;
    while ((frame_recv < recv_n) && (idle < 800000)) begin
        @(negedge clk);
        idle = idle + 1;
    end

    if (frame_recv != recv_n) begin
        error_count = error_count + 1;
        $display("ERROR %0t only %0d of %0d frames received", $time, frame_recv, recv_n);
    end
    if (in_stall_cnt == 0) begin
        error_count = error_count + 1;
        $display("ERROR %0t ip_rx_axis.tready never dropped (no input backpressure)", $time);
    end
    else begin
        $display("INFO  ip_rx_axis.tready low for %0d cycles", in_stall_cnt);
    end

    repeat (20) @(negedge clk);
    if (udp_rx_if.tvalid) begin
        error_count = error_count + 1;
        $display("ERROR %0t output still valid after the last frame", $time);
    end

    if (error_count == 0)
        $display("TEST_PASS (%0d frames received, %0d dropped)", frame_recv, frame_drop);
    else
        $display("TEST_FAIL with %0d errors", error_count);
    $finish;
end

initial begin : watchdog
    #40000000;
    $fatal(1, "watchdog timeout");
end

endmodule
