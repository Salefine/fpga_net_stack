/*

Copyright (c) 2023 Alex Forencich

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.

*/

// Language: Verilog 2001

`resetall
`timescale 1ns / 1ps
`default_nettype none

/*
 * Transceiver and PHY quad wrapper
 *
 * COUNT PHY ports are generated from one description; port 1 always exists,
 * ports 2..4 are tied off when COUNT is smaller.  The gtwiz_versal IP channel
 * connections cannot be generated with a for loop (port names such as
 * INTF0_TX0_ch_txdata cannot be indexed), so the instance is selected with
 * `generate if` on GT_CHANNELS: only the branch that matches the IP that was
 * actually generated is elaborated, the other branches are skipped.
 */
module eth_xcvr_phy_quad_wrapper #
(
    // number of PHY ports to build (1..4)
    parameter COUNT = 4,
    // number of channels the gtwiz_versal IP exposes:
    //   1 -> one interface, one lane   (INTF0_TX0/RX0 only)
    //   4 -> four interfaces, one lane (INTF0..INTF3, each TX0/RX0)
    parameter GT_CHANNELS = COUNT,
    parameter DATA_WIDTH = 64,
    parameter CTRL_WIDTH = (DATA_WIDTH/8),
    parameter HDR_WIDTH = 2,
    parameter PRBS31_ENABLE = 0,
    parameter TX_SERDES_PIPELINE = 0,
    parameter RX_SERDES_PIPELINE = 0,
    parameter BITSLIP_HIGH_CYCLES = 1,
    parameter BITSLIP_LOW_CYCLES = 8,
    parameter COUNT_125US = 125000/6.4
)
(
    input  wire                   xcvr_ctrl_clk,
    input  wire                   xcvr_ctrl_rst,

    /*
     * Common
     */
    output wire                   xcvr_gtpowergood_out,

    /*
     * PLL
     */
    input  wire                   xcvr_gtrefclk00_in,

    /*
     * Serial data
     */
    output wire [3:0]       xcvr_txp,
    output wire [3:0]       xcvr_txn,
    input  wire [3:0]       xcvr_rxp,
    input  wire [3:0]       xcvr_rxn,

    /*
     * PHY connections
     */
    output wire                   phy_1_tx_clk,
    output wire                   phy_1_tx_rst,
    input  wire [DATA_WIDTH-1:0]  phy_1_xgmii_txd,
    input  wire [CTRL_WIDTH-1:0]  phy_1_xgmii_txc,
    output wire                   phy_1_rx_clk,
    output wire                   phy_1_rx_rst,
    output wire [DATA_WIDTH-1:0]  phy_1_xgmii_rxd,
    output wire [CTRL_WIDTH-1:0]  phy_1_xgmii_rxc,
    output wire                   phy_1_tx_bad_block,
    output wire [6:0]             phy_1_rx_error_count,
    output wire                   phy_1_rx_bad_block,
    output wire                   phy_1_rx_sequence_error,
    output wire                   phy_1_rx_block_lock,
    output wire                   phy_1_rx_high_ber,
    output wire                   phy_1_rx_status,
    input  wire                   phy_1_cfg_tx_prbs31_enable,
    input  wire                   phy_1_cfg_rx_prbs31_enable,

    output wire                   phy_2_tx_clk,
    output wire                   phy_2_tx_rst,
    input  wire [DATA_WIDTH-1:0]  phy_2_xgmii_txd,
    input  wire [CTRL_WIDTH-1:0]  phy_2_xgmii_txc,
    output wire                   phy_2_rx_clk,
    output wire                   phy_2_rx_rst,
    output wire [DATA_WIDTH-1:0]  phy_2_xgmii_rxd,
    output wire [CTRL_WIDTH-1:0]  phy_2_xgmii_rxc,
    output wire                   phy_2_tx_bad_block,
    output wire [6:0]             phy_2_rx_error_count,
    output wire                   phy_2_rx_bad_block,
    output wire                   phy_2_rx_sequence_error,
    output wire                   phy_2_rx_block_lock,
    output wire                   phy_2_rx_high_ber,
    output wire                   phy_2_rx_status,
    input  wire                   phy_2_cfg_tx_prbs31_enable,
    input  wire                   phy_2_cfg_rx_prbs31_enable,

    output wire                   phy_3_tx_clk,
    output wire                   phy_3_tx_rst,
    input  wire [DATA_WIDTH-1:0]  phy_3_xgmii_txd,
    input  wire [CTRL_WIDTH-1:0]  phy_3_xgmii_txc,
    output wire                   phy_3_rx_clk,
    output wire                   phy_3_rx_rst,
    output wire [DATA_WIDTH-1:0]  phy_3_xgmii_rxd,
    output wire [CTRL_WIDTH-1:0]  phy_3_xgmii_rxc,
    output wire                   phy_3_tx_bad_block,
    output wire [6:0]             phy_3_rx_error_count,
    output wire                   phy_3_rx_bad_block,
    output wire                   phy_3_rx_sequence_error,
    output wire                   phy_3_rx_block_lock,
    output wire                   phy_3_rx_high_ber,
    output wire                   phy_3_rx_status,
    input  wire                   phy_3_cfg_tx_prbs31_enable,
    input  wire                   phy_3_cfg_rx_prbs31_enable,

    output wire                   phy_4_tx_clk,
    output wire                   phy_4_tx_rst,
    input  wire [DATA_WIDTH-1:0]  phy_4_xgmii_txd,
    input  wire [CTRL_WIDTH-1:0]  phy_4_xgmii_txc,
    output wire                   phy_4_rx_clk,
    output wire                   phy_4_rx_rst,
    output wire [DATA_WIDTH-1:0]  phy_4_xgmii_rxd,
    output wire [CTRL_WIDTH-1:0]  phy_4_xgmii_rxc,
    output wire                   phy_4_tx_bad_block,
    output wire [6:0]             phy_4_rx_error_count,
    output wire                   phy_4_rx_bad_block,
    output wire                   phy_4_rx_sequence_error,
    output wire                   phy_4_rx_block_lock,
    output wire                   phy_4_rx_high_ber,
    output wire                   phy_4_rx_status,
    input  wire                   phy_4_cfg_tx_prbs31_enable,
    input  wire                   phy_4_cfg_rx_prbs31_enable
);

initial begin
    if (COUNT < 1 || COUNT > 4) begin
        $error("Error: COUNT must be 1..4 (instance %m)");
        $finish;
    end
    if (GT_CHANNELS != 1 && GT_CHANNELS != 2 && GT_CHANNELS != 4) begin
        $error("Error: GT_CHANNELS must be 1, 2 or 4 (instance %m)");
        $finish;
    end
    if (GT_CHANNELS < COUNT) begin
        $error("Error: the GT IP exposes fewer channels than COUNT (instance %m)");
        $finish;
    end
end

//-----------------------------------------------------------------------------
// per-channel signal arrays.  The module ports are kept flat (phy_1_..phy_4_)
// so the instantiating design does not change; these arrays let the PHY
// instances and the GT wiring be generated from one description.
//-----------------------------------------------------------------------------
wire [DATA_WIDTH-1:0] phy_xgmii_txd_i [0:3];
wire [CTRL_WIDTH-1:0] phy_xgmii_txc_i [0:3];
wire [DATA_WIDTH-1:0] phy_xgmii_rxd_i [0:3];
wire [CTRL_WIDTH-1:0] phy_xgmii_rxc_i [0:3];
wire                  phy_tx_clk_i    [0:3];
wire                  phy_tx_rst_i    [0:3];
wire                  phy_rx_clk_i    [0:3];
wire                  phy_rx_rst_i    [0:3];
wire                  phy_tx_bad_block_i     [0:3];
wire [6:0]            phy_rx_error_count_i   [0:3];
wire                  phy_rx_bad_block_i     [0:3];
wire                  phy_rx_sequence_error_i[0:3];
wire                  phy_rx_block_lock_i    [0:3];
wire                  phy_rx_high_ber_i      [0:3];
wire                  phy_rx_status_i        [0:3];
wire                  phy_cfg_tx_prbs31_i    [0:3];
wire                  phy_cfg_rx_prbs31_i    [0:3];

wire [3:0]  gt_reset_tx_done;
wire [3:0]  gt_reset_rx_done;

wire [5:0]  gt_txheader      [0:3];
wire [63:0] gt_txdata        [0:3];
wire        gt_rxgearboxslip [0:3];
wire [5:0]  gt_rxheader      [0:3];
wire [1:0]  gt_rxheadervalid [0:3];
wire [63:0] gt_rxdata        [0:3];
wire [1:0]  gt_rxdatavalid   [0:3];
wire        phy_rx_reset_req [0:3];

//-----------------------------------------------------------------------------
// flat port <-> per-channel array mapping
//-----------------------------------------------------------------------------
assign phy_xgmii_txd_i[0] = phy_1_xgmii_txd;
assign phy_xgmii_txc_i[0] = phy_1_xgmii_txc;
assign phy_cfg_tx_prbs31_i[0] = phy_1_cfg_tx_prbs31_enable;
assign phy_cfg_rx_prbs31_i[0] = phy_1_cfg_rx_prbs31_enable;
assign phy_1_xgmii_rxd        = phy_xgmii_rxd_i[0];
assign phy_1_xgmii_rxc        = phy_xgmii_rxc_i[0];
assign phy_1_tx_clk           = phy_tx_clk_i[0];
assign phy_1_tx_rst           = phy_tx_rst_i[0];
assign phy_1_rx_clk           = phy_rx_clk_i[0];
assign phy_1_rx_rst           = phy_rx_rst_i[0];
assign phy_1_tx_bad_block     = phy_tx_bad_block_i[0];
assign phy_1_rx_error_count   = phy_rx_error_count_i[0];
assign phy_1_rx_bad_block     = phy_rx_bad_block_i[0];
assign phy_1_rx_sequence_error= phy_rx_sequence_error_i[0];
assign phy_1_rx_block_lock    = phy_rx_block_lock_i[0];
assign phy_1_rx_high_ber      = phy_rx_high_ber_i[0];
assign phy_1_rx_status        = phy_rx_status_i[0];

assign phy_xgmii_txd_i[1] = (COUNT > 1) ? phy_2_xgmii_txd : {DATA_WIDTH{1'b0}};
assign phy_xgmii_txc_i[1] = (COUNT > 1) ? phy_2_xgmii_txc : {CTRL_WIDTH{1'b0}};
assign phy_cfg_tx_prbs31_i[1] = (COUNT > 1) ? phy_2_cfg_tx_prbs31_enable : 1'b0;
assign phy_cfg_rx_prbs31_i[1] = (COUNT > 1) ? phy_2_cfg_rx_prbs31_enable : 1'b0;
assign phy_2_xgmii_rxd        = (COUNT > 1) ? phy_xgmii_rxd_i[1] : {DATA_WIDTH{1'b0}};
assign phy_2_xgmii_rxc        = (COUNT > 1) ? phy_xgmii_rxc_i[1] : {CTRL_WIDTH{1'b0}};
assign phy_2_tx_clk           = (COUNT > 1) ? phy_tx_clk_i[1] : 1'b0;
assign phy_2_tx_rst           = (COUNT > 1) ? phy_tx_rst_i[1] : 1'b0;
assign phy_2_rx_clk           = (COUNT > 1) ? phy_rx_clk_i[1] : 1'b0;
assign phy_2_rx_rst           = (COUNT > 1) ? phy_rx_rst_i[1] : 1'b0;
assign phy_2_tx_bad_block     = (COUNT > 1) ? phy_tx_bad_block_i[1] : 1'b0;
assign phy_2_rx_error_count   = (COUNT > 1) ? phy_rx_error_count_i[1] : 7'd0;
assign phy_2_rx_bad_block     = (COUNT > 1) ? phy_rx_bad_block_i[1] : 1'b0;
assign phy_2_rx_sequence_error= (COUNT > 1) ? phy_rx_sequence_error_i[1] : 1'b0;
assign phy_2_rx_block_lock    = (COUNT > 1) ? phy_rx_block_lock_i[1] : 1'b0;
assign phy_2_rx_high_ber      = (COUNT > 1) ? phy_rx_high_ber_i[1] : 1'b0;
assign phy_2_rx_status        = (COUNT > 1) ? phy_rx_status_i[1] : 1'b0;

assign phy_xgmii_txd_i[2] = (COUNT > 2) ? phy_3_xgmii_txd : {DATA_WIDTH{1'b0}};
assign phy_xgmii_txc_i[2] = (COUNT > 2) ? phy_3_xgmii_txc : {CTRL_WIDTH{1'b0}};
assign phy_cfg_tx_prbs31_i[2] = (COUNT > 2) ? phy_3_cfg_tx_prbs31_enable : 1'b0;
assign phy_cfg_rx_prbs31_i[2] = (COUNT > 2) ? phy_3_cfg_rx_prbs31_enable : 1'b0;
assign phy_3_xgmii_rxd        = (COUNT > 2) ? phy_xgmii_rxd_i[2] : {DATA_WIDTH{1'b0}};
assign phy_3_xgmii_rxc        = (COUNT > 2) ? phy_xgmii_rxc_i[2] : {CTRL_WIDTH{1'b0}};
assign phy_3_tx_clk           = (COUNT > 2) ? phy_tx_clk_i[2] : 1'b0;
assign phy_3_tx_rst           = (COUNT > 2) ? phy_tx_rst_i[2] : 1'b0;
assign phy_3_rx_clk           = (COUNT > 2) ? phy_rx_clk_i[2] : 1'b0;
assign phy_3_rx_rst           = (COUNT > 2) ? phy_rx_rst_i[2] : 1'b0;
assign phy_3_tx_bad_block     = (COUNT > 2) ? phy_tx_bad_block_i[2] : 1'b0;
assign phy_3_rx_error_count   = (COUNT > 2) ? phy_rx_error_count_i[2] : 7'd0;
assign phy_3_rx_bad_block     = (COUNT > 2) ? phy_rx_bad_block_i[2] : 1'b0;
assign phy_3_rx_sequence_error= (COUNT > 2) ? phy_rx_sequence_error_i[2] : 1'b0;
assign phy_3_rx_block_lock    = (COUNT > 2) ? phy_rx_block_lock_i[2] : 1'b0;
assign phy_3_rx_high_ber      = (COUNT > 2) ? phy_rx_high_ber_i[2] : 1'b0;
assign phy_3_rx_status        = (COUNT > 2) ? phy_rx_status_i[2] : 1'b0;

assign phy_xgmii_txd_i[3] = (COUNT > 3) ? phy_4_xgmii_txd : {DATA_WIDTH{1'b0}};
assign phy_xgmii_txc_i[3] = (COUNT > 3) ? phy_4_xgmii_txc : {CTRL_WIDTH{1'b0}};
assign phy_cfg_tx_prbs31_i[3] = (COUNT > 3) ? phy_4_cfg_tx_prbs31_enable : 1'b0;
assign phy_cfg_rx_prbs31_i[3] = (COUNT > 3) ? phy_4_cfg_rx_prbs31_enable : 1'b0;
assign phy_4_xgmii_rxd        = (COUNT > 3) ? phy_xgmii_rxd_i[3] : {DATA_WIDTH{1'b0}};
assign phy_4_xgmii_rxc        = (COUNT > 3) ? phy_xgmii_rxc_i[3] : {CTRL_WIDTH{1'b0}};
assign phy_4_tx_clk           = (COUNT > 3) ? phy_tx_clk_i[3] : 1'b0;
assign phy_4_tx_rst           = (COUNT > 3) ? phy_tx_rst_i[3] : 1'b0;
assign phy_4_rx_clk           = (COUNT > 3) ? phy_rx_clk_i[3] : 1'b0;
assign phy_4_rx_rst           = (COUNT > 3) ? phy_rx_rst_i[3] : 1'b0;
assign phy_4_tx_bad_block     = (COUNT > 3) ? phy_tx_bad_block_i[3] : 1'b0;
assign phy_4_rx_error_count   = (COUNT > 3) ? phy_rx_error_count_i[3] : 7'd0;
assign phy_4_rx_bad_block     = (COUNT > 3) ? phy_rx_bad_block_i[3] : 1'b0;
assign phy_4_rx_sequence_error= (COUNT > 3) ? phy_rx_sequence_error_i[3] : 1'b0;
assign phy_4_rx_block_lock    = (COUNT > 3) ? phy_rx_block_lock_i[3] : 1'b0;
assign phy_4_rx_high_ber      = (COUNT > 3) ? phy_rx_high_ber_i[3] : 1'b0;
assign phy_4_rx_status        = (COUNT > 3) ? phy_rx_status_i[3] : 1'b0;

//-----------------------------------------------------------------------------
// PHY instances and their reset synchronizers, one per channel
//-----------------------------------------------------------------------------
genvar i;

generate
for (i = 0; i < COUNT; i = i + 1) begin : g_phy

    sync_reset #(
        .N(4)
    )
    tx_reset_sync_inst (
        .clk(phy_tx_clk_i[i]),
        .rst(!gt_reset_tx_done[i]),
        .out(phy_tx_rst_i[i])
    );

    sync_reset #(
        .N(4)
    )
    rx_reset_sync_inst (
        .clk(phy_rx_clk_i[i]),
        .rst(!gt_reset_rx_done[i]),
        .out(phy_rx_rst_i[i])
    );

    eth_phy_10g #(
        .DATA_WIDTH(DATA_WIDTH),
        .CTRL_WIDTH(CTRL_WIDTH),
        .HDR_WIDTH(HDR_WIDTH),
        .BIT_REVERSE(1),
        .SCRAMBLER_DISABLE(0),
        .PRBS31_ENABLE(PRBS31_ENABLE),
        .TX_SERDES_PIPELINE(TX_SERDES_PIPELINE),
        .RX_SERDES_PIPELINE(RX_SERDES_PIPELINE),
        .BITSLIP_HIGH_CYCLES(BITSLIP_HIGH_CYCLES),
        .BITSLIP_LOW_CYCLES(BITSLIP_LOW_CYCLES),
        .COUNT_125US(COUNT_125US)
    )
    phy_inst (
        // xgmii
        .tx_clk(phy_tx_clk_i[i]),
        .tx_rst(phy_tx_rst_i[i]),
        .rx_clk(phy_rx_clk_i[i]),
        .rx_rst(phy_rx_rst_i[i]),
        .xgmii_txd(phy_xgmii_txd_i[i]),
        .xgmii_txc(phy_xgmii_txc_i[i]),
        .xgmii_rxd(phy_xgmii_rxd_i[i]),
        .xgmii_rxc(phy_xgmii_rxc_i[i]),

        // gt
        .serdes_tx_data(gt_txdata[i]),
        .serdes_tx_hdr(gt_txheader[i]),
        .serdes_rx_data(gt_rxdata[i]),
        .serdes_rx_hdr(gt_rxheader[i]),
        .serdes_rx_bitslip(gt_rxgearboxslip[i]),
        .serdes_rx_reset_req(phy_rx_reset_req[i]),
        .tx_bad_block(phy_tx_bad_block_i[i]),
        .rx_error_count(phy_rx_error_count_i[i]),
        .rx_bad_block(phy_rx_bad_block_i[i]),
        .rx_sequence_error(phy_rx_sequence_error_i[i]),
        .rx_block_lock(phy_rx_block_lock_i[i]),
        .rx_high_ber(phy_rx_high_ber_i[i]),
        .rx_status(phy_rx_status_i[i]),
        .cfg_tx_prbs31_enable(phy_cfg_tx_prbs31_i[i]),
        .cfg_rx_prbs31_enable(phy_cfg_rx_prbs31_i[i])
    );

end
endgenerate

// channels that are not built keep the GT interface quiet
generate
for (i = COUNT; i < 4; i = i + 1) begin : g_phy_unused
    assign gt_txdata[i]        = 64'd0;
    assign gt_txheader[i]      = 6'd0;
    assign gt_rxgearboxslip[i] = 1'b0;
    assign gt_rxdata[i]        = 64'd0;
    assign gt_rxheader[i]      = 6'd0;
    assign gt_rxdatavalid[i]   = 2'd0;
    assign gt_rxheadervalid[i] = 2'd0;
end
endgenerate

//-----------------------------------------------------------------------------
// gtwiz_versal channel connections.  A port name such as INTF0_TX0_ch_txdata
// cannot be produced by a for loop, so the whole instance is selected by
// generate-if on GT_CHANNELS.  Only the selected branch is elaborated, so the
// wrapper compiles against whichever IP variant was generated.
//-----------------------------------------------------------------------------
generate
if (GT_CHANNELS == 1) begin : g_gt_1ch

    eth_xcvr_gt_full eth_xcvr_gt_full_inst (
        // common
        .gtpowergood(xcvr_gtpowergood_out),
        .gtwiz_freerun_clk(xcvr_ctrl_clk),
        .INTF0_rst_all_in(xcvr_ctrl_rst),
        .INTF0_rst_tx_pll_and_datapath_in(1'b0),
        .INTF0_rst_tx_datapath_in(1'b0),
        .INTF0_rst_tx_done_out(gt_reset_tx_done[0]),
        .INTF0_rst_rx_pll_and_datapath_in(1'b0),
        .INTF0_rst_rx_datapath_in(phy_rx_reset_req[0]),
        .INTF0_rst_rx_done_out(gt_reset_rx_done[0]),

        // PLL / serial data
        .QUAD0_GTREFCLK0(xcvr_gtrefclk00_in),
        .INTF0_RX_usrclk(phy_rx_clk_i[0]),
        .INTF0_TX_usrclk(phy_tx_clk_i[0]),
        .QUAD0_rxp(xcvr_rxp),
        .QUAD0_rxn(xcvr_rxn),
        .QUAD0_txp(xcvr_txp),
        .QUAD0_txn(xcvr_txn),

        // channel 0
        .INTF0_TX0_ch_txdata(gt_txdata[0]),
        .INTF0_TX0_ch_txrate(8'h00),
        .INTF0_TX0_ch_txheader(gt_txheader[0]),
        .INTF0_TX0_ch_txsequence(7'h00),
        .INTF0_RX0_ch_rxrate(8'h00),
        .INTF0_RX0_ch_rxdata(gt_rxdata[0]),
        .INTF0_RX0_ch_rxdatavalid(gt_rxdatavalid[0]),
        .INTF0_RX0_ch_rxheader(gt_rxheader[0]),
        .INTF0_RX0_ch_rxgearboxslip(gt_rxgearboxslip[0]),
        .INTF0_RX0_ch_rxheadervalid(gt_rxheadervalid[0]),
        .INTF0_RX0_ch_rxstartofseq()
    );

end
else if (GT_CHANNELS == 2) begin : g_gt_2ch

    eth_xcvr_gt_full eth_xcvr_gt_full_inst (
        // common
        .gtpowergood(xcvr_gtpowergood_out),
        .gtwiz_freerun_clk(xcvr_ctrl_clk),
        .INTF0_rst_all_in(xcvr_ctrl_rst),
        .INTF1_rst_all_in(xcvr_ctrl_rst),
        .INTF0_rst_tx_pll_and_datapath_in(1'b0),
        .INTF0_rst_tx_datapath_in(1'b0),
        .INTF0_rst_tx_done_out(gt_reset_tx_done[0]),
        .INTF0_rst_rx_pll_and_datapath_in(1'b0),
        .INTF0_rst_rx_datapath_in(phy_rx_reset_req[0]),
        .INTF0_rst_rx_done_out(gt_reset_rx_done[0]),
        .INTF1_rst_tx_pll_and_datapath_in(1'b0),
        .INTF1_rst_tx_datapath_in(1'b0),
        .INTF1_rst_tx_done_out(gt_reset_tx_done[1]),
        .INTF1_rst_rx_pll_and_datapath_in(1'b0),
        .INTF1_rst_rx_datapath_in(phy_rx_reset_req[1]),
        .INTF1_rst_rx_done_out(gt_reset_rx_done[1]),

        // PLL / serial data
        .QUAD0_GTREFCLK0(xcvr_gtrefclk00_in),
        .INTF0_RX_usrclk(phy_rx_clk_i[0]),
        .INTF0_TX_usrclk(phy_tx_clk_i[0]),
        .INTF1_RX_usrclk(phy_rx_clk_i[1]),
        .INTF1_TX_usrclk(phy_tx_clk_i[1]),
        .QUAD0_rxp(xcvr_rxp),
        .QUAD0_rxn(xcvr_rxn),
        .QUAD0_txp(xcvr_txp),
        .QUAD0_txn(xcvr_txn),

        // channel 0
        .INTF0_TX0_ch_txdata(gt_txdata[0]),
        .INTF0_TX0_ch_txrate(8'h00),
        .INTF0_TX0_ch_txheader(gt_txheader[0]),
        .INTF0_TX0_ch_txsequence(7'h00),
        .INTF0_RX0_ch_rxrate(8'h00),
        .INTF0_RX0_ch_rxdata(gt_rxdata[0]),
        .INTF0_RX0_ch_rxdatavalid(gt_rxdatavalid[0]),
        .INTF0_RX0_ch_rxheader(gt_rxheader[0]),
        .INTF0_RX0_ch_rxgearboxslip(gt_rxgearboxslip[0]),
        .INTF0_RX0_ch_rxheadervalid(gt_rxheadervalid[0]),
        .INTF0_RX0_ch_rxstartofseq(),

        // channel 1
        .INTF1_TX0_ch_txdata(gt_txdata[1]),
        .INTF1_TX0_ch_txrate(8'h00),
        .INTF1_TX0_ch_txheader(gt_txheader[1]),
        .INTF1_TX0_ch_txsequence(7'h00),
        .INTF1_RX0_ch_rxrate(8'h00),
        .INTF1_RX0_ch_rxdata(gt_rxdata[1]),
        .INTF1_RX0_ch_rxdatavalid(gt_rxdatavalid[1]),
        .INTF1_RX0_ch_rxheader(gt_rxheader[1]),
        .INTF1_RX0_ch_rxgearboxslip(gt_rxgearboxslip[1]),
        .INTF1_RX0_ch_rxheadervalid(gt_rxheadervalid[1]),
        .INTF1_RX0_ch_rxstartofseq()
    );

end
else begin : g_gt_4ch

    eth_xcvr_gt_full eth_xcvr_gt_full_inst (
        // common
        .gtpowergood(xcvr_gtpowergood_out),
        .gtwiz_freerun_clk(xcvr_ctrl_clk),
        .INTF0_rst_all_in(xcvr_ctrl_rst),
        .INTF1_rst_all_in(xcvr_ctrl_rst),
        .INTF2_rst_all_in(xcvr_ctrl_rst),
        .INTF3_rst_all_in(xcvr_ctrl_rst),
        .INTF0_rst_tx_pll_and_datapath_in(1'b0),
        .INTF0_rst_tx_datapath_in(1'b0),
        .INTF0_rst_tx_done_out(gt_reset_tx_done[0]),
        .INTF0_rst_rx_pll_and_datapath_in(1'b0),
        .INTF0_rst_rx_datapath_in(phy_rx_reset_req[0]),
        .INTF0_rst_rx_done_out(gt_reset_rx_done[0]),
        .INTF1_rst_tx_pll_and_datapath_in(1'b0),
        .INTF1_rst_tx_datapath_in(1'b0),
        .INTF1_rst_tx_done_out(gt_reset_tx_done[1]),
        .INTF1_rst_rx_pll_and_datapath_in(1'b0),
        .INTF1_rst_rx_datapath_in(phy_rx_reset_req[1]),
        .INTF1_rst_rx_done_out(gt_reset_rx_done[1]),
        .INTF2_rst_tx_pll_and_datapath_in(1'b0),
        .INTF2_rst_tx_datapath_in(1'b0),
        .INTF2_rst_tx_done_out(gt_reset_tx_done[2]),
        .INTF2_rst_rx_pll_and_datapath_in(1'b0),
        .INTF2_rst_rx_datapath_in(phy_rx_reset_req[2]),
        .INTF2_rst_rx_done_out(gt_reset_rx_done[2]),
        .INTF3_rst_tx_pll_and_datapath_in(1'b0),
        .INTF3_rst_tx_datapath_in(1'b0),
        .INTF3_rst_tx_done_out(gt_reset_tx_done[3]),
        .INTF3_rst_rx_pll_and_datapath_in(1'b0),
        .INTF3_rst_rx_datapath_in(phy_rx_reset_req[3]),
        .INTF3_rst_rx_done_out(gt_reset_rx_done[3]),

        // PLL / serial data
        .QUAD0_GTREFCLK0(xcvr_gtrefclk00_in),
        .INTF0_RX_usrclk(phy_rx_clk_i[0]),
        .INTF0_TX_usrclk(phy_tx_clk_i[0]),
        .INTF1_RX_usrclk(phy_rx_clk_i[1]),
        .INTF1_TX_usrclk(phy_tx_clk_i[1]),
        .INTF2_RX_usrclk(phy_rx_clk_i[2]),
        .INTF2_TX_usrclk(phy_tx_clk_i[2]),
        .INTF3_RX_usrclk(phy_rx_clk_i[3]),
        .INTF3_TX_usrclk(phy_tx_clk_i[3]),
        .QUAD0_rxp(xcvr_rxp),
        .QUAD0_rxn(xcvr_rxn),
        .QUAD0_txp(xcvr_txp),
        .QUAD0_txn(xcvr_txn),

        // channel 0
        .INTF0_TX0_ch_txdata(gt_txdata[0]),
        .INTF0_TX0_ch_txrate(8'h00),
        .INTF0_TX0_ch_txheader(gt_txheader[0]),
        .INTF0_TX0_ch_txsequence(7'h00),
        .INTF0_RX0_ch_rxrate(8'h00),
        .INTF0_RX0_ch_rxdata(gt_rxdata[0]),
        .INTF0_RX0_ch_rxdatavalid(gt_rxdatavalid[0]),
        .INTF0_RX0_ch_rxheader(gt_rxheader[0]),
        .INTF0_RX0_ch_rxgearboxslip(gt_rxgearboxslip[0]),
        .INTF0_RX0_ch_rxheadervalid(gt_rxheadervalid[0]),
        .INTF0_RX0_ch_rxstartofseq(),

        // channel 1
        .INTF1_TX0_ch_txdata(gt_txdata[1]),
        .INTF1_TX0_ch_txrate(8'h00),
        .INTF1_TX0_ch_txheader(gt_txheader[1]),
        .INTF1_TX0_ch_txsequence(7'h00),
        .INTF1_RX0_ch_rxrate(8'h00),
        .INTF1_RX0_ch_rxdata(gt_rxdata[1]),
        .INTF1_RX0_ch_rxdatavalid(gt_rxdatavalid[1]),
        .INTF1_RX0_ch_rxheader(gt_rxheader[1]),
        .INTF1_RX0_ch_rxgearboxslip(gt_rxgearboxslip[1]),
        .INTF1_RX0_ch_rxheadervalid(gt_rxheadervalid[1]),
        .INTF1_RX0_ch_rxstartofseq(),

        // channel 2
        .INTF2_TX0_ch_txdata(gt_txdata[2]),
        .INTF2_TX0_ch_txrate(8'h00),
        .INTF2_TX0_ch_txheader(gt_txheader[2]),
        .INTF2_TX0_ch_txsequence(7'h00),
        .INTF2_RX0_ch_rxrate(8'h00),
        .INTF2_RX0_ch_rxdata(gt_rxdata[2]),
        .INTF2_RX0_ch_rxdatavalid(gt_rxdatavalid[2]),
        .INTF2_RX0_ch_rxheader(gt_rxheader[2]),
        .INTF2_RX0_ch_rxgearboxslip(gt_rxgearboxslip[2]),
        .INTF2_RX0_ch_rxheadervalid(gt_rxheadervalid[2]),
        .INTF2_RX0_ch_rxstartofseq(),

        // channel 3
        .INTF3_TX0_ch_txdata(gt_txdata[3]),
        .INTF3_TX0_ch_txrate(8'h00),
        .INTF3_TX0_ch_txheader(gt_txheader[3]),
        .INTF3_TX0_ch_txsequence(7'h00),
        .INTF3_RX0_ch_rxrate(8'h00),
        .INTF3_RX0_ch_rxdata(gt_rxdata[3]),
        .INTF3_RX0_ch_rxdatavalid(gt_rxdatavalid[3]),
        .INTF3_RX0_ch_rxheader(gt_rxheader[3]),
        .INTF3_RX0_ch_rxgearboxslip(gt_rxgearboxslip[3]),
        .INTF3_RX0_ch_rxheadervalid(gt_rxheadervalid[3]),
        .INTF3_RX0_ch_rxstartofseq()
    );

end
endgenerate

endmodule

`resetall