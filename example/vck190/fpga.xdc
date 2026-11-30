#----------------------constraints for VCK190------------------
#
#
#

###################################################################################
# General configuration for VCK190
###################################################################################

set_property -dict {LOC AE42 IOSTANDARD DIFF_SSTL12} [get_ports clk_200mhz_p]
set_property -dict {LOC AF43 IOSTANDARD DIFF_SSTL12} [get_ports clk_200mhz_n]
create_clock -period 5.000 -name clk_200mhz_p [get_ports clk_200mhz_p]

set_property -dict {LOC L39} [get_ports gt_refclk_p]
set_property -dict {LOC L40} [get_ports gt_refclk_n]
create_clock -period 6.400 -name gt_refclk_p [get_ports gt_refclk_p]

set_property -dict {LOC G21 IOSTANDARD LVCMOS33} [get_ports sfp_disable]



set_property LOC GTY_QUAD_X0Y5 [get_cells sfp_phy_inst/g_gt_1ch.eth_xcvr_gt_full_inst/inst/intf_quad_map_inst/quad_top_inst/gt_quad_base_0_inst/inst/quad_inst]
