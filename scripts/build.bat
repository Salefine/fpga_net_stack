@echo off
setlocal EnableDelayedExpansion

rem ============================================================
rem  build.bat - integrated FPGA build script (all boards)
rem
rem  Single Windows entry point for every example design. Pick a
rem  board from the menu; the Vivado project is created/restored
rem  directly in example\BOARD\fpga by the parameterized Tcl
rem  embedded at the end of this file: the network-stack RTL list
rem  is shared, the part number comes from the board table in the
rem  :board_cfg subroutine below.
rem
rem  Adding a new board:
rem    1. create example\BOARD\fpga and example\BOARD\rtl
rem    2. add board sources (rtl\*.v / *.sv, top module "fpga")
rem       and constraints (example\BOARD\*.xdc, *.tcl)
rem    3. add the board's part number (and transceiver preset, if the
rem       part has no GTY transceivers) to :board_cfg below. Versal
rem       parts (xcvc*) automatically select the Versal flow (CIPS +
rem       gtwiz_versal), where GT_PRESET is the wizard INTF0_PRESET.
rem
rem  Usage:
rem    build.bat                    board menu, then open project (GUI)
rem    build.bat TARGET             board menu, then run with TARGET
rem    build.bat BOARD              run BOARD directly (default target: open)
rem    build.bat BOARD TARGET       run BOARD directly, non-interactive
rem    build.bat list               list boards
rem    build.bat help               show this help
rem
rem  Targets:
rem    fpga    create/restore the Vivado project (Vivado batch mode)
rem    open    open the project in the Vivado GUI (default)
rem    clean   wipe the project folder (everything except the Makefile)
rem    help    show this help
rem
rem  Linux: use the Makefile in example\BOARD\fpga instead.
rem ============================================================

for %%R in ("%~dp0..") do set "REPO_ROOT=%%~fR"

rem ---- Vivado installation ------------------------------------
set "VIVADO_HOME=%VIVADO_2026_1%"
if not defined VIVADO_HOME set "VIVADO_HOME=D:\tools\xilinx2026.1\2026.1\Vivado"
if not exist "%VIVADO_HOME%\bin\vivado.bat" set "VIVADO_HOME=C:\Xilinx\Vivado\2026.1"
set "VIVADO=%VIVADO_HOME%\bin\vivado.bat"

rem ---- discover boards (any example\NAME\fpga directory) ------
set "COUNT=0"
for /d %%D in ("%REPO_ROOT%\example\*") do (
    if exist "%%D\fpga\" (
        set /a COUNT+=1
        set "DEV_!COUNT!=%%~nxD"
    )
)
if %COUNT%==0 (
    echo ERROR: no boards found under "%REPO_ROOT%\example".
    exit /b 1
)

rem ---- parse arguments ----------------------------------------
set "ARG1=%~1"
set "ARG2=%~2"
set "DEVICE="
set "TARGET="

if not defined ARG1 goto :parsed
if /i "%ARG1%"=="list"     goto :list
if /i "%ARG1%"=="help"     goto :help
if /i "%ARG1%"=="-h"       goto :help
if /i "%ARG1%"=="--help"   goto :help
if /i "%ARG1%"=="/?"       goto :help

for /l %%I in (1,1,%COUNT%) do if /i "!DEV_%%I!"=="%ARG1%" set "DEVICE=%ARG1%"
if defined DEVICE (set "TARGET=%ARG2%") else set "TARGET=%ARG1%"
:parsed
if not defined TARGET set "TARGET=open"

if defined DEVICE goto :run

rem ---- interactive board menu ---------------------------------
:menu
echo.
echo ============================================================
echo  Select an FPGA board:
echo ============================================================
for /l %%I in (1,1,%COUNT%) do (
    set "NAME=!DEV_%%I!"
    call :check_impl "!NAME!"
    if "!IMPL!"=="1" (set "STAT=") else set "STAT=    [not implemented yet]"
    echo    [%%I] !NAME!!STAT!
)
echo ------------------------------------------------------------

:ask
set "CHOICE="
set /p "CHOICE=Select board [1-%COUNT%] or name (q=quit): "
if not defined CHOICE goto :cancelled
if /i "%CHOICE%"=="q" goto :cancelled

set "DEVICE="
for /l %%I in (1,1,%COUNT%) do if /i "%CHOICE%"=="%%I" set "DEVICE=!DEV_%%I!"
if not defined DEVICE (
    for /l %%I in (1,1,%COUNT%) do if /i "!DEV_%%I!"=="%CHOICE%" set "DEVICE=!DEV_%%I!"
)
if not defined DEVICE (
    echo Invalid choice: %CHOICE%
    echo.
    goto :ask
)

rem ---- run the selected board ---------------------------------
:run
call :board_cfg "%DEVICE%"
if not defined PART goto :no_part
call :check_impl "%DEVICE%"
if "%IMPL%"=="0" goto :not_implemented

set "PROJ_DIR=%REPO_ROOT%\example\%DEVICE%\fpga"
echo.
echo ============================================================
echo  [%DEVICE%] part %PART%  target %TARGET%
echo  %PROJ_DIR%
echo ============================================================

if /i "%TARGET%"=="fpga"    goto :create
if /i "%TARGET%"=="create"  goto :create
if /i "%TARGET%"=="open"    goto :open
if /i "%TARGET%"=="gui"     goto :open
if /i "%TARGET%"=="clean"   goto :clean
if /i "%TARGET%"=="clear"   goto :clean
goto :help

rem ---- create/restore the project ------------------------------
:create
if not exist "%VIVADO%" (
    echo ERROR: Vivado 2024.2 was not found at "%VIVADO%".
    echo Set VIVADO_2024_2 to the Vivado 2024.2 installation directory.
    exit /b 1
)
rem Extract the embedded Tcl (everything after the marker line)
set "TCL_FILE=%TEMP%\fpga_build_%DEVICE%_%RANDOM%.tcl"
set "SKIP=0"
for /f "delims=:" %%N in ('findstr /n /c:"#__TCL__" "%~f0"') do set /a SKIP=%%N
if "%SKIP%"=="0" (
    echo ERROR: embedded Tcl marker not found.
    exit /b 1
)
more +%SKIP% "%~f0" > "%TCL_FILE%"
if defined GT_QUAD (
    call "%VIVADO%" -mode batch -source "%TCL_FILE%" -tclargs "%PROJ_DIR%" "%PART%" "%GT_PRESET%" "%GT_QUAD%"
) else (
    call "%VIVADO%" -mode batch -source "%TCL_FILE%" -tclargs "%PROJ_DIR%" "%PART%" "%GT_PRESET%"
)
set "EXIT_CODE=%ERRORLEVEL%"
del /f /q "%TCL_FILE%" >nul 2>&1
if not "%EXIT_CODE%"=="0" (
    echo ERROR: Vivado project restore failed with exit code %EXIT_CODE%.
    exit /b %EXIT_CODE%
)
echo Project restored: %PROJ_DIR%\fpga.xpr
exit /b 0

rem ---- open the project in the GUI ------------------------------
:open
if not exist "%VIVADO%" (
    echo ERROR: Vivado 2024.2 was not found at "%VIVADO%".
    echo Set VIVADO_2024_2 to the Vivado 2024.2 installation directory.
    exit /b 1
)
if not exist "%PROJ_DIR%\fpga.xpr" (
    echo fpga.xpr not found - creating project first...
    call :create || exit /b 1
)
rem This console stays open (and shows Vivado messages) until the
rem GUI is closed.
call "%VIVADO%" "%PROJ_DIR%\fpga.xpr"
exit /b %ERRORLEVEL%

rem ---- wipe the project folder (keep only the Makefile) ----------
:clean
echo Cleaning %PROJ_DIR% - everything except the Makefile
for /f "delims=" %%H in ('dir /a /b "%PROJ_DIR%" 2^>nul') do (
    if not "%%H"=="Makefile" (
        if exist "%PROJ_DIR%\%%H\" (
            echo Removing directory %%H
            rd /s /q "%PROJ_DIR%\%%H"
        ) else (
            echo Removing %%H
            del /f /q /a "%PROJ_DIR%\%%H"
        )
    )
)
echo Done.
exit /b 0

rem ---- list ------------------------------------------------------
:list
echo.
echo Available FPGA boards under %REPO_ROOT%\example:
for /l %%I in (1,1,%COUNT%) do (
    set "NAME=!DEV_%%I!"
    call :check_impl "!NAME!"
    if "!IMPL!"=="1" (set "STAT=") else set "STAT=  [not implemented yet]"
    echo   !NAME!!STAT!
)
echo.
echo Use: build.bat BOARD [fpga^|open^|clean]
exit /b 0

rem ---- per-board configuration ----------------------------------
:board_cfg
rem Sets PART (Vivado part number, required), GT_PRESET (gtwizard
rem 10GBASE-R preset, must match the transceiver type of the part;
rem the gtwiz_versal INTF0_PRESET on Versal) and GT_QUAD (xxv_ethernet
rem CONFIG.GT_GROUP_SELECT, empty = IP default, unused on Versal).
rem The embedded Tcl switches to the Versal flow for "xcvc*" parts.
rem Keep the names here identical to the example\BOARD folder names.
set "PART="
set "GT_PRESET=GTY-10GBASE-R"
set "GT_QUAD="
if /i "%~1"=="xcvu5p" (
    set "PART=xcvu5p-flvb2104-2-i"
    set "GT_QUAD=Quad_X1Y5"
)
rem Alveo U200 (Virtex UltraScale+ VU9P): set GT_QUAD to the quad
rem wired to your QSFP/SFP cage
if /i "%~1"=="Alveo_U200" (
    set "PART=xcu200-fsgd2104-2-e"
)
rem VCU108 (Virtex UltraScale VU095)
if /i "%~1"=="vcu108" (
    set "PART=xcvu095-ffva2104-2-e"
)
rem VCU118 (Virtex UltraScale+ VU9P)
if /i "%~1"=="vcu118" (
    set "PART=xcvu9p-flga2104-2L-e"
)
rem ZCU106 (Zynq UltraScale+ MPSoC ZU7EV) has GTH transceivers only
if /i "%~1"=="zcu106" (
    set "PART=xczu7ev-ffvc1156-2-e"
    set "GT_PRESET=GTH-10GBASE-R"
)
rem VCK190 (Versal AI Core XCVC1902, Vivado 2024.2+): Versal flow - the
rem Tcl creates CIPS (JTAG boot) plus gtwiz_versal with the 10G Ethernet
rem preset; the SFP+ cage uses lane 2 of quad X1Y0 (see board rtl)
if /i "%~1"=="vck190" (
    set "PART=xcvc1902-vsva2197-2MP-e-S"
    set "GT_PRESET=GTY-Ethernet_10G"
)
goto :eof

rem ---- is the board implemented? --------------------------------
:check_impl
rem A board is implemented when its board files exist and are
rem non-empty: example\BOARD\fpga.xdc plus at least one non-empty
rem example\BOARD\rtl\*.v or *.sv file.
set "IMPL=1"
set "B_DIR=%REPO_ROOT%\example\%~1"
if not exist "%B_DIR%\fpga.xdc" set "IMPL=0" & goto :eof
for %%A in ("%B_DIR%\fpga.xdc") do if %%~zA EQU 0 set "IMPL=0"
if "%IMPL%"=="0" goto :eof
set "B_RTL=0"
for %%A in ("%B_DIR%\rtl\*.v" "%B_DIR%\rtl\*.sv") do if %%~zA GTR 0 set "B_RTL=1"
if "%B_RTL%"=="0" set "IMPL=0"
goto :eof

:no_part
echo.
echo ERROR: no part number configured for "%DEVICE%".
echo        Add it to :board_cfg inside scripts\build.bat.
exit /b 1

:not_implemented
echo.
echo ERROR: "%DEVICE%" is not implemented yet.
echo        Fill in the board files and try again:
echo          %REPO_ROOT%\example\%DEVICE%\fpga.xdc
echo          %REPO_ROOT%\example\%DEVICE%\rtl\fpga.sv
echo        You can start from a copy of example\xcvu5p.
exit /b 1

:cancelled
echo Cancelled.
exit /b 1

rem ---- help ------------------------------------------------------
:help
echo Usage: build.bat [board] [target]  ^|  list  ^|  help
echo.
echo   build.bat                    show board menu, then open project (GUI)
echo   build.bat ^<target^>           show board menu, then run with target
echo   build.bat ^<board^>           run board directly (default target: open)
echo   build.bat ^<board^> ^<target^>  run board directly, non-interactive
echo   build.bat list               list available boards
echo   build.bat help               show this help
echo.
echo Targets:
echo   fpga    create/restore the Vivado project (Vivado batch mode)
echo   open    open the project in the Vivado GUI (default)
echo   clean   wipe the project folder (everything except the Makefile)
echo   help    show this help
echo.
echo Boards currently available:
for /l %%I in (1,1,%COUNT%) do echo   !DEV_%%I!
echo.
echo Linux: use the Makefile in example^<board^>\fpga instead.
exit /b 0

#__TCL__
# Parameterized project restore script for example/BOARD/fpga, based on
# the recorded xcvu5p GUI session. The board part number, the transceiver
# wizard preset (GTY-10GBASE-R / GTH-10GBASE-R) and optionally the
# xxv_ethernet GT quad come from the command line.

if {$argc < 2} {
    error "Usage: vivado -mode batch -source <script> -tclargs <project-dir> <part> \[gt-preset\] \[gt-quad\]"
}

set project_dir [file normalize [lindex $argv 0]]
set part        [lindex $argv 1]
set gt_preset   "GTY-10GBASE-R"
if {$argc >= 3} { set gt_preset [lindex $argv 2] }
set gt_quad     ""
if {$argc >= 4} { set gt_quad [lindex $argv 3] }
set repo_root   [file normalize [file join $project_dir .. .. ..]]

# Deterministic rebuild: wipe the project folder, keeping only the
# Makefile - everything else in there is a build artifact.
set wipe_list [concat \
    [glob -nocomplain -directory $project_dir *] \
    [glob -nocomplain -directory $project_dir .*]]
foreach item $wipe_list {
    set tail [file tail $item]
    if {$tail eq "Makefile" || $tail eq "." || $tail eq ".."} continue
    file delete -force $item
}

create_project fpga $project_dir -part $part -force

# Family selection: Versal parts ("xcvc*" etc.) use the Versal flow -
# CIPS plus the gtwiz_versal wizard - instead of gtwizard_ultrascale.
# On Versal gt_preset is the wizard INTF0_PRESET and gt_quad is unused.
set ip_family "ultrascale"
if {[string match -nocase xcvc* $part] || [string match -nocase xcvp* $part] || [string match -nocase xcvm* $part]} {
    set ip_family "versal"
}

# ---- Network stack RTL (repo root rtl/) ------------------------------------
set rtl_files [list]
foreach f {
    rtl/phy/lfsr.v
    rtl/mac/axis_adapter.v
    rtl/icmp/icmp_tx.v
    rtl/icmp/icmp_layer.v
    rtl/udp_stack_top.v
    rtl/fpga_udp_100g.sv
    rtl/define.svh
    rtl/phy/eth_phy_10g_tx_if.v
    rtl/phy/sync_reset.v
    rtl/mac/mac_ctrl_tx.v
    rtl/phy/eth_phy_10g_tx.v
    rtl/phy/eth_phy_10g_rx.v
    rtl/mac/axis_xgmii_rx_64.v
    rtl/mac/mac_ctrl_rx.v
    rtl/icmp/icmp_rx.v
    rtl/arp/arp_cache.v
    rtl/mac/eth_mac_10g.v
    rtl/send_axis.v
    rtl/mac/axis_async_fifo_adapter.v
    rtl/arp/arp_layer.v
    rtl/ip/ip_tx.v
    rtl/ip/ip_layer.v
    rtl/ip/ip_layer_100g.sv
    rtl/ip/ip_rx_100g.sv
    rtl/ip/ip_tx_100g.sv
    rtl/phy/xgmii_baser_dec_64.v
    rtl/ip/ip_rx.v
    rtl/arbiter.v
    rtl/mac/axis_xgmii_tx_32.v
    rtl/mac/mac_pause_ctrl_tx.v
    rtl/mac/eth_mac_10g_fifo.v
    rtl/mac/mac_pause_ctrl_rx.v
    rtl/mac/axis_async_fifo.v
    rtl/udp/udp_tx.v
    rtl/udp/udp_layer.v
    rtl/udp/udp_rx.v
    rtl/udp/udp_layer_100g.sv
    rtl/udp/udp_rx_100g.sv
    rtl/udp/udp_tx_100g.sv
    rtl/mac/ptp_clock_cdc.v
    rtl/phy/eth_phy_10g_rx_frame_sync.v
    rtl/mac/axis_xgmii_rx_32.v
    rtl/priority_encoder.v
    rtl/phy/eth_phy_10g_rx_watchdog.v
    rtl/eth_arb_mux_v1.v
    rtl/eth_axis/eth_axis_layer.v
    rtl/eth_axis/eth_axis_tx_v1.v
    rtl/phy/eth_phy_10g.v
    rtl/phy/eth_phy_10g_rx_if.v
    rtl/phy/eth_phy_10g_rx_ber_mon.v
    rtl/phy/xgmii_baser_enc_64.v
    rtl/eth_axis/eth_axis_rx_v1.v
    rtl/mac/axis_xgmii_tx_64.v
    rtl/tcp/tcp_tx.v
    rtl/tcp/tcp_layer.v
    rtl/tcp/tcp_rx.v
    rtl/tcp_stack_top.v
    rtl/tcp/tcp_ctrl.v
} {
    lappend rtl_files [file join $repo_root $f]
}
add_files -norecurse $rtl_files

# define.svh holds the axis_if/axi_full_if/axi_lite_if interface definitions
# used by fpga_udp_100g and the board level fpga.sv
set_property include_dirs [list [file join $repo_root rtl]] [current_fileset]

update_compile_order -fileset sources_1

# ---- Board-level RTL (example/BOARD/rtl/) -----------------------------------
set board_dir [file normalize [file join $project_dir .. rtl]]
set board_files [glob -nocomplain -directory $board_dir *.v *.sv]
if {[llength $board_files] > 0} {
    add_files -norecurse $board_files
}
update_compile_order -fileset sources_1
set_property top fpga [current_fileset]
update_compile_order -fileset sources_1

if {$ip_family eq "versal"} {
    # ---- Versal CIPS: PS/PMC and boot configuration -----------------------------
    # cips_ctl is instantiated unconnected in the board fpga.sv; it carries the
    # Versal boot/device configuration required by the Versal flow.
    create_ip -name versal_cips -vendor xilinx.com -library ip -module_name cips_ctl
    set_property -dict [list \
      CONFIG.BOOT_MODE {JTAG Boot} \
      CONFIG.DEBUG_MODE {JTAG} \
      CONFIG.DESIGN_MODE {0} \
      CONFIG.DEVICE_INTEGRITY_MODE {Sysmon temperature voltage and external IO monitoring} \
      CONFIG.PS_BOARD_INTERFACE {Custom} \
    ] [get_ips cips_ctl]
    # Generate the CIPS block design up front so the restored project is
    # synthesis-ready (generation on demand would also work at synth time).
    generate_target all [get_files cips_ctl.xci]
    update_compile_order -fileset sources_1

    # ---- Versal GT wizard full: quad and channel in a single IP -----------------
    # Preset comes from the board table (GTY-Ethernet_10G for the VCK190 SFP+
    # cage); lane 2 of quad 0 is enabled, master clocks on RX2/TX2, and the
    # 156.25 MHz reference clock is set through INTF0_GT_SETTINGS.
    create_ip -name gtwiz_versal -vendor xilinx.com -library ip -module_name eth_xcvr_gt_full
    set_property -dict [list \
      CONFIG.INTF0_GT_SETTINGS {LR0_SETTINGS {RX_REFCLK_FREQUENCY 156.25 TX_REFCLK_FREQUENCY 156.25}} \
      CONFIG.INTF0_NO_OF_LANES {1} \
      CONFIG.INTF0_PRESET $gt_preset \
      CONFIG.LOCATE_BUFG {CORE} \
      CONFIG.QUAD0_PROT0_LANES {1} \
      CONFIG.QUAD0_PROT0_RX0_EN {false} \
      CONFIG.QUAD0_PROT0_RX1_EN {false} \
      CONFIG.QUAD0_PROT0_RX3_EN {false} \
      CONFIG.QUAD0_PROT0_RXMSTCLK {RX2} \
      CONFIG.QUAD0_PROT0_TX0_EN {false} \
      CONFIG.QUAD0_PROT0_TX1_EN {false} \
      CONFIG.QUAD0_PROT0_TX3_EN {false} \
      CONFIG.QUAD0_PROT0_TXMSTCLK {TX2} \
    ] [get_ips eth_xcvr_gt_full]
    generate_target all [get_files eth_xcvr_gt_full.xci]
    set_property GENERATE_SYNTH_CHECKPOINT 0 [get_files eth_xcvr_gt_full.xci]
    update_compile_order -fileset sources_1
} else {
    # ---- GT transceiver wizard: full (channel 0 + common) -----------------------
    # Preset comes from the board table (GTY-10GBASE-R for UltraScale+ GTY parts,
    # GTH-10GBASE-R for GTH-only parts such as ZU7EV); qpll0lock_out is
    # additionally enabled because eth_xcvr_phy_wrapper connects it.
    create_ip -name gtwizard_ultrascale -vendor xilinx.com -library ip -module_name eth_xcvr_gt_full
    set_property CONFIG.preset $gt_preset [get_ips eth_xcvr_gt_full]
    set_property -dict [list \
        CONFIG.FREERUN_FREQUENCY {125} \
        CONFIG.LOCATE_RX_USER_CLOCKING {CORE} \
        CONFIG.LOCATE_TX_USER_CLOCKING {CORE} \
        CONFIG.RX_USER_DATA_WIDTH {64} \
        CONFIG.TX_USER_DATA_WIDTH {64} \
        CONFIG.ENABLE_OPTIONAL_PORTS {qpll0lock_out} \
    ] [get_ips eth_xcvr_gt_full]
    generate_target all [get_files eth_xcvr_gt_full.xci]
    # Inline synthesis for the wizard (OOC checkpoint breaks top-level elaboration)
    set_property GENERATE_SYNTH_CHECKPOINT 0 [get_files eth_xcvr_gt_full.xci]
    update_compile_order -fileset sources_1

    # ---- GT transceiver wizard: channel only ------------------------------------
    create_ip -name gtwizard_ultrascale -vendor xilinx.com -library ip -module_name eth_xcvr_gt_channel
    set_property CONFIG.preset $gt_preset [get_ips eth_xcvr_gt_channel]
    set_property -dict [list \
        CONFIG.FREERUN_FREQUENCY {125} \
        CONFIG.LOCATE_COMMON {EXAMPLE_DESIGN} \
        CONFIG.LOCATE_RX_USER_CLOCKING {CORE} \
        CONFIG.LOCATE_TX_USER_CLOCKING {CORE} \
        CONFIG.RX_USER_DATA_WIDTH {64} \
        CONFIG.TX_USER_DATA_WIDTH {64} \
    ] [get_ips eth_xcvr_gt_channel]
    generate_target all [get_files eth_xcvr_gt_channel.xci]
    set_property GENERATE_SYNTH_CHECKPOINT 0 [get_files eth_xcvr_gt_channel.xci]
    update_compile_order -fileset sources_1
}

#-------------------------VIO IP------------------------------------------------------
# The legacy "vio" IP name is not accessible for Versal parts - use the
# canonical "axis_vio" core name there (same IP, same parameters).
set vio_ip_name "vio"
if {$ip_family eq "versal"} { set vio_ip_name "axis_vio" }
create_ip -name $vio_ip_name -vendor xilinx.com -library ip -module_name vio_ip_cfg
set_property -dict [list \
  CONFIG.C_NUM_PROBE_IN {2} \
  CONFIG.C_NUM_PROBE_OUT {10} \
  CONFIG.C_PROBE_OUT0_INIT_VAL {0xc0a80223} \
  CONFIG.C_PROBE_OUT0_WIDTH {32} \
  CONFIG.C_PROBE_OUT1_INIT_VAL {0xc0a8020a} \
  CONFIG.C_PROBE_OUT1_WIDTH {32} \
  CONFIG.C_PROBE_OUT2_INIT_VAL {0x5000} \
  CONFIG.C_PROBE_OUT2_WIDTH {16} \
  CONFIG.C_PROBE_OUT3_INIT_VAL {0x5001} \
  CONFIG.C_PROBE_OUT3_WIDTH {16} \
  CONFIG.C_PROBE_OUT4_INIT_VAL {0x000a3504ec02} \
  CONFIG.C_PROBE_OUT4_WIDTH {48} \
  CONFIG.C_PROBE_OUT6_INIT_VAL {0xc0a80201} \
  CONFIG.C_PROBE_OUT6_WIDTH {32} \
  CONFIG.C_PROBE_OUT7_INIT_VAL {0xffffff00} \
  CONFIG.C_PROBE_OUT7_WIDTH {32} \
  CONFIG.C_PROBE_OUT8_INIT_VAL {0x80} \
  CONFIG.C_PROBE_OUT8_WIDTH {32} \
] [get_ips vio_ip_cfg]
generate_target all [get_files vio_ip_cfg.xci]
set_property GENERATE_SYNTH_CHECKPOINT 0 [get_files vio_ip_cfg.xci]
update_compile_order -fileset sources_1

# ---- Constraint fileset (example/BOARD/) ------------------------------------
# fpga.xdc is the top-level XDC; the three timing-constraint scripts apply
# CDC constraints to sync_reset / axis_async_fifo / eth_mac_*_fifo instances
# (same fileset contents as the original recorded project).
set example_dir [file normalize [file join $project_dir ..]]
set constr_files [glob -nocomplain -directory $example_dir *.xdc *.tcl]
if {[llength $constr_files] > 0} {
    add_files -fileset constrs_1 -norecurse $constr_files
}
set xdc_file [get_files -quiet fpga.xdc -of_objects [get_filesets constrs_1]]
if {$xdc_file ne ""} {
    set_property target_constrs_file $xdc_file [get_filesets constrs_1]
}

# ---- Simulation fileset ------------------------------------------------------
set_property SOURCE_SET sources_1 [get_filesets sim_1]
set tb_dir [file join $repo_root tb]
add_files -fileset sim_1 -norecurse [list \
    [file join $tb_dir tb_fpga_udp_100g.sv] \
    [file join $tb_dir tb_icmp_reply.sv] \
    [file join $tb_dir tb_udp_stack_top.sv] \
    [file join $tb_dir tb_eth_axis_tx.sv] \
    [file join $tb_dir tb_arp_v1.sv] \
    [file join $tb_dir tb_axis_arb_mux.sv] \
    [file join $tb_dir tb_axis_arbiter.sv] \
    [file join $tb_dir tb_eth_axis_rx.sv]]
update_compile_order -fileset sim_1
set_property top tb_udp_stack_top [get_filesets sim_1]
set_property top_lib xil_defaultlib [get_filesets sim_1]
update_compile_order -fileset sim_1

puts "Project restored: [file join $project_dir fpga.xpr]"
puts "PART: [get_property PART [current_project]]"
puts "TOP : [get_property top [get_filesets sources_1]]"
puts "SIM TOP: [get_property top [get_filesets sim_1]]"
puts "CONSTRS: [llength [get_files -of_objects [get_filesets constrs_1]]] files in constrs_1"
