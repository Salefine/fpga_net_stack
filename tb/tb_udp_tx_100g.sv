`timescale 1ns / 1ps

module tb_udp_tx_100g;

//---------------------------------------------------------------------------
// Test plan (output fifo backpressure of the 100G udp_tx)
//
//  A 512-bit app stream is stored in the payload fifo and packed into 512-bit
//  udp datagrams.  The ip interface applies random backpressure, and during
//  the jumbo phase tready is held low long enough to fill the 256 deep output
//  fifo.  The checker rebuilds the byte stream from the accepted output beats
//  and verifies:
//    - src/dst port/length/checksum of the udp header of every frame
//    - every payload byte in order, exactly once, per frame
//    - tlast exactly on the last byte of every frame
//    - keep pattern contiguous from byte 0 and ending at the frame end
//    - an output beat held unchanged while tvalid=1 and tready=0
//    - the output fifo really reports full (backpressure exercised)
//    - no deadlock on the app side
//  Payload sizes 1/8/55/56/57/63/64/65/1000/4096 cover the header-only, the
//  residual (TX_DAT1) and the closing beat (TX_DAT2) paths, then 12 jumbo
//  frames of 16384 bytes fill the output fifo while tready is frozen.
//---------------------------------------------------------------------------

localparam integer N_EDGE     = 10;
localparam integer N_JUMBO    = 12;
localparam integer NFRAME     = N_EDGE + N_JUMBO;
localparam integer JUMBO_BYTES = 16384;

reg clk = 1'b0;
reg rst = 1'b1;

reg [31:0] src_ip_addr    = 32'hc0a80101;
reg [31:0] dst_ip_addr    = 32'hc0a80102;
reg [15:0] udp_src_port   = 16'h1234;
reg [15:0] udp_dst_port   = 16'h5678;
reg        configure_done = 1'b1;

axis_if app_tx_if();
axis_if udp_tx_if();

integer error_count = 0;
integer full_cycles = 0;
integer frame_sent  = 0;
integer frame_recv  = 0;
integer i;
integer f;

integer frame_len [0:NFRAME-1];

always #5 clk = ~clk;

function [15:0] ocsum(input [15:0] a, input [15:0] b);
    reg [16:0] s;
    begin
        s = {1'b0, a} + {1'b0, b};
        ocsum = s[16] ? (s[15:0] + 16'd1) : s[15:0];
    end
endfunction

function [7:0] payload_byte(input integer fidx, input integer pidx);
    payload_byte = (fidx * 17 + pidx * 3 + (pidx >> 7)) & 8'hff;
endfunction

// independent RFC 768 reference checksum: pseudo header + udp header + payload
function [15:0] ref_checksum(input integer fidx, input integer nbytes);
    integer p;
    reg [15:0] sum;
    reg [7:0]  b0, b1;
    begin
        sum = 16'd0;
        sum = ocsum(sum, src_ip_addr[31:16]);
        sum = ocsum(sum, src_ip_addr[15:0]);
        sum = ocsum(sum, dst_ip_addr[31:16]);
        sum = ocsum(sum, dst_ip_addr[15:0]);
        sum = ocsum(sum, {8'h00, 8'd17});       // zero + protocol
        sum = ocsum(sum, nbytes + 8);           // pseudo-header length
        sum = ocsum(sum, udp_src_port);
        sum = ocsum(sum, udp_dst_port);
        sum = ocsum(sum, nbytes + 8);           // udp header length field
        p = 0;
        while (p < nbytes) begin
            b0 = payload_byte(fidx, p);
            b1 = (p + 1 < nbytes) ? payload_byte(fidx, p + 1) : 8'h00;
            sum = ocsum(sum, {b0, b1});
            p = p + 2;
        end
        ref_checksum = (sum == 16'hffff) ? 16'hffff : ~sum;
    end
endfunction

udp_tx_100g dut (
    .src_ip_addr    (src_ip_addr   ),
    .dst_ip_addr    (dst_ip_addr   ),
    .udp_src_port   (udp_src_port  ),
    .udp_dst_port   (udp_dst_port  ),
    .configure_done (configure_done),
    .clk            (clk),
    .rst            (rst),
    .app_tx_axis_tdata (app_tx_if.tdata),
    .app_tx_axis_tkeep (app_tx_if.tkeep),
    .app_tx_axis_tvalid (app_tx_if.tvalid),
    .app_tx_axis_tlast (app_tx_if.tlast),
    .app_tx_axis_tuser (app_tx_if.tuser),
    .app_tx_axis_tready (app_tx_if.tready),

    .udp_tx_axis_tdata (udp_tx_if.tdata),
    .udp_tx_axis_tkeep (udp_tx_if.tkeep),
    .udp_tx_axis_tvalid (udp_tx_if.tvalid),
    .udp_tx_axis_tlast (udp_tx_if.tlast),
    .udp_tx_axis_tuser (udp_tx_if.tuser),
    .udp_tx_axis_tready (udp_tx_if.tready)
);

//---------------------------------------------------------------------------
// frame list
//---------------------------------------------------------------------------
task automatic build_frame_list;
    integer k;
    begin
        frame_len[0] =    1;
        frame_len[1] =    8;
        frame_len[2] =   55;
        frame_len[3] =   56;
        frame_len[4] =   57;
        frame_len[5] =   63;
        frame_len[6] =   64;
        frame_len[7] =   65;
        frame_len[8] = 1000;
        frame_len[9] = 4096;
        for (k = N_EDGE; k < NFRAME; k = k + 1)
            frame_len[k] = JUMBO_BYTES;
    end
endtask

//---------------------------------------------------------------------------
// app side driver: drive on the negedge, the tready seen in that cycle is the
// accept decision for that beat, so the next beat may only be driven after
// the accepting posedge has passed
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
                    d[j*8 +: 8] = payload_byte(fidx, b * 64 + j);
                    k[j]       = 1'b1;
                end
            end
            l = (b == beats - 1);

            app_tx_if.tdata  = d;
            app_tx_if.tkeep  = k;
            app_tx_if.tlast  = l;
            app_tx_if.tvalid = 1'b1;
            stall = 0;
            // tready is stable over a cycle, so it can be sampled at the
            // negedge; the beat is accepted at the following posedge
            while (!app_tx_if.tready) begin
                @(negedge clk);
                stall = stall + 1;
                if (stall > 20000) begin
                    $fatal(1, "app interface stalled at frame %0d beat %0d for %0d cycles",
                           fidx, b, stall);
                end
            end
            @(posedge clk);     // this beat is accepted here
            @(negedge clk);     // next beat may be driven now
        end
        app_tx_if.tvalid = 1'b0;
        app_tx_if.tlast  = 1'b0;
    end
endtask

//---------------------------------------------------------------------------
// output backpressure and byte stream checker (one process, so the random
// stall and the check of the beat it accepted cannot race)
//---------------------------------------------------------------------------
reg bp_hold = 1'b0;

initial begin
    app_tx_if.tvalid = 1'b0;
    app_tx_if.tlast  = 1'b0;
    app_tx_if.tdata  = '0;
    app_tx_if.tkeep  = '0;
end

reg         hold_vld = 1'b0;
reg [511:0] hold_data;
reg [63:0]  hold_keep;
reg         hold_last;

initial begin : out_checker
    integer f_idx;
    integer byte_idx;
    integer nbytes;
    integer j;
    reg [511:0] d;
    reg [63:0]  k;
    reg         l;
    reg [7:0]   exp_byte;
    reg [15:0]  cks;
    reg [15:0]  ulen;

    udp_tx_if.tready = 1'b0;

    forever begin
        @(negedge clk);
        if (rst) begin
            udp_tx_if.tready = 1'b0;
            hold_vld  = 1'b0;
            f_idx     = 0;
            byte_idx  = 0;
            full_cycles = 0;
        end
        else begin
            // random downstream backpressure; bp_hold freezes it low until
            // the 256 deep output fifo is full
            udp_tx_if.tready = bp_hold ? 1'b0 : (($urandom_range(0, 3)) != 0);

            if (dut.out_fifo_full)
                full_cycles = full_cycles + 1;

            if (udp_tx_if.tvalid && udp_tx_if.tready) begin
                hold_vld = 1'b0;
                d = udp_tx_if.tdata;
                k = udp_tx_if.tkeep;
                l = udp_tx_if.tlast;
                nbytes = frame_len[f_idx];
                cks  = ref_checksum(f_idx, nbytes);
                ulen = nbytes + 8;

                for (j = 0; j < 64; j = j + 1) begin
                    if (k[j] !== ((byte_idx + j) < ulen)) begin
                        error_count = error_count + 1;
                        $display("ERROR %0t frame %0d: keep[%0d]=%b at frame byte %0d (frame %0d bytes)",
                                 $time, f_idx, j, k[j], byte_idx + j, ulen);
                        j = 64;
                    end
                end

                for (j = 0; j < 64; j = j + 1) begin
                    if (k[j] && byte_idx < ulen) begin
                        case (byte_idx)
                            0: exp_byte = udp_src_port[15:8];
                            1: exp_byte = udp_src_port[7:0];
                            2: exp_byte = udp_dst_port[15:8];
                            3: exp_byte = udp_dst_port[7:0];
                            4: exp_byte = ulen[15:8];
                            5: exp_byte = ulen[7:0];
                            6: exp_byte = cks[15:8];
                            7: exp_byte = cks[7:0];
                            default: exp_byte = payload_byte(f_idx, byte_idx - 8);
                        endcase
                        if (d[j*8 +: 8] !== exp_byte) begin
                            error_count = error_count + 1;
                            if (error_count < 20)
                                $display("ERROR %0t frame %0d byte %0d: got %02h expected %02h",
                                         $time, f_idx, byte_idx, d[j*8 +: 8], exp_byte);
                        end
                        byte_idx = byte_idx + 1;
                    end
                end

                if (l !== (byte_idx == ulen)) begin
                    error_count = error_count + 1;
                    $display("ERROR %0t frame %0d: tlast=%b at frame byte %0d of %0d",
                             $time, f_idx, l, byte_idx, ulen);
                end

                if (byte_idx == ulen) begin
                    frame_recv = frame_recv + 1;
                    f_idx      = (f_idx + 1) % NFRAME;
                    byte_idx   = 0;
                end
            end
            else if (udp_tx_if.tvalid) begin
                // downstream stall: the beat must not change
                if (hold_vld &&
                    (udp_tx_if.tdata !== hold_data ||
                     udp_tx_if.tkeep !== hold_keep ||
                     udp_tx_if.tlast !== hold_last)) begin
                    error_count = error_count + 1;
                    $display("ERROR %0t frame %0d byte %0d: beat changed while stalled (data %h -> %h, keep %h -> %h, last %b -> %b)",
                             $time, f_idx, byte_idx,
                             hold_data, udp_tx_if.tdata,
                             hold_keep, udp_tx_if.tkeep,
                             hold_last, udp_tx_if.tlast);
                end
                hold_vld  = 1'b1;
                hold_data = udp_tx_if.tdata;
                hold_keep = udp_tx_if.tkeep;
                hold_last = udp_tx_if.tlast;
            end
            else begin
                hold_vld = 1'b0;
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
    repeat (10) @(negedge clk);     // xpm reset recovery

    for (i = 0; i < N_EDGE; i = i + 1) begin
        send_frame(i, frame_len[i]);
        frame_sent = frame_sent + 1;
    end

    // freeze the ip interface while the jumbo frames are pushed in: the
    // builder has to stall on the full output fifo and must not lose a beat
    fork
        begin : stall_driver
            @(negedge clk);
            bp_hold = 1'b1;
            repeat (4000) @(negedge clk);
            bp_hold = 1'b0;
        end
        begin : jumbo_driver
            for (i = N_EDGE; i < NFRAME; i = i + 1) begin
                send_frame(i, frame_len[i]);
                frame_sent = frame_sent + 1;
            end
        end
    join

    idle = 0;
    while ((frame_recv < NFRAME) && (idle < 200000)) begin
        @(negedge clk);
        idle = idle + 1;
    end

    if (frame_recv != NFRAME) begin
        error_count = error_count + 1;
        $display("ERROR %0t only %0d of %0d frames received", $time, frame_recv, NFRAME);
    end

    repeat (20) @(negedge clk);
    if (udp_tx_if.tvalid) begin
        error_count = error_count + 1;
        $display("ERROR %0t output still valid after the last frame", $time);
    end

    if (full_cycles == 0) begin
        error_count = error_count + 1;
        $display("ERROR %0t the backpressure phase never filled the output fifo", $time);
    end
    else begin
        $display("INFO  output fifo full for %0d cycles during the stall phase", full_cycles);
    end

    if (error_count == 0)
        $display("TEST_PASS (%0d frames received)", NFRAME);
    else
        $display("TEST_FAIL with %0d errors", error_count);
    $finish;
end

initial begin : watchdog
    #5000000;
    $fatal(1, "watchdog timeout");
end

endmodule
