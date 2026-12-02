`timescale 1ns / 1ps
`default_nettype none

//============================================================================
// Self-checking testbench for rtl/fpga_udp_100g.sv (512 bit, flat AXI-Stream)
//
//   1. ARP send      : descriptor -> ARP request on mac_tx
//   2. ARP receive   : peer ARP reply -> configuration_done
//   3. ARP rx + tx   : peer ARP request for our IP -> unicast ARP reply
//   4. ICMP rx + tx  : echo request -> echo reply (type 0, checksum valid)
//   5. UDP tx        : application payload -> complete UDP frame on mac_tx
//   6. UDP rx        : peer UDP frame -> payload on app_rx (pad trimmed)
//   7. Arbitration   : UDP tx and ICMP tx pending together (both orders),
//                      grant held to end of frame, frames never interleave
//   8. RX backpressure: stalled app_rx must stall mac_rx, nothing lost
//   9. TX backpressure: stalled mac_tx must stall app_tx, backlog intact
//
//   xelab tb_fpga_udp_100g -L xpm -s sim --timescale 1ns/1ps
//============================================================================
module tb_fpga_udp_100g;

localparam [47:0] FPGA_MAC = 48'h00_0a_35_74_51_23;
localparam [47:0] PEER_MAC = 48'h35_46_7e_65_12_65;
localparam [31:0] FPGA_IP  = {8'd192, 8'd168, 8'd10, 8'd13};
localparam [31:0] PEER_IP  = {8'd192, 8'd168, 8'd10, 8'd72};
localparam [31:0] GW_IP    = {8'd192, 8'd168, 8'd10, 8'd1 };
localparam [31:0] SUBNET   = 32'hffff_ff00;
localparam [15:0] UDP_SP   = 16'h5000;      // local port
localparam [15:0] UDP_DP   = 16'h5001;      // remote port

localparam integer RXBUF  = 65536;
localparam integer BLKMAX = 400000;         // per-beat stall limit

reg clk = 1'b0;
reg rst = 1'b1;
always #5 clk = ~clk;

integer errors = 0;

// frame-level state shared by the monitor helpers
reg       got;
integer   icmp_first = 0;
integer   udp_first  = 0;
integer   udp_seen = 0, icmp_seen = 0;
reg       mac_rx_stalled = 1'b0;
reg       app_tx_stalled = 1'b0;

//----------------------------------------------------------------------------
// dut ports
//----------------------------------------------------------------------------
reg         desc_v = 1'b0;
wire        desc_r;
wire        cfg_done;

reg         app_rx_ready = 1'b1;
wire [511:0] app_rx_tdata;
wire [63:0]  app_rx_tkeep;
wire         app_rx_tvalid;
wire         app_rx_tlast;
wire         app_rx_tuser;

reg  [511:0] app_tx_tdata  = '0;
reg  [63:0]  app_tx_tkeep  = '0;
reg          app_tx_tvalid = 1'b0;
reg          app_tx_tlast  = 1'b0;
wire         app_tx_tready;

reg  [511:0] mac_rx_tdata  = '0;
reg  [63:0]  mac_rx_tkeep  = '0;
reg          mac_rx_tvalid = 1'b0;
reg          mac_rx_tlast  = 1'b0;
reg          mac_rx_tuser  = 1'b0;
wire         mac_rx_tready;

wire [511:0] mac_tx_tdata;
wire [63:0]  mac_tx_tkeep;
wire         mac_tx_tvalid;
wire         mac_tx_tlast;
wire         mac_tx_tuser;
reg          mac_tx_ready = 1'b1;      // tb drives the mac transmit ready

fpga_udp_100g #(
    .DATA_WIDTH (512),
    .KEEP_WIDTH (64),
    .ICMP_EN    (1)
) u_stack (
    .clk  (clk),
    .rst  (rst),

    .desc_axis_tvalid  (desc_v),
    .desc_axis_tready  (desc_r),
    .configuration_done(cfg_done),

    .src_ip_addr     (FPGA_IP),
    .gateway_ip_addr (GW_IP),
    .subnet_mask     (SUBNET),
    .dst_ip_addr     (PEER_IP),
    .src_mac_addr    (FPGA_MAC),
    .udp_src_port    (UDP_SP),
    .udp_dst_port    (UDP_DP),

    .app_rx_axis_tdata  (app_rx_tdata ),
    .app_rx_axis_tkeep  (app_rx_tkeep ),
    .app_rx_axis_tvalid (app_rx_tvalid),
    .app_rx_axis_tlast  (app_rx_tlast ),
    .app_rx_axis_tuser  (app_rx_tuser ),
    .app_rx_axis_tready (app_rx_ready ),

    .app_tx_axis_tdata  (app_tx_tdata ),
    .app_tx_axis_tkeep  (app_tx_tkeep ),
    .app_tx_axis_tvalid (app_tx_tvalid),
    .app_tx_axis_tlast  (app_tx_tlast ),
    .app_tx_axis_tuser  (1'b0         ),
    .app_tx_axis_tready (app_tx_tready),

    .mac_rx_axis_tdata  (mac_rx_tdata ),
    .mac_rx_axis_tkeep  (mac_rx_tkeep ),
    .mac_rx_axis_tvalid (mac_rx_tvalid),
    .mac_rx_axis_tlast  (mac_rx_tlast ),
    .mac_rx_axis_tuser  (mac_rx_tuser ),
    .mac_rx_axis_tready (mac_rx_tready),

    .mac_tx_axis_tdata  (mac_tx_tdata ),
    .mac_tx_axis_tkeep  (mac_tx_tkeep ),
    .mac_tx_axis_tvalid (mac_tx_tvalid),
    .mac_tx_axis_tlast  (mac_tx_tlast ),
    .mac_tx_axis_tuser  (mac_tx_tuser ),
    .mac_tx_axis_tready (mac_tx_ready )
);

//----------------------------------------------------------------------------
// helpers
//----------------------------------------------------------------------------
task automatic check(input logic cond, input string msg);
begin
    if (cond) $display("[%0t]   PASS: %0s", $time, msg);
    else begin
        $display("[%0t]   FAIL: %0s", $time, msg);
        errors = errors + 1;
    end
end
endtask

function automatic [15:0] ocsum(input [15:0] a, input [15:0] b);
    logic [16:0] s;
begin
    s = a + b;
    ocsum = s[16] ? s[15:0] + 16'd1 : s[15:0];
end
endfunction

task automatic put_mac(ref logic [7:0] f[$], input integer off, input [47:0] m);
begin
    f[off+0] = m[47:40]; f[off+1] = m[39:32]; f[off+2] = m[31:24];
    f[off+3] = m[23:16]; f[off+4] = m[15:8];  f[off+5] = m[7:0];
end
endtask

task automatic put_ip(ref logic [7:0] f[$], input integer off, input [31:0] a);
begin
    f[off+0] = a[31:24]; f[off+1] = a[23:16]; f[off+2] = a[15:8]; f[off+3] = a[7:0];
end
endtask

// byte extraction written as loops (xsim 2022.2 crashes on a concatenation of
// queue elements indexed by a constant expression)
function automatic [47:0] get_mac(input logic [7:0] f[$], input integer off);
    integer k;
begin
    get_mac = 48'd0;
    for (k = 0; k < 6; k = k + 1)
        get_mac[47 - 8*k -: 8] = f[off + k];
end
endfunction

function automatic [31:0] get_ip(input logic [7:0] f[$], input integer off);
    integer k;
begin
    get_ip = 32'd0;
    for (k = 0; k < 4; k = k + 1)
        get_ip[31 - 8*k -: 8] = f[off + k];
end
endfunction

//----------------------------------------------------------------------------
// mac_rx driver: one frame from a byte queue
//----------------------------------------------------------------------------
task automatic send_mac(ref logic [7:0] f[$]);
    integer n, beats, b, j, sl;
    reg [511:0] d;
    reg [63:0]  k;
begin
    n     = f.size();
    beats = (n + 63) / 64;
    for (b = 0; b < beats; b = b + 1) begin
        d = '0; k = '0;
        for (j = 0; j < 64; j = j + 1)
            if ((b*64 + j) < n) begin
                d[j*8 +: 8] = f[b*64 + j];
                k[j]        = 1'b1;
            end
        @(negedge clk);
        mac_rx_tdata  = d;
        mac_rx_tkeep  = k;
        mac_rx_tvalid = 1'b1;
        mac_rx_tlast  = (b == beats-1);
        sl = 0;
        while (!mac_rx_tready) begin
            @(negedge clk);
            sl = sl + 1;
            if (sl > BLKMAX) $fatal(1, "mac_rx stalled for good");
        end
        @(posedge clk);
    end
    @(negedge clk);
    mac_rx_tvalid = 1'b0;
    mac_rx_tlast  = 1'b0;
    mac_rx_tkeep  = '0;
end
endtask

//----------------------------------------------------------------------------
// mac_tx collector: one frame into rxf/rxc
//----------------------------------------------------------------------------
logic [7:0] rxf [0:RXBUF-1];
integer   rxc;

task automatic recv_mac(input integer maxcyc, output logic got);
    integer w, j;
begin
    rxc = 0;
    got = 1'b0;
    w   = 0;
    while (!got && (w < maxcyc)) begin
        @(posedge clk);
        w = w + 1;
        if (mac_tx_tvalid && mac_tx_ready) begin
            for (j = 0; j < 64; j = j + 1)
                if (mac_tx_tkeep[j]) begin
                    rxf[rxc] = mac_tx_tdata[j*8 +: 8];
                    rxc      = rxc + 1;
                end
            if (mac_tx_tlast) got = 1'b1;
        end
    end
end
endtask

// drive one application payload on app_tx_axis (tlast on the final beat)
task automatic send_app(input integer nbytes, input [7:0] base, input integer span);
    integer bb, jj, cnt;
    reg [511:0] d;
    reg [63:0]  k;
begin
    cnt = (nbytes + 63) / 64;
    for (bb = 0; bb < cnt; bb = bb + 1) begin
        d = '0; k = '0;
        for (jj = 0; jj < 64; jj = jj + 1)
            if ((bb*64 + jj) < nbytes) begin
                d[jj*8 +: 8] = base + ((bb*64 + jj) % span);
                k[jj] = 1'b1;
            end
        @(negedge clk);
        app_tx_tdata  = d;
        app_tx_tkeep  = k;
        app_tx_tvalid = 1'b1;
        app_tx_tlast  = (bb == cnt-1);
        while (!app_tx_tready) begin
            @(negedge clk);
            app_tx_stalled = 1'b1;             // the stack is pushing back
        end
        @(posedge clk);
    end
    @(negedge clk);
    app_tx_tvalid = 1'b0;
    app_tx_tlast  = 1'b0;
end
endtask

// collect mac_tx frames and classify them as UDP (pattern base 0x60) or ICMP echo reply
task automatic collect_frames(input integer nmax, input integer udp_len, input integer maxcyc);
    integer k;
begin
    udp_seen = 0; icmp_seen = 0; icmp_first = 0; udp_first = 0;
    for (k = 0; k < nmax; k = k + 1) begin
        recv_mac(maxcyc, got);
        if (!got) begin
            $display("  (no more frames after %0d)", k);
            k = nmax;
        end
        else if (({rxf[12], rxf[13]} == 16'h0800) && (rxf[23] == 8'h11)) begin
            if (icmp_seen == 0) udp_first = 1;
            udp_seen = udp_seen + 1;
            check(rxc == 14+20+8+udp_len,
                  $sformatf("udp frame length = %0d (got %0d)", 14+20+8+udp_len, rxc));
            check((rxf[42] == 8'h60) && (rxf[42+udp_len-1] == ((8'h60 + ((udp_len-1) % 16)) & 8'hff)),
                  "udp frame payload intact");
        end
        else if (({rxf[12], rxf[13]} == 16'h0800) && (rxf[23] == 8'h01)) begin
            if (udp_seen == 0) icmp_first = 1;
            icmp_seen = icmp_seen + 1;
            check(rxc == 50, $sformatf("icmp reply length = 50 (got %0d)", rxc));
            check(rxf[34] == 8'h00, "icmp reply type = echo reply");
            check({rxf[38], rxf[39]} == 16'h5A5A, "icmp identifier intact");
            check({rxf[40], rxf[41]} == 16'h0007, "icmp sequence intact");
        end
        else begin
            check(1'b0, $sformatf("unexpected frame: ethertype 0x%02h%02h protocol 0x%02h",
                                  rxf[12], rxf[13], rxf[23]));
        end
    end
end
endtask

//----------------------------------------------------------------------------
// frame builders (peer -> fpga)
//----------------------------------------------------------------------------
// peer ARP reply for our IP
task automatic build_arp_reply(output logic [7:0] f[$]);
    integer i;
begin
    f.delete();
    for (i = 0; i < 60; i = i + 1) f.push_back(8'h00);
    put_mac(f, 0, FPGA_MAC);
    put_mac(f, 6, PEER_MAC);
    f[12]=8'h08; f[13]=8'h06;
    f[14]=8'h00; f[15]=8'h01;      // HTYPE ethernet
    f[16]=8'h08; f[17]=8'h00;      // PTYPE ipv4
    f[18]=8'h06; f[19]=8'h04;
    f[20]=8'h00; f[21]=8'h02;      // OPER reply
    put_mac(f, 22, PEER_MAC);      // SHA
    put_ip (f, 28, PEER_IP);       // SPA
    put_mac(f, 32, FPGA_MAC);      // THA
    put_ip (f, 38, FPGA_IP);       // TPA
end
endtask

// peer ARP request asking for our IP
task automatic build_arp_request(output logic [7:0] f[$]);
    integer i;
begin
    f.delete();
    for (i = 0; i < 60; i = i + 1) f.push_back(8'h00);
    put_mac(f, 0, 48'hff_ff_ff_ff_ff_ff);
    put_mac(f, 6, PEER_MAC);
    f[12]=8'h08; f[13]=8'h06;
    f[14]=8'h00; f[15]=8'h01;
    f[16]=8'h08; f[17]=8'h00;
    f[18]=8'h06; f[19]=8'h04;
    f[20]=8'h00; f[21]=8'h01;      // OPER request
    put_mac(f, 22, PEER_MAC);      // SHA
    put_ip (f, 28, PEER_IP);       // SPA
    put_mac(f, 32, 48'h0);         // THA unknown
    put_ip (f, 38, FPGA_IP);       // TPA = our address
end
endtask

// peer ICMP echo request (8 byte header + 8 byte payload)
task automatic build_icmp_req(output logic [7:0] f[$], input [15:0] ident, input [15:0] seq);
    integer i;
    reg [15:0] sum, cks;
begin
    f.delete();
    for (i = 0; i < 50; i = i + 1) f.push_back(8'h00);
    put_mac(f, 0, FPGA_MAC);
    put_mac(f, 6, PEER_MAC);
    f[12]=8'h08; f[13]=8'h00;
    f[14]=8'h45; f[15]=8'h00;
    f[16]=8'h00; f[17]=8'd36;      // total length = 20 + 16
    f[18]=8'h00; f[19]=8'h01;
    f[20]=8'h00; f[21]=8'h00;
    f[22]=8'h40; f[23]=8'h01;      // TTL, protocol icmp
    f[24]=8'h00; f[25]=8'h00;
    put_ip (f, 26, PEER_IP);
    put_ip (f, 30, FPGA_IP);
    sum = 16'd0;
    for (i = 14; i < 34; i = i + 2) sum = ocsum(sum, {f[i], f[i+1]});
    cks = ~sum;
    f[24]=cks[15:8]; f[25]=cks[7:0];

    f[34]=8'h08; f[35]=8'h00;      // echo request
    f[36]=8'h00; f[37]=8'h00;      // checksum
    f[38]=ident[15:8]; f[39]=ident[7:0];
    f[40]=seq[15:8];   f[41]=seq[7:0];
    for (i = 0; i < 8; i = i + 1) f[42+i] = 8'hA0 + i;
    sum = 16'd0;
    for (i = 34; i < 50; i = i + 2) sum = ocsum(sum, {f[i], f[i+1]});
    cks = ~sum;
    f[36]=cks[15:8]; f[37]=cks[7:0];
end
endtask

// peer UDP datagram (payload bytes 8'h40 + i), frame padded to 60 byte minimum
task automatic build_udp_frame(output logic [7:0] f[$], input integer plen);
    integer i, total, frame_len;
    reg [15:0] sum, cks;
begin
    total     = 42 + plen;
    frame_len = (total < 60) ? 60 : total;
    f.delete();
    for (i = 0; i < frame_len; i = i + 1) f.push_back(8'h00);
    put_mac(f, 0, FPGA_MAC);
    put_mac(f, 6, PEER_MAC);
    f[12]=8'h08; f[13]=8'h00;
    f[14]=8'h45; f[15]=8'h00;
    f[16]=(20+8+plen)>>8; f[17]=(20+8+plen)&8'hff;
    f[18]=8'h12; f[19]=8'h34;
    f[20]=8'h00; f[21]=8'h00;
    f[22]=8'h40; f[23]=8'h11;      // udp
    f[24]=8'h00; f[25]=8'h00;
    put_ip (f, 26, PEER_IP);
    put_ip (f, 30, FPGA_IP);
    sum = 16'd0;
    for (i = 14; i < 34; i = i + 2) sum = ocsum(sum, {f[i], f[i+1]});
    cks = ~sum;
    f[24]=cks[15:8]; f[25]=cks[7:0];
    f[34]=UDP_DP[15:8]; f[35]=UDP_DP[7:0];   // src = remote port
    f[36]=UDP_SP[15:8]; f[37]=UDP_SP[7:0];   // dst = local port
    f[38]=(8+plen)>>8;  f[39]=(8+plen)&8'hff;
    f[40]=8'h00; f[41]=8'h00;                // checksum omitted
    for (i = 0; i < plen; i = i + 1) f[42+i] = 8'h40 + i;
end
endtask

//----------------------------------------------------------------------------
// stimulus
//----------------------------------------------------------------------------
logic [7:0] fq[$];
integer   i, w, n;
logic [15:0] sum, cks;
integer   rxbytes;
initial begin : main
    repeat (10) @(negedge clk);
    rst = 1'b0;
    repeat (10) @(negedge clk);

    //====================================================================
    // 1. ARP send: descriptor -> ARP request
    //====================================================================
    $display("--- 1. ARP send (descriptor -> ARP request) ---");
    @(negedge clk);
    desc_v = 1'b1;
    while (!desc_r) @(negedge clk);
    @(posedge clk);
    @(negedge clk);
    desc_v = 1'b0;

    recv_mac(20000, got);
    check(got, "ARP request transmitted");
    if (got) begin
        check(rxc == 42, "ARP request length = 42");
        check({rxf[12], rxf[13]} == 16'h0806, "ARP request ethertype = 0x0806");
        check(get_mac(rxf, 0) == 48'hff_ff_ff_ff_ff_ff, "ARP request eth dst = broadcast");
        check(get_mac(rxf, 6) == FPGA_MAC, "ARP request eth src = FPGA MAC");
        check({rxf[20], rxf[21]} == 16'h0001, "ARP request OPER = request");
        check(get_ip(rxf, 28) == FPGA_IP, "ARP request SPA = FPGA IP");
        check(get_ip(rxf, 38) == PEER_IP, "ARP request TPA = peer IP");
    end

    //====================================================================
    // 2. ARP receive: peer reply -> configuration_done
    //====================================================================
    $display("--- 2. ARP receive (peer reply -> configuration_done) ---");
    build_arp_reply(fq);
    send_mac(fq);
    w = 0;
    while (!cfg_done && (w < 20000)) begin @(negedge clk); w = w + 1; end
    check(cfg_done, "configuration_done after the ARP reply");

    //====================================================================
    // 3. ARP receive request -> ARP reply transmit
    //====================================================================
    $display("--- 3. ARP request in -> unicast ARP reply out ---");
    build_arp_request(fq);
    send_mac(fq);
    recv_mac(20000, got);
    check(got, "ARP reply transmitted for the peer request");
    if (got) begin
        check({rxf[12], rxf[13]} == 16'h0806, "ARP reply ethertype = 0x0806");
        check({rxf[20], rxf[21]} == 16'h0002, "ARP reply OPER = reply");
        check(get_mac(rxf, 0) == PEER_MAC, "ARP reply eth dst = requester MAC");
        check(get_mac(rxf, 6) == FPGA_MAC, "ARP reply eth src = FPGA MAC");
        check(get_mac(rxf, 22) == FPGA_MAC, "ARP reply SHA = FPGA MAC");
        check(get_ip (rxf, 28) == FPGA_IP, "ARP reply SPA = FPGA IP");
        check(get_mac(rxf, 32) == PEER_MAC, "ARP reply THA = requester MAC");
        check(get_ip (rxf, 38) == PEER_IP, "ARP reply TPA = peer IP");
    end

    //====================================================================
    // 4. ICMP receive -> ICMP reply transmit
    //====================================================================
    $display("--- 4. ICMP echo request in -> echo reply out ---");
    repeat (20) @(negedge clk);
    build_icmp_req(fq, 16'h1234, 16'h0001);
    send_mac(fq);
    recv_mac(20000, got);
    check(got, "ICMP echo reply transmitted");
    if (got) begin
        check(rxc == 50, "ICMP reply length = 50");
        check({rxf[12], rxf[13]} == 16'h0800, "ICMP reply ethertype = 0x0800");
        check(rxf[23] == 8'h01, "ICMP reply ip protocol = icmp");
        check(get_ip(rxf, 26) == FPGA_IP, "ICMP reply ip src = FPGA IP");
        check(get_ip(rxf, 30) == PEER_IP, "ICMP reply ip dst = peer IP");
        check(rxf[34] == 8'h00, "ICMP reply type = echo reply");
        check(rxf[35] == 8'h00, "ICMP reply code = 0");
        check({rxf[38], rxf[39]} == 16'h1234, "ICMP reply identifier preserved");
        check({rxf[40], rxf[41]} == 16'h0001, "ICMP reply sequence preserved");
        sum = 16'd0;
        for (i = 34; i < 50; i = i + 2) sum = ocsum(sum, {rxf[i], rxf[i+1]});
        check(sum == 16'hffff, "ICMP reply checksum valid");
        check(rxf[42] == 8'hA0 && rxf[49] == 8'hA7, "ICMP reply payload preserved");
    end

    //====================================================================
    // 5. UDP transmit
    //====================================================================
    $display("--- 5. UDP transmit (app payload -> UDP frame) ---");
    repeat (20) @(negedge clk);
    send_app(100, 8'h80, 251);

    recv_mac(20000, got);
    check(got, "UDP frame transmitted");
    if (got) begin
        check(rxc == 14+20+8+100, "UDP frame length = 142");
        check(get_mac(rxf, 0) == PEER_MAC, "UDP frame eth dst = resolved peer MAC");
        check(get_mac(rxf, 6) == FPGA_MAC, "UDP frame eth src = FPGA MAC");
        check({rxf[12], rxf[13]} == 16'h0800, "UDP frame ethertype = 0x0800");
        check(rxf[23] == 8'h11, "UDP frame ip protocol = udp");
        check(get_ip(rxf, 26) == FPGA_IP, "UDP frame ip src = FPGA IP");
        check(get_ip(rxf, 30) == PEER_IP, "UDP frame ip dst = peer IP");
        check({rxf[16], rxf[17]} == 16'd128, "UDP frame ip total length = 128");
        check({rxf[34], rxf[35]} == UDP_SP, "UDP frame source port");
        check({rxf[36], rxf[37]} == UDP_DP, "UDP frame destination port");
        check({rxf[38], rxf[39]} == 16'd108, "UDP frame udp length = 108");
        sum = 16'd0;
        for (i = 26; i < 34; i = i + 2) sum = ocsum(sum, {rxf[i], rxf[i+1]});
        sum = ocsum(sum, 16'h0011);
        sum = ocsum(sum, {rxf[38], rxf[39]});
        for (i = 34; i < 142; i = i + 2) sum = ocsum(sum, {rxf[i], rxf[i+1]});
        check(sum == 16'hffff, "UDP frame udp checksum valid");
        check(rxf[42] == 8'h80 && rxf[141] == 8'hE3, "UDP frame payload intact");
    end

    //====================================================================
    // 6. UDP receive
    //====================================================================
    $display("--- 6. UDP receive (65 byte payload, 60 byte pad) ---");
    repeat (20) @(negedge clk);
    build_udp_frame(fq, 65);
    send_mac(fq);
    rxbytes = 0; got = 1'b0; w = 0;
    while (!got && (w < 20000)) begin
        @(posedge clk);
        w = w + 1;
        if (app_rx_tvalid && app_rx_ready) begin
            for (i = 0; i < 64; i = i + 1)
                if (app_rx_tkeep[i]) begin
                    rxf[rxbytes] = app_rx_tdata[i*8 +: 8];
                    if (rxf[rxbytes] !== (8'h40 + rxbytes)) begin
                        $display("  byte %0d = %02h expected %02h",
                                 rxbytes, rxf[rxbytes], 8'h40 + rxbytes);
                        errors = errors + 1;
                    end
                    rxbytes = rxbytes + 1;
                end
            if (app_rx_tlast) got = 1'b1;
        end
    end
    check(got, "UDP payload received on app_rx");
    check(rxbytes == 65, "app_rx payload length = 65 (ethernet pad trimmed)");

    //====================================================================
    // 7a. arbitration: ICMP reply pending first, then a UDP frame
    //====================================================================
    $display("--- 7a. arbitration: ICMP pending first, then UDP ---");
    repeat (40) @(negedge clk);
    mac_tx_ready = 1'b0;                       // park the mac so nothing drains
    build_icmp_req(fq, 16'h5A5A, 16'h0007);
    send_mac(fq);
    w = 0;
    while (!u_stack.icmp2ip_tvalid && (w < 20000)) begin @(negedge clk); w = w + 1; end
    check(u_stack.icmp2ip_tvalid, "ICMP reply pending on the tx arbiter");
    fork
        begin : a_udp
            send_app(512, 8'h60, 16);          // fits the udp tx buffer, so it goes pending too
        end
        begin : a_watch
            integer ww;
            ww = 0;
            while (!u_stack.u_udp_tx_tvalid && (ww < 40000)) begin @(negedge clk); ww = ww + 1; end
            check(u_stack.u_udp_tx_tvalid, "UDP frame pending while the ICMP reply is held");
            mac_tx_ready = 1'b1;               // open the mac: both frames drain
        end
        begin : a_collect
            collect_frames(2, 512, 80000);
        end
    join
    check(udp_seen == 1, "7a: UDP frame transmitted");
    check(icmp_seen == 1, "7a: ICMP frame transmitted");
    check(icmp_first, "7a: ICMP frame goes out before the UDP frame");

    //====================================================================
    // 7b. arbitration: UDP frame pending first, then an ICMP reply
    //====================================================================
    $display("--- 7b. arbitration: UDP pending first, then ICMP ---");
    repeat (40) @(negedge clk);
    mac_tx_ready = 1'b0;
    fork
        begin : b_udp
            send_app(512, 8'h60, 16);
        end
        begin : b_watch
            integer ww;
            ww = 0;
            while (!u_stack.u_udp_tx_tvalid && (ww < 40000)) begin @(negedge clk); ww = ww + 1; end
            check(u_stack.u_udp_tx_tvalid, "UDP frame pending on the tx arbiter");
            build_icmp_req(fq, 16'h5A5A, 16'h0007);
            send_mac(fq);
            ww = 0;
            while (!u_stack.icmp2ip_tvalid && (ww < 40000)) begin @(negedge clk); ww = ww + 1; end
            check(u_stack.icmp2ip_tvalid, "ICMP reply pending while the UDP frame is held");
            mac_tx_ready = 1'b1;
        end
        begin : b_collect
            collect_frames(2, 512, 80000);
        end
    join
    check(udp_seen == 1, "7b: UDP frame transmitted");
    check(icmp_seen == 1, "7b: ICMP frame transmitted");
    check(udp_first, "7b: UDP frame goes out before the ICMP frame");

    //====================================================================
    // 8. RX backpressure: stalled application stalls mac_rx
    //====================================================================
    $display("--- 8. RX backpressure (stalled app_rx -> mac_rx) ---");
    repeat (40) @(negedge clk);
    app_rx_ready = 1'b0;
    build_udp_frame(fq, 12000);
    fork
        begin : send_long
            send_mac(fq);
        end
        begin : watch_stall
            integer ww;
            ww = 0;
            rxbytes = 0;
            while ((ww < 400000) && !mac_rx_stalled) begin
                @(negedge clk);
                ww = ww + 1;
                if (!mac_rx_tready) mac_rx_stalled = 1;
            end
        end
    join
    check(mac_rx_stalled, "input backpressure propagated to mac_rx_axis");

    app_rx_ready = 1'b1;
    rxbytes = 0; got = 1'b0; w = 0;
    while (!got && (w < 200000)) begin
        @(posedge clk);
        w = w + 1;
        if (app_rx_tvalid && app_rx_ready) begin
            for (i = 0; i < 64; i = i + 1)
                if (app_rx_tkeep[i]) rxbytes = rxbytes + 1;
            if (app_rx_tlast) got = 1'b1;
        end
    end
    check(got, "datagram drained after the stall");
    check(rxbytes == 12000, "payload length = 12000 after the stall");

    //====================================================================
    // 9. TX backpressure: stalled mac_tx stalls app_tx
    //====================================================================
    $display("--- 9. TX backpressure (stalled mac_tx -> app_tx) ---");
    repeat (40) @(negedge clk);
    mac_tx_ready   = 1'b0;
    app_tx_stalled = 1'b0;
    fork
        begin : tx_drive
            integer k;
            for (k = 0; k < 12; k = k + 1)          // 144000 bytes: more than the tx pipeline can hold
                send_app(12000, 8'h40, 251);
        end
        begin : tx_release
            integer ww;
            ww = 0;
            while ((ww < 400000) && !app_tx_stalled) begin @(negedge clk); ww = ww + 1; end
            check(app_tx_stalled, "output backpressure propagated to app_tx_axis");
            repeat (200) @(negedge clk);            // hold the stall for a while
            mac_tx_ready = 1'b1;                    // open the mac: the backlog must drain
        end
        begin : tx_collect
            integer k;
            for (k = 0; k < 12; k = k + 1) begin
                recv_mac(400000, got);
                if (!got) begin
                    check(1'b0, $sformatf("frame %0d was not transmitted", k));
                    k = 12;
                end
                else begin
                    check(rxc == 14+20+8+12000,
                          $sformatf("frame%0d length = %0d (got %0d)", k, 14+20+8+12000, rxc));
                    check((rxf[42] == 8'h40) && (rxf[42+11999] == ((8'h40 + (11999 % 251)) & 8'hff)),
                          $sformatf("frame%0d payload intact", k));
                end
            end
        end
    join

    //====================================================================
    repeat (40) @(negedge clk);
    $display("--- summary ---");
    if (errors == 0) $display("TEST_PASS");
    else             $display("TEST_FAIL %0d error(s)", errors);
    $finish;
end

initial begin
    #20000000;
    $fatal(1, "global timeout");
end

endmodule
`default_nettype wire
