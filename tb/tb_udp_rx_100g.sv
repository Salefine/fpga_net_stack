/****************************************************************************
 * @file    tb_udp_rx_100g.sv
 * @brief   Self-checking testbench for udp_rx_100g
 *
 *          The ethernet padding of a short frame is removed by ip_rx, so a
 *          datagram arriving on udp_rx_axis_if carries exactly the udp header
 *          plus the udp payload.  udp_rx_100g strips the 8-byte udp header
 *          and passes the pure payload stream to app_rx_axis_if.
 *
 *          Both sides of the dut are backpressure free:
 *            - udp_rx_axis_if.tready is expected constant 1 (checked every
 *              cycle the driver presents a beat)
 *            - app_rx_axis_if.tready is ignored by the dut, so it is held
 *              low for the whole run: every presented output beat (tvalid=1)
 *              is captured on tvalid alone and must appear exactly once
 *
 *          Covers:
 *            1. two back-to-back "hello, world" datagrams, no idle clock
 *               between them (the 2nd header beat arrives while the fsm sits
 *               in RECV_SUC)
 *            2. checksum pass -> app_rx_axis_if.tuser low on the final beat
 *            3. checksum fail -> tuser high, payload intact
 *            4. checksum field 0x0000 (sender did not compute one) -> valid
 *            5. frame error from the mac/ip layer (udp_rx_axis_if.tuser) is
 *               forwarded on the final beat
 *            6. payload length sweep 1..130 plus 191..422: covers the 8-byte
 *               header shift, frame tails with and without the residual flush
 *               beat (odd/even beat boundary), data, tkeep and tlast
 *            7. destination-port mismatch -> datagram dropped silently
 *            8. source-port mismatch   -> datagram dropped silently
 *            9. 5000-byte datagram (79 beats) through the full pipeline
 *           10. nothing left behind and nothing lost (tready was 0)
 *
 * @copyright Copyright (c) 2026
 * ***************************************************************************/

`timescale 1ns / 1ps
`default_nettype none

`include "define.svh"

module tb_udp_rx_100g;

localparam integer CLK_HALF = 5;   // ns -> 100 MHz

reg clk = 1'b0;
reg rst = 1'b1;

reg [31:0] recv_dst_ip_addr = 32'hC0A80001; // 192.168.0.1 (local)
reg [31:0] recv_src_ip_addr = 32'hC0A80002; // 192.168.0.2 (remote)
reg [15:0] local_udp_port   = 16'h5678;     // local port (dst-port filter)
reg [15:0] dst_udp_port     = 16'h1234;     // remote port (src-port filter)

axis_if udp_if();   // ip layer -> udp_rx_100g
axis_if app_if();   // udp_rx_100g -> application

integer errors = 0;
reg     in_stall_seen = 1'b0;

udp_rx_100g dut (
    .recv_src_ip_addr (recv_src_ip_addr),
    .recv_dst_ip_addr (recv_dst_ip_addr),
    .local_udp_port   (local_udp_port  ),
    .dst_udp_port     (dst_udp_port    ),
    .clk              (clk             ),
    .rst              (rst             ),
    .udp_rx_axis_tdata (udp_if.tdata),
    .udp_rx_axis_tkeep (udp_if.tkeep),
    .udp_rx_axis_tvalid (udp_if.tvalid),
    .udp_rx_axis_tlast (udp_if.tlast),
    .udp_rx_axis_tuser (udp_if.tuser),
    .udp_rx_axis_tready (udp_if.tready),

    .app_rx_axis_tdata (app_if.tdata),
    .app_rx_axis_tkeep (app_if.tkeep),
    .app_rx_axis_tvalid (app_if.tvalid),
    .app_rx_axis_tlast (app_if.tlast),
    .app_rx_axis_tuser (app_if.tuser),
    .app_rx_axis_tready (app_if.tready)
);

always #CLK_HALF clk = ~clk;

// --------------------------------------------------------------------------
// scoreboard: reference datagram (udp header + payload)
// --------------------------------------------------------------------------
reg [7:0] frame_bytes [0:16383];

// Output monitor: a beat transfers on tvalid && tready.  app_ready is driven
// by the stimulus so that the queue only holds accepted beats.
localparam integer Q_DEPTH = 16384;
reg [511:0] q_data [0:Q_DEPTH-1];
reg [63:0]  q_keep [0:Q_DEPTH-1];
reg         q_last [0:Q_DEPTH-1];
reg         q_user [0:Q_DEPTH-1];
integer     q_wr = 0;
integer     q_rd = 0;

reg app_ready = 1'b1;
assign app_if.tready = app_ready;

always @(posedge clk) begin
    if (!rst && app_if.tvalid && app_if.tready) begin
        q_data[q_wr] = app_if.tdata;
        q_keep[q_wr] = app_if.tkeep;
        q_last[q_wr] = app_if.tlast;
        q_user[q_wr] = app_if.tuser;
        q_wr = q_wr + 1;
    end
end

// protocol checks: tvalid/tdata must be held stable while the beat waits, and
// the input may only be stalled while the output FIFO is almost full
reg [511:0] pend_data;
reg [63:0]  pend_keep;
reg         pend_last;
reg         pend_waiting = 1'b0;
always @(posedge clk) begin
    if (rst) begin
        pend_waiting <= 1'b0;
    end
    else begin
        if (udp_if.tvalid && !udp_if.tready) begin
            if (pend_waiting &&
                (udp_if.tdata !== pend_data || udp_if.tkeep !== pend_keep ||
                 udp_if.tlast !== pend_last)) begin
                $display("ERROR %0t: input beat changed while tready was low", $time);
                errors = errors + 1;
            end
            pend_data    <= udp_if.tdata;
            pend_keep    <= udp_if.tkeep;
            pend_last    <= udp_if.tlast;
            pend_waiting <= 1'b1;
        end
        else begin
            pend_waiting <= 1'b0;
        end

        // only the FIFO occupancy may stall the input
        if (!udp_if.tready && !dut.out_fifo_almost_full && dut.reg0_ready) begin
            $display("ERROR %0t: udp_rx_axis_if.tready low without almost_full", $time);
            errors = errors + 1;
        end
    end
end

// --------------------------------------------------------------------------
// helpers
// --------------------------------------------------------------------------

// 1's complement carry fold
function automatic [15:0] fold16(input [31:0] s);
    reg [31:0] v;
    begin
        v = s;
        while (v[31:16] != 0)
            v = v[15:0] + v[31:16];
        fold16 = v[15:0];
    end
endfunction

// udp checksum over pseudo-header + udp header (checksum field = 0) + payload
function automatic [15:0] compute_udp_checksum(input integer plen);
    integer total, i;
    reg [31:0] sum;
    reg [15:0] w;
    begin
        total = 8 + plen;
        sum = 32'd0;
        // pseudo-header
        sum = sum + recv_src_ip_addr[31:16] + recv_src_ip_addr[15:0];
        sum = sum + recv_dst_ip_addr[31:16] + recv_dst_ip_addr[15:0];
        sum = sum + 16'h0011;
        sum = sum + total[15:0];
        // udp header (checksum field = 0)
        sum = sum + {frame_bytes[0], frame_bytes[1]};  // src port
        sum = sum + {frame_bytes[2], frame_bytes[3]};  // dst port
        sum = sum + {frame_bytes[4], frame_bytes[5]};  // length
        sum = sum + 16'h0000;                          // checksum placeholder
        // payload (big-endian 16-bit words, odd tail byte padded with zero)
        i = 8;
        while (i < total) begin
            w = (i + 1 < total) ? {frame_bytes[i], frame_bytes[i+1]}
                                : {frame_bytes[i], 8'h00};
            sum = sum + w;
            i = i + 2;
        end
        compute_udp_checksum = ~fold16(sum);
    end
endfunction

task automatic fill_payload(input integer plen);
    integer i;
    begin
        for (i = 0; i < plen; i = i + 1)
            frame_bytes[8 + i] = (i * 7 + 3) & 8'hff;
    end
endtask

task automatic load_hello;
    string s = "hello, world";
    integer i;
    begin
        for (i = 0; i < 12; i = i + 1)
            frame_bytes[8 + i] = s[i];
    end
endtask

// --------------------------------------------------------------------------
// input driver: one beat per clock, but it must wait for tready
// --------------------------------------------------------------------------
// destination / source port written into the udp header, overridden by the
// port-filter tests
reg [15:0] force_dst_port = 16'h5678;
reg [15:0] force_src_port = 16'h1234;

// checksum field selector
localparam integer CKSUM_OK   = 0,   // correct checksum
                   CKSUM_BAD  = 1,   // corrupted checksum
                   CKSUM_OMIT = 2;   // 0x0000: sender did not compute one

// send a udp datagram: 8-byte header + plen-byte payload, gap = idle clocks
// after the last beat of the frame (0 = next header beat immediately follows)
task automatic send_udp(input integer plen, input integer cksum_mode,
                        input integer frame_err, input integer gap);
    integer total, beats, b, j, g, stall;
    reg [15:0] cksum;
    reg [511:0] d;
    reg [63:0]  k;
    begin
        total = 8 + plen;

        // udp header (network byte order, byte 0 lands in tdata[7:0])
        frame_bytes[0] = force_src_port[15:8];
        frame_bytes[1] = force_src_port[7:0];
        frame_bytes[2] = force_dst_port[15:8];
        frame_bytes[3] = force_dst_port[7:0];
        frame_bytes[4] = total[15:8];
        frame_bytes[5] = total[7:0];
        frame_bytes[6] = 8'h00;
        frame_bytes[7] = 8'h00;

        cksum = compute_udp_checksum(plen);
        if (cksum_mode == CKSUM_BAD)  cksum = cksum ^ 16'h8000;   // guaranteed corruption
        if (cksum_mode == CKSUM_OMIT) cksum = 16'h0000;           // no checksum
        frame_bytes[6] = cksum[15:8];
        frame_bytes[7] = cksum[7:0];

        beats = (total + 63) / 64;
        for (b = 0; b < beats; b = b + 1) begin
            d = 'b0;
            k = 'b0;
            for (j = 0; j < 64; j = j + 1) begin
                if ((b * 64 + j) < total) begin
                    d[j*8 +: 8] = frame_bytes[b * 64 + j];
                    k[j]        = 1'b1;
                end
            end

            @(negedge clk);
            udp_if.tdata  = d;
            udp_if.tkeep  = k;
            udp_if.tlast  = (b == beats - 1);
            udp_if.tuser  = (b == beats - 1) ? (frame_err != 0) : 1'b0;
            udp_if.tvalid = 1'b1;
            stall = 0;
            while (!udp_if.tready) begin
                @(negedge clk);
                stall = stall + 1;
                if (stall > 20000) $fatal(1, "udp_rx input stalled for good");
            end
            @(posedge clk);
        end

        // 至少一拍空闲: 否则最后一拍会一直挂在总线上被重复接收
        // (调用 send_udp 之后还有 read_frame, 期间 tvalid 必须已撤销)
        @(negedge clk);
        udp_if.tvalid = 1'b0;
        udp_if.tlast  = 1'b0;
        udp_if.tuser  = 1'b0;

        for (g = 0; g < gap; g = g + 1) begin
            @(negedge clk);
            udp_if.tvalid = 1'b0;
            udp_if.tlast  = 1'b0;
            udp_if.tuser  = 1'b0;
            udp_if.tdata  = 'b0;
            udp_if.tkeep  = 'b0;
            @(posedge clk);
        end
    end
endtask

// --------------------------------------------------------------------------
// output checker
// --------------------------------------------------------------------------
task automatic recv_word(output [511:0] d, output [63:0] k,
                         output l, output u);
    integer guard;
    begin
        guard = 0;
        while (q_rd == q_wr) begin
            @(posedge clk);
            guard = guard + 1;
            if (guard > 20000) begin
                $display("RECV_TIMEOUT at %0t (valid=%b)",
                         $time, app_if.tvalid);
                $finish;
            end
        end
        d = q_data[q_rd];
        k = q_keep[q_rd];
        l = q_last[q_rd];
        u = q_user[q_rd];
        q_rd = q_rd + 1;
    end
endtask

// drain one datagram from the app interface into rx_bytes
reg [7:0] rx_bytes [0:16383];  // received payload bytes
integer   rx_count;
integer   rx_beats;
reg       rx_user;

task automatic read_frame;
    reg [511:0] d;
    reg [63:0]  k;
    reg         l;
    reg         u;
    integer     j;
    begin
        rx_count = 0;
        rx_beats = 0;
        l = 1'b0;
        while (!l) begin
            recv_word(d, k, l, u);
            rx_beats = rx_beats + 1;
            // keep must be contiguous from byte lane 0
            for (j = 0; j < 64; j = j + 1) begin
                if (k[j]) begin
                    rx_bytes[rx_count] = d[j*8 +: 8];
                    rx_count = rx_count + 1;
                end
                else if (j < 63 && k[j+1]) begin
                    $display("ERROR: keep is not contiguous (%h)", k);
                    errors = errors + 1;
                end
            end
        end
        rx_user = u;
    end
endtask

// verify a datagram: beat count, byte count, byte data and tuser
// return 0 on match, 1 on mismatch
function automatic integer check_frame(input integer plen, input [95:0] tag,
                                       input logic exp_user);
    integer i, exp_beats;
    begin
        exp_beats = (plen + 63) / 64;
        if (rx_beats != exp_beats) begin
            $display("ERROR %0s len=%0d: %0d beat(s), expected %0d",
                     tag, plen, rx_beats, exp_beats);
            return 1;
        end
        if (rx_count != plen) begin
            $display("ERROR %0s len=%0d: received %0d bytes, expected %0d",
                     tag, plen, rx_count, plen);
            return 1;
        end
        for (i = 0; i < plen; i = i + 1) begin
            if (rx_bytes[i] !== frame_bytes[8 + i]) begin
                $display("ERROR %0s len=%0d: byte %0d got %h expected %h",
                         tag, plen, i, rx_bytes[i], frame_bytes[8 + i]);
                return 1;
            end
        end
        if (rx_user !== exp_user) begin
            $display("ERROR %0s len=%0d: tuser=%b expected %b",
                     tag, plen, rx_user, exp_user);
            return 1;
        end
        return 0;
    end
endfunction

// wait 'cycles' cycles and make sure nothing shows up on the app interface
task automatic expect_silence(input integer cycles, input [95:0] tag);
    integer c;
    begin
        for (c = 0; c < cycles; c = c + 1)
            @(posedge clk);
        if (q_wr == q_rd)
            $display("OK   %0s: no output", tag);
        else begin
            $display("ERROR %0s: %0d unexpected beat(s) on app_rx_axis",
                     tag, q_wr - q_rd);
            errors = errors + 1;
        end
    end
endtask

// --------------------------------------------------------------------------
// main
// --------------------------------------------------------------------------
integer len, sweep_err, n;

initial begin
    udp_if.tdata  = 'b0;
    udp_if.tkeep  = 'b0;
    udp_if.tlast  = 1'b0;
    udp_if.tuser  = 1'b0;
    udp_if.tvalid = 1'b0;

    // reset
    repeat (6) @(posedge clk);
    rst <= 1'b0;
    repeat (2) @(posedge clk);

    // ============ 1. two "hello, world" datagrams, no idle clock ==========
    $display("--- test 1: continuous 'hello, world' x2 (no idle clock) ---");
    load_hello();
    send_udp(12, CKSUM_OK, 1'b0, 0);   // 1st datagram
    send_udp(12, CKSUM_OK, 1'b0, 1);   // 2nd datagram, header right after tlast
    read_frame();
    if (check_frame(12, "cont1", 1'b0)) errors = errors + 1;
    else $display("OK   cont1: 1st datagram verified");
    read_frame();
    if (check_frame(12, "cont2", 1'b0)) errors = errors + 1;
    else $display("OK   cont2: 2nd datagram verified (header strip survives back-to-back)");

    // ============ 2. checksum OK -> tuser low =============================
    $display("--- test 2: 'hello, world' checksum OK ---");
    load_hello();
    send_udp(12, CKSUM_OK, 1'b0, 1);
    read_frame();
    if (check_frame(12, "hello.ok", 1'b0)) errors = errors + 1;
    else $display("OK   hello.ok: 12-byte payload verified, tuser low");

    // ============ 3. checksum BAD -> tuser high, data intact ==============
    $display("--- test 3: 'hello, world' checksum BAD ---");
    load_hello();
    send_udp(12, CKSUM_BAD, 1'b0, 1);
    read_frame();
    if (check_frame(12, "hello.bad", 1'b1)) errors = errors + 1;
    else $display("OK   hello.bad: payload intact, tuser high (checksum fail)");

    // ============ 4. checksum not computed (0x0000) -> accepted ===========
    $display("--- test 4: checksum field 0x0000 (not computed) ---");
    load_hello();
    send_udp(12, CKSUM_OMIT, 1'b0, 1);
    read_frame();
    if (check_frame(12, "cksum.omit", 1'b0)) errors = errors + 1;
    else $display("OK   cksum.omit: 12-byte payload verified, tuser low (no checksum)");

    // ============ 5. mac/ip frame error -> tuser high =====================
    $display("--- test 5: udp_rx_axis_if.tuser=1 on the frame tail ---");
    load_hello();
    send_udp(12, CKSUM_OK, 1'b1, 1);
    read_frame();
    if (check_frame(12, "frame.err", 1'b1)) errors = errors + 1;
    else $display("OK   frame.err: tuser high (input frame error forwarded)");

    // ============ 6. payload length sweep =================================
    // 1..130 walks every small tail shape; 191..422 alternates frame tails
    // that do / do not need the residual flush beat (64-byte beat boundary)
    $display("--- test 6: payload length sweep ---");
    sweep_err = 0;
    for (len = 1; len <= 130; len = len + 1) begin
        fill_payload(len);
        send_udp(len, CKSUM_OK, 1'b0, 1);
        read_frame();
        sweep_err = sweep_err + check_frame(len, "sweep", 1'b0);
    end
    for (n = 0; n < 8; n = n + 1) begin
        len = 191 + n * 33;   // 191 224 257 290 323 356 389 422
        fill_payload(len);
        send_udp(len, CKSUM_OK, 1'b0, (n == 7) ? 1 : 0);
        read_frame();
        sweep_err = sweep_err + check_frame(len, "sweep.big", 1'b0);
    end
    if (sweep_err == 0) begin
        $display("OK   sweep: payload lengths 1..130 and 191..422 all verified");
    end else begin
        $display("ERROR sweep: %0d length(s) failed", sweep_err);
        errors = errors + 1;
    end

    // ============ 7. destination-port mismatch is dropped =================
    $display("--- test 7: dst-port mismatch is dropped ---");
    force_dst_port = 16'h9999;          // not the local port
    load_hello();
    send_udp(12, CKSUM_OK, 1'b0, 1);
    expect_silence(64, "port-filter.dst");
    force_dst_port = 16'h5678;          // restore local port

    // ============ 8. source-port mismatch is dropped ======================
    $display("--- test 8: src-port mismatch is dropped ---");
    force_src_port = 16'h4321;          // not the configured remote port
    load_hello();
    send_udp(12, CKSUM_OK, 1'b0, 1);
    expect_silence(64, "port-filter.src");
    force_src_port = 16'h1234;          // restore remote port

    load_hello();
    send_udp(12, CKSUM_OK, 1'b0, 1);
    read_frame();
    if (check_frame(12, "port.ok", 1'b0)) errors = errors + 1;
    else $display("OK   port.ok: matching datagram still received after the drops");

    // ============ 9. 5000-byte datagram through the full pipeline =========
    $display("--- test 9: 5000-byte datagram (79 beats) ---");
    fill_payload(5000);
    fork
        send_udp(5000, CKSUM_OK, 1'b0, 1);
        read_frame();
    join
    if (check_frame(5000, "long", 1'b0)) errors = errors + 1;
    else $display("OK   long: 5000-byte datagram verified");

    // ============ 10. input backpressure =================================
    // a 16000 byte datagram (251 beats) cannot fit in the 256-entry output
    // fifo while the application is stalled, so the dut must lower
    // udp_rx_axis_if.tready; nothing may be lost when it is released again
    $display("--- test 10: input backpressure ---");
    fill_payload(16000);
    app_ready    = 1'b0;
    in_stall_seen = 1'b0;
    fork
        begin : bp_watch
            integer w;
            w = 0;
            // wait for the dut to stall the input because the fifo is full
            while (!in_stall_seen && (w < 20000)) begin
                @(negedge clk);
                w = w + 1;
                if (!udp_if.tready && udp_if.tvalid) in_stall_seen = 1'b1;
            end
            // hold the stall for a while, then release the application side
            repeat (64) @(negedge clk);
            app_ready = 1'b1;
        end
        send_udp(16000, CKSUM_OK, 1'b0, 1);
    join
    if (!in_stall_seen) begin
        $display("ERROR backpressure: udp_rx_axis_if.tready never dropped");
        errors = errors + 1;
    end else begin
        $display("OK   backpressure: udp_rx_axis_if.tready dropped while the fifo filled");
    end
    read_frame();
    if (check_frame(16000, "backpressure", 1'b0)) errors = errors + 1;
    else $display("OK   backpressure: 16000-byte datagram intact after the stall");

    // ============ 11. nothing left behind ================================
    repeat (32) @(posedge clk);
    if (q_wr != q_rd) begin
        $display("ERROR leftover: %0d beat(s) still queued", q_wr - q_rd);
        errors = errors + 1;
    end else begin
        $display("OK   leftover: no stray beats, nothing lost");
    end

    // ============ summary ================================================
    if (errors == 0)
        $display("=== ALL TESTS PASSED ===");
    else
        $display("=== FAILED: %0d error(s) ===", errors);
    $finish;
end

initial begin
    #20000000;  // 20 ms watchdog
    $display("GLOBAL TIMEOUT (testbench hung)");
    $finish;
end

endmodule

`resetall