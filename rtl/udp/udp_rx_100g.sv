/****************************************************************************
 * @file    udp_rx_100g.sv
 * @brief   UDP接收, 512bit数据通路: 首部解析/端口过滤/校验和检查/剔除
 *          8字节udp首部. 输入输出均无反压: 输入每个时钟接收一拍,
 *          输出侧延迟线结果直接呈现, 不采样app侧tready, 下游必须在
 *          tvalid有效的那一拍取走数据.
 * @author  zzhi (zzhi4832@gmail.com)
 * @version 1.2
 * @date    2026-11-23
 * 
 * @par :
 * ___________________________________________________________________________
 * |    Date       |  Version    |       Author     |       Description      |
 * |---------------|-------------|------------------|------------------------|
 * |               |   v1.0      |    zzhi          | udp rx                 |
 * |---------------|-------------|------------------|------------------------|
 * |   2026-11-23  |   v1.1      |                  | 1. 输入侧去掉反压,      |
 * |               |             |                  |    udp_rx_axis_tready   |
 * |               |             |                  |    恒为1                |
 * |               |             |                  | 2. 数据打一拍后剔除8字  |
 * |               |             |                  |    节udp首部, 组成不带  |
 * |               |             |                  |    包头的纯载荷流       |
 * |               |             |                  | 3. 纯载荷经延迟线延迟到 |
 * |               |             |                  |    校验和算完, 在帧尾拍 |
 * |               |             |                  |    决定tuser            |
 * |               |             |                  | 4. 延迟线拆出首级, 消除 |
 * |               |             |                  |    i-1 越界索引         |
 * |               |             |                  | 5. 校验和补齐udp首部与  |
 * |               |             |                  |    伪首部, 修复树级联读 |
 * |               |             |                  |    错数组/索引, 校验和  |
 * |               |             |                  |    字段为0视为未计算    |
 * |---------------|-------------|------------------|------------------------|
 * |   2026-11-23  |   v1.2      |                  | 输出侧也去掉反压:       |
 * |               |             |                  |    删除输出FIFO, 延迟线 |
 * |               |             |                  |    输出直接呈现, 不采样 |
 * |               |             |                  |    app侧tready, 下游须  |
 * |               |             |                  |    在tvalid当拍取走数据 |
 * |---------------|-------------|------------------|------------------------|
 * 
 * @copyright Copyright (c) 2026 zzhi
 * ***************************************************************************/

`resetall
`timescale 1ns / 1ps
`default_nettype wire

`include "define.svh"

module udp_rx_100g (
    input  logic [31:0]recv_src_ip_addr,   
    input  logic [31:0]recv_dst_ip_addr,     
                                           
    input  logic [15:0]local_udp_port,  
    input  logic [15:0]dst_udp_port,    
          
	input  logic clk,
    input  logic rst,
	/* udp tx axis interface */		  
    axis_if.rx_slave  udp_rx_axis_if,
	/* tx axis interface to ip */
	axis_if.rx_master app_rx_axis_if  
);

//---------------------------------------------------------------

typedef enum logic[4:0]{
    RECV_DES = 5'b00001,
    RECV_DAT = 5'b00010,
    RECV_SUC = 5'b00100,
    RECV_FAI = 5'b01000,
    RECV_DRP = 5'b10000
}recv_state;

recv_state  recv_state_next,recv_state_reg = RECV_DES;

//----------------------------------------------------------------
// 输入输出均无反压: 输入每拍接收, 输出侧延迟线结果直接呈现,
// 由上层保证平均消费速率, 数据拍不缓存.
//----------------------------------------------------------------
// 无输入反压: ip层每个时钟都可以交来一拍数据
assign udp_rx_axis_if.tready = 1'b1;

//-----------------------------------------------------------------------
// 按字节使能掩码取出一个网络序16bit校验和字, 奇数尾字节高位补0
//-----------------------------------------------------------------------
function automatic logic [15:0] beat_word(
    input logic [511:0] data,
    input logic [63:0]  keep,
    input integer       idx
);
    logic [1:0] mask;
    begin
        mask = keep[2*idx +: 2];
        case (mask)
            2'b11  : beat_word = {data[16*idx +: 8], data[16*idx+8 +: 8]};
            2'b01  : beat_word = {data[16*idx +: 8], 8'h00};
            2'b10  : beat_word = {8'h00, data[16*idx+8 +: 8]};
            default: beat_word = 16'h0000;
        endcase
    end
endfunction

//-----------------------------------------------------------------------

logic [15:0] checksum_header0_next,checksum_header0_reg = 'b0;
logic [15:0] checksum_header1_next,checksum_header1_reg = 'b0;
logic [15:0] checksum_header2_next,checksum_header2_reg = 'b0;

logic [15:0] checksum_payload_next[0:31]; 
logic [15:0] checksum_payload_reg[0:31]; 

logic [15:0] checksum_eth0_reg = 'b0; 
logic [15:0] checksum_eth1_reg = 'b0; 
logic [15:0] checksum_eth2_reg = 'b0; 
logic [15:0] checksum_eth3_reg = 'b0; 
logic [15:0] checksum_eth4_reg = 'b0; 
logic [15:0] checksum_eth5_reg = 'b0; 

logic [15:0]  recv_dst_port,recv_dst_port_reg = 'b0;
logic [15:0]  recv_src_port,recv_src_port_reg = 'b0;
logic [15:0]  recv_length  ,recv_length_reg = 'b0;
logic [15:0]  recv_checksum,recv_checksum_reg = 'b0;

// RECV_SUC期间下一帧的首部拍就可能到达(无反压), 所以SUC与DES一样解析首部
wire header_slot = (recv_state_reg == RECV_DES) || (recv_state_reg == RECV_SUC)
                || (recv_state_reg == RECV_FAI);

logic datagram_match;
logic beat_accepted;

always_comb begin 
    recv_state_next = recv_state_reg;

    checksum_header0_next = checksum_header0_reg;
    checksum_header1_next = checksum_header1_reg;
    checksum_header2_next = checksum_header2_reg; 

    checksum_payload_next = checksum_payload_reg;

    recv_dst_port = recv_dst_port_reg;
    recv_src_port = recv_src_port_reg;
    recv_length = recv_length_reg;
    recv_checksum = recv_checksum_reg;

    datagram_match = 1'b0;
    // 进入数据通路的数据拍: 端口匹配的首部拍 + 本帧的后续载荷拍
    beat_accepted  = 1'b0;

    case (recv_state_reg)
        RECV_DES, RECV_SUC, RECV_FAI : begin 
            if (udp_rx_axis_if.tvalid) begin
                recv_dst_port = {udp_rx_axis_if.tdata[23:16],udp_rx_axis_if.tdata[31:24]};
                recv_src_port = {udp_rx_axis_if.tdata[7:0]  ,udp_rx_axis_if.tdata[15:8]};
                recv_length   = {udp_rx_axis_if.tdata[39:32],udp_rx_axis_if.tdata[47:40]};
                recv_checksum = {udp_rx_axis_if.tdata[55:48],udp_rx_axis_if.tdata[63:56]};
                datagram_match = (recv_dst_port == local_udp_port) && (recv_src_port == dst_udp_port);
                beat_accepted  = datagram_match;
                // 目的/源端口过滤: 不匹配的数据报整帧丢弃,
                // 不写输出FIFO也不参与校验和
                if (!datagram_match) begin
                    recv_state_next = udp_rx_axis_if.tlast ? RECV_DES : RECV_DRP;
                end else begin
                    recv_state_next = udp_rx_axis_if.tlast ? RECV_SUC : RECV_DAT;
                end  
                checksum_header0_next = calc_checksum(recv_src_ip_addr[15:0],recv_src_ip_addr[31:16]);
                checksum_header1_next = calc_checksum(recv_dst_ip_addr[15:0],recv_dst_ip_addr[31:16]);
                checksum_header2_next = calc_checksum(8'h11, recv_length);
                if (datagram_match) begin
                    // 首部拍整拍参与校验和(udp首部4个字 + 首段载荷),
                    // 同时复位本帧的累加器
                    for (integer i = 0; i < 32; i++) begin
                        checksum_payload_next[i] = beat_word(udp_rx_axis_if.tdata, udp_rx_axis_if.tkeep, i);
                    end
                end
            end else begin 
                recv_state_next = RECV_DES;
            end
        end


        RECV_DRP : begin 
            // 丢弃帧的剩余拍: 不写输出FIFO, 不参与校验和
            if(udp_rx_axis_if.tvalid)begin 
                recv_state_next = udp_rx_axis_if.tlast ? RECV_DES : RECV_DRP;
            end else begin 
                recv_state_next = RECV_DRP;
            end
        end

        RECV_DAT : begin 
            if (udp_rx_axis_if.tvalid) begin
                beat_accepted = 1'b1;
                if(udp_rx_axis_if.tlast)begin 
                    for (integer i = 0; i < 32; i++) begin
                        checksum_payload_next[i] 
                            = calc_checksum(checksum_payload_reg[i],
                                beat_word(udp_rx_axis_if.tdata, udp_rx_axis_if.tkeep, i));
                    end
                    recv_state_next = RECV_SUC;
                end 
                else begin 
                    for (integer i = 0; i < 32 ; i++) begin
                        checksum_payload_next[i] 
                            = calc_checksum(checksum_payload_reg[i],
                                beat_word(udp_rx_axis_if.tdata, 64'hffff_ffff_ffff_ffff, i));
                    end
                    recv_state_next = RECV_DAT;
                end
            end
        end

        default: begin 

        end
    endcase
end

//-------------------------------------------------------------------------
// 延迟线对齐:
//   末拍在接口上(T) -> app_reg(T+1) -> 打包器输出(移位拍T+2/残留拍T+3)
//   -> 5级延迟线 -> dly[4](T+7/T+8)
//   校验和: RECV_SUC(T+1) -> stage1..stage6 -> checksum(T+7) -> v0(T+7) -> v1(T+8)
//   帧尾是移位拍时在T+7读v0, 帧尾是残留拍时在T+8读v1, 判决与数据严格对齐
//-------------------------------------------------------------------------
localparam DLY_LENGTH = 5;
axis_if app_reg();
axis_if app();
axis_if app_dly [DLY_LENGTH] ();
logic [15:0] checksum_payload[0:31];
logic [15:0] checksum;

wire [15:0] checksum_final = calc_checksum(checksum_eth5_reg, checksum_payload[30]);

// 校验和判决流水: v0与checksum同拍打入, v1延迟一拍
logic cks_pass_v0 = 1'b0;
logic cks_pass_v1 = 1'b0;
// 校验和字段为0表示发送端未计算校验和(IPv4下合法), 视为通过
logic cks_absent_reg = 1'b0;
logic cks_absent_d1  = 1'b0;
logic cks_absent_d2  = 1'b0;
logic cks_absent_d3  = 1'b0;
logic cks_absent_d4  = 1'b0;

//-------------------------------------------------------------------------
// 首部剔除打包器: 数据先打一拍(app_reg), 首部拍不产生输出, 只把高56字节
// 暂存; 之后每拍把当前拍低8字节接在残留高56字节后面, 组成不带udp首部的
// 纯载荷流; 帧尾残留字节用单独一拍补发(tlast落在真实帧尾上).
//-------------------------------------------------------------------------
typedef enum logic [1:0] {
    PK_HEAD = 2'b01,   // 等待/处理首部拍
    PK_BODY = 2'b10,   // 稳态: 每拍输出一次移位拼接结果
    PK_TAIL = 2'b11    // 补发帧尾残留字节
}pk_state_t;

pk_state_t pk_state_next,pk_state_reg = PK_HEAD;

logic [447:0] res_data_next,res_data_reg = 'b0;
logic [55:0]  res_keep_next,res_keep_reg = 'b0;
logic         res_user_next,res_user_reg = 1'b0;

logic [511:0] app_tdata_next;
logic [63:0]  app_tkeep_next;
logic         app_tlast_next;
logic         app_tuser_next;
logic         app_tvalid_next;
logic         app_isflush_next,app_isflush = 1'b0;
logic         app_dly_isflush [0:DLY_LENGTH-1];

always_comb begin
    // 默认本拍不产生输出
    app_tdata_next   = app.tdata;
    app_tkeep_next   = app.tkeep;
    app_tlast_next   = 1'b0;
    app_tuser_next   = 1'b0;
    app_tvalid_next  = 1'b0;
    app_isflush_next = 1'b0;

    pk_state_next = pk_state_reg;
    res_data_next = res_data_reg;
    res_keep_next = res_keep_reg;
    res_user_next = res_user_reg;

    case (pk_state_reg)
        // 首部拍: 不产生输出, 暂存高56字节
        PK_HEAD : begin
            if (app_reg.tvalid) begin
                res_data_next = app_reg.tdata[511:64];
                res_keep_next = app_reg.tkeep[63:8];
                res_user_next = app_reg.tuser;
                pk_state_next = app_reg.tlast ? PK_TAIL : PK_BODY;
            end
        end

        // 稳态: 低8字节接在前一拍残留的高56字节后面
        PK_BODY : begin
            if (app_reg.tvalid) begin
                app_tdata_next  = {app_reg.tdata[63:0], res_data_reg};
                app_tkeep_next  = {app_reg.tkeep[7:0],  res_keep_reg};
                app_tvalid_next = 1'b1;
                app_isflush_next= 1'b0;
                res_data_next   = app_reg.tdata[511:64];
                res_keep_next   = app_reg.tkeep[63:8];
                res_user_next   = app_reg.tuser;
                if (app_reg.tlast && !(|app_reg.tkeep[63:8])) begin
                    // 本帧在当前拍内结束, tlast落在本拍
                    app_tlast_next = 1'b1;
                    app_tuser_next = app_reg.tuser;
                    pk_state_next  = PK_HEAD;
                end
                else if (app_reg.tlast) begin
                    // 残留字节在下一拍补发, tlast落在残留拍上
                    app_tlast_next = 1'b0;
                    app_tuser_next = 1'b0;
                    pk_state_next  = PK_TAIL;
                end
                else begin
                    app_tlast_next = 1'b0;
                    app_tuser_next = 1'b0;
                    pk_state_next  = PK_BODY;
                end
            end
        end

        // 帧尾残留拍: 只含前一拍的高位字节, keep给出真实帧尾
        PK_TAIL : begin
            app_tdata_next   = {64'b0, res_data_reg};
            app_tkeep_next   = {8'b0,  res_keep_reg};
            app_tlast_next   = 1'b1;
            app_tuser_next   = res_user_reg;
            app_tvalid_next  = |res_keep_reg;
            app_isflush_next = 1'b1;
            if (app_reg.tvalid) begin
                // 下一帧的首部拍同一拍到达, 继续流水
                res_data_next = app_reg.tdata[511:64];
                res_keep_next = app_reg.tkeep[63:8];
                res_user_next = app_reg.tuser;
                pk_state_next = app_reg.tlast ? PK_TAIL : PK_BODY;
            end
            else begin
                pk_state_next = PK_HEAD;
            end
        end

        default: begin
            pk_state_next = PK_HEAD;
        end
    endcase
end

always_ff @(posedge clk)begin 
    if (rst) begin
        recv_state_reg <= RECV_DES;

        checksum_header0_reg <= 'b0;
        checksum_header1_reg <= 'b0;
        checksum_header2_reg <= 'b0;

        checksum_eth0_reg <= 'b0;
        checksum_eth1_reg <= 'b0;
        checksum_eth2_reg <= 'b0;
        checksum_eth3_reg <= 'b0;
        checksum_eth4_reg <= 'b0;
        checksum_eth5_reg <= 'b0; 

        app_reg.tdata <= 'b0;
        app_reg.tkeep <= 'b0;
        app_reg.tlast <= 'b0;
        app_reg.tuser <= 'b0;
        app_reg.tvalid<= 'b0;

        app.tdata <= 'b0;
        app.tkeep <= 'b0;
        app.tlast <= 'b0;
        app.tuser <= 'b0;
        app.tvalid<= 'b0;
        app_isflush <= 1'b0;

        pk_state_reg <= PK_HEAD;
        res_data_reg <= 'b0;
        res_keep_reg <= 'b0;
        res_user_reg <= 1'b0;

        checksum <= 'b0;
        cks_pass_v0 <= 1'b0;
        cks_pass_v1 <= 1'b0;
        cks_absent_reg <= 1'b0;
        cks_absent_d1 <= 1'b0;
        cks_absent_d2 <= 1'b0;
        cks_absent_d3 <= 1'b0;
        cks_absent_d4 <= 1'b0;

        for (integer i = 0; i < 32 ; i++) begin
            checksum_payload_reg[i] <= 'b0;
            checksum_payload[i] <= 'b0;
        end

        recv_dst_port_reg <= 'b0;
        recv_src_port_reg <= 'b0;
        recv_length_reg   <= 'b0;
        recv_checksum_reg <= 'b0;     
    end
    else begin 
        recv_state_reg <= recv_state_next;

        checksum_header0_reg <= checksum_header0_next;
        checksum_header1_reg <= checksum_header1_next;
        checksum_header2_reg <= checksum_header2_next;

        for (integer i = 0; i < 32 ; i++) begin
            checksum_payload_reg[i] <= checksum_payload_next[i];
        end        

        recv_dst_port_reg <= recv_dst_port;
        recv_src_port_reg <= recv_src_port;
        recv_length_reg   <= recv_length;
        recv_checksum_reg <= recv_checksum;   

        // 数据打一拍, 只让端口匹配的数据拍进入数据通路
        app_reg.tdata <= udp_rx_axis_if.tdata;
        app_reg.tkeep <= udp_rx_axis_if.tkeep;
        app_reg.tlast <= udp_rx_axis_if.tlast;
        app_reg.tuser <= udp_rx_axis_if.tuser;
        app_reg.tvalid<= beat_accepted;

        // 首部剔除后的纯载荷
        app.tdata   <= app_tdata_next;
        app.tkeep   <= app_tkeep_next;
        app.tlast   <= app_tlast_next;
        app.tuser   <= app_tuser_next;
        app.tvalid  <= app_tvalid_next;
        app_isflush <= app_isflush_next;

        pk_state_reg <= pk_state_next;
        res_data_reg <= res_data_next;
        res_keep_reg <= res_keep_next;
        res_user_reg <= res_user_next;

        //---------------------------------- stage1 ------------------------------//
        if(recv_state_reg == RECV_SUC || recv_state_reg == RECV_FAI)begin 
            checksum_eth0_reg <= calc_checksum(checksum_header0_reg,checksum_header1_reg);
            checksum_eth1_reg <= checksum_header2_reg;
            for (integer i = 0; i < 16; i++) begin
                checksum_payload[i] <= calc_checksum(checksum_payload_reg[2*i],checksum_payload_reg[2*i+1]);
            end
        end

        //---------------------------------- stage2 ------------------------------//
        checksum_eth2_reg <= calc_checksum(checksum_eth0_reg,checksum_eth1_reg);
        for (integer i = 16; i < 24 ; i++) begin
            checksum_payload[i] <= calc_checksum(checksum_payload[2*(i-16)],checksum_payload[2*(i-16)+1]);
        end

        //---------------------------------- stage3 ------------------------------//
        checksum_eth3_reg <= checksum_eth2_reg;
        for (integer i = 24; i < 28 ; i++) begin
            checksum_payload[i] <= calc_checksum(checksum_payload[2*(i-24)+16],checksum_payload[2*(i-24)+17]);
        end        

        //---------------------------------- stage4 ------------------------------//
        checksum_eth4_reg <= checksum_eth3_reg;
        for (integer i = 28; i < 30 ; i++) begin
            checksum_payload[i] <= calc_checksum(checksum_payload[2*(i-28)+24],checksum_payload[2*(i-28)+25]);
        end 

        //---------------------------------- stage5 ------------------------------//
        checksum_eth5_reg <= checksum_eth4_reg;
        for (integer i = 30; i < 31 ; i++) begin
            checksum_payload[i] <= calc_checksum(checksum_payload[28],checksum_payload[29]);
        end  
        //---------------------------------- stage6 ------------------------------//
        checksum    <= checksum_final;
        cks_pass_v0 <= (checksum_final == 16'hffff) || cks_absent_d4;
        cks_pass_v1 <= cks_pass_v0;

        // 校验和字段为0(未计算)标志, 与校验和流水同拍推进
        if(recv_state_reg == RECV_SUC || recv_state_reg == RECV_FAI)begin 
            cks_absent_reg <= (recv_checksum_reg == 16'h0000);
        end
        cks_absent_d1 <= cks_absent_reg;
        cks_absent_d2 <= cks_absent_d1;
        cks_absent_d3 <= cks_absent_d2;
        cks_absent_d4 <= cks_absent_d3;
    end
end


genvar gi;
generate
    for (gi = 0; gi < DLY_LENGTH ; gi = gi + 1) begin:delay_line
        if (gi == 0) begin : g_first
            // 首级直接采样打包器输出, 避免对 app_dly[-1] 的越界索引
            always @(posedge clk) begin
                if (rst) begin
                    app_dly[0].tdata  <=  0;
                    app_dly[0].tkeep  <=  0;
                    app_dly[0].tlast  <=  0;
                    app_dly[0].tuser  <=  0;
                    app_dly[0].tvalid <=  0;
                    app_dly_isflush[0] <= 0;
                end
                else begin
                    app_dly[0].tdata   <= app.tdata;
                    app_dly[0].tkeep   <= app.tkeep;
                    app_dly[0].tlast   <= app.tlast;
                    app_dly[0].tuser   <= app.tuser;
                    app_dly[0].tvalid  <= app.tvalid;
                    app_dly_isflush[0] <= app_isflush;
                end
            end
        end
        else begin : g_rest
            always @(posedge clk) begin
                if (rst) begin
                    app_dly[gi].tdata  <=  0;
                    app_dly[gi].tkeep  <=  0;
                    app_dly[gi].tlast  <=  0;
                    app_dly[gi].tuser  <=  0;
                    app_dly[gi].tvalid <=  0;
                    app_dly_isflush[gi] <= 0;
                end
                else begin
                    app_dly[gi].tdata   <= app_dly[gi-1].tdata;
                    app_dly[gi].tkeep   <= app_dly[gi-1].tkeep;
                    app_dly[gi].tlast   <= app_dly[gi-1].tlast;
                    app_dly[gi].tuser   <= app_dly[gi-1].tuser;
                    app_dly[gi].tvalid  <= app_dly[gi-1].tvalid;
                    app_dly_isflush[gi] <= app_dly_isflush[gi-1];
                end
            end
        end
    end
endgenerate

// 帧尾是移位拍时判决在v0, 帧尾是残留拍时晚一拍、判决在v1
wire cks_pass_aligned = app_dly_isflush[DLY_LENGTH-1] ? cks_pass_v1 : cks_pass_v0;

// 输出侧无反压: 延迟线结果直接呈现, 不采样app侧tready,
// 下游必须在tvalid有效的那一拍取走数据
assign app_rx_axis_if.tdata  = app_dly[DLY_LENGTH-1].tdata;
assign app_rx_axis_if.tkeep  = app_dly[DLY_LENGTH-1].tkeep;
assign app_rx_axis_if.tlast  = app_dly[DLY_LENGTH-1].tlast;
assign app_rx_axis_if.tvalid = app_dly[DLY_LENGTH-1].tvalid;
// 校验和错误或ip层帧错误在帧尾拍拉高tuser
assign app_rx_axis_if.tuser  = app_dly[DLY_LENGTH-1].tuser
                               | (app_dly[DLY_LENGTH-1].tvalid
                                  && app_dly[DLY_LENGTH-1].tlast
                                  && !cks_pass_aligned);

endmodule

`resetall