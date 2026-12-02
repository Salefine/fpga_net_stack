/****************************************************************************
 * @file    udp_rx_100g.sv
 * @brief   UDP接收, 512bit数据通路: 首部解析/端口过滤/校验和检查/剔除
 *          8字节udp首部. 输入输出均支持AXI反压:
 *            输出: 弹性FIFO(256) + 输出寄存器, 下游tready只驱动FIFO的rd_en
 *            输入: udp_rx_axis_tready = ~in_stall & reg0_ready
 *                  in_stall  = 输出FIFO占用 >= 256-16 (留出在途拍余量)
 *                  reg0_ready= reg0空 或 打包器本拍可消费(非PK_TAIL)
 *          反压只掐输入、不冻结流水, 数据与校验和判决的相对时序不变.
 * @author  zzhi (zzhi4832@gmail.com)
 * @version 1.3
 * @date    2026-12-02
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
 * |   2026-12-02  |   v1.3      |                  | 1. 输出加弹性FIFO+输出寄存器, 恢复输出反压 |
 * |               |             |                  | 2. 新增输入侧反压      |
 * |               |             |                  |    tready=~in_stall & |
 * |               |             |                  |    reg0_ready          |
 * |               |             |                  | 3. reg0加valid/ready握手,|
 * |               |             |                  |    不再重复消费    |
 * |               |             |                  | 4. PK_BODY每拍更新残留,|
 * |               |             |                  |    PK_TAIL读残留寄存器|
 * |               |             |                  | 5. 被过滤帧不再进打包器|
 * |---------------|-------------|------------------|------------------------|
 * 
 * @copyright Copyright (c) 2026 zzhi
 * ***************************************************************************/

`resetall
`timescale 1ns / 1ps
`default_nettype wire

`include "define.svh"

module udp_rx_100g (
    input  wire  [31:0]recv_src_ip_addr,   
    input  wire  [31:0]recv_dst_ip_addr,     
                                           
    input  wire  [15:0]local_udp_port,  
    input  wire  [15:0]dst_udp_port,    
          
	input  wire  clk,
    input  wire  rst,
    /* udp datagrams from the ip layer (standard axi4-stream) */
    input  wire  [511:0] udp_rx_axis_tdata,
    input  wire  [63:0] udp_rx_axis_tkeep,
    input  wire        udp_rx_axis_tvalid,
    input  wire        udp_rx_axis_tlast,
    input  wire        udp_rx_axis_tuser,
    output wire        udp_rx_axis_tready,

    /* udp payload to the application (standard axi4-stream) */
    output wire  [511:0] app_rx_axis_tdata,
    output wire  [63:0] app_rx_axis_tkeep,
    output wire        app_rx_axis_tvalid,
    output wire        app_rx_axis_tlast,
    output wire        app_rx_axis_tuser,
    input  wire        app_rx_axis_tready
);

typedef enum logic[4:0]{
    RECV_DES = 5'b00001,
    RECV_DAT = 5'b00010,
    RECV_SUC = 5'b00100,
    RECV_FAI = 5'b01000,
    RECV_DRP = 5'b10000
}recv_state;

recv_state  recv_state_next,recv_state_reg = RECV_DES;

// 新增: 本拍属于端口匹配的数据报, 可以进入打包器
logic datapath_accept;

logic [15:0] checksum_payload_reg[0:31] = '{default: 'b0};
logic [15:0] checksum_payload[0:31] = '{default: 'b0};
logic [15:0] checksum_temp_load[0:31] = '{default: 'b0};
logic [15:0] checksum_header0_next,checksum_header0_reg = 'b0;
logic [15:0] checksum_header1_next,checksum_header1_reg = 'b0;
logic [15:0] checksum_header2_next,checksum_header2_reg = 'b0;

logic [15:0] checksum_eth0_reg = 'b0; 
logic [15:0] checksum_eth1_reg = 'b0; 
logic [15:0] checksum_eth2_reg = 'b0; 
logic [15:0] checksum_eth3_reg = 'b0; 
logic [15:0] checksum_eth4_reg = 'b0; 
logic [15:0] checksum_eth5_reg = 'b0; 
logic [15:0] checksum_final = 'b0;

logic [15:0]  recv_dst_port,recv_dst_port_reg = 'b0;
logic [15:0]  recv_src_port,recv_src_port_reg = 'b0;
logic [15:0]  recv_length  ,recv_length_reg = 'b0;
logic [15:0]  recv_checksum,recv_checksum_reg = 'b0;

// internal pipeline registers (plain signals, no interface)
logic [511:0] app_rx_axis_reg0_tdata;
logic [63:0]  app_rx_axis_reg0_tkeep;
logic         app_rx_axis_reg0_tvalid;
logic         app_rx_axis_reg0_tlast;
logic         app_rx_axis_reg0_tuser;
logic         app_rx_axis_reg0_tready;
logic [511:0] app_rx_axis_reg1_tdata;
logic [63:0]  app_rx_axis_reg1_tkeep;
logic         app_rx_axis_reg1_tvalid;
logic         app_rx_axis_reg1_tlast;
logic         app_rx_axis_reg1_tuser;
logic         app_rx_axis_reg1_tready;

//-------------------------------------------------------------------------
// 1. 
//  接收UDP数据包并且计算校验和, 端口过滤, 只接收目的端口为local_udp_port的包, 
//  其他包直接丢弃
//-------------------------------------------------------------------------

always_comb begin 
    recv_state_next = recv_state_reg;
    
    recv_dst_port = recv_dst_port_reg;
    recv_src_port = recv_src_port_reg;
    recv_length = recv_length_reg;
    recv_checksum = recv_checksum_reg;
    
    case (recv_state_reg)
        RECV_DES ,RECV_SUC ,RECV_FAI : begin 
            if (udp_rx_axis_tvalid & udp_rx_axis_tready) begin
                recv_dst_port = {udp_rx_axis_tdata[23:16],udp_rx_axis_tdata[31:24]};
                recv_src_port = {udp_rx_axis_tdata[7:0]  ,udp_rx_axis_tdata[15:8]};
                recv_length   = {udp_rx_axis_tdata[39:32],udp_rx_axis_tdata[47:40]};
                recv_checksum = {udp_rx_axis_tdata[55:48],udp_rx_axis_tdata[63:56]};  
                // destination-port filter: datagrams not addressed to the
                // local port are drained without entering the datapath
                // (nothing is written to the output FIFO)
                if (recv_dst_port != local_udp_port || (dst_udp_port != recv_src_port)) begin
                    recv_state_next = udp_rx_axis_tlast ? RECV_DES : RECV_DRP;
                end else begin
                    recv_state_next = udp_rx_axis_tlast ? RECV_SUC : RECV_DAT;
                end

                checksum_header0_next = calc_checksum(recv_src_ip_addr[15:0],recv_src_ip_addr[31:16]);
                checksum_header1_next = calc_checksum(recv_dst_ip_addr[15:0],recv_dst_ip_addr[31:16]);
                checksum_header2_next = calc_checksum(8'h11, recv_length);
                
            end else begin 
                recv_state_next = RECV_DES;
            end
        end

        RECV_DRP : begin 
            // drain the remaining beats of a datagram addressed to another
            // port; no FIFO writes, so no almost-full gating is needed
            if(udp_rx_axis_tready & udp_rx_axis_tvalid)begin 
                recv_state_next = udp_rx_axis_tlast ? RECV_DES : RECV_DRP;
            end else begin 
                recv_state_next = RECV_DRP;
            end
        end
        
        RECV_DAT : begin 
            if (udp_rx_axis_tvalid & udp_rx_axis_tready & udp_rx_axis_tlast) begin 
                if (udp_rx_axis_tuser) begin
                    recv_state_next = RECV_FAI;
                end else begin 
                    recv_state_next = RECV_SUC;
                end
            end
        end
        
        default: begin 
            recv_state_next = RECV_DES;
        end
    endcase    
end

always_ff @(posedge clk or posedge rst) begin 
    if (rst) begin 
        recv_state_reg <= RECV_DES;
        for (int i = 0; i < 32; i++) begin
            checksum_payload_reg[i] <= 'b0;
            checksum_temp_load[i] <= 'b0;
        end
        checksum_header0_reg <= 'b0;
        checksum_header1_reg <= 'b0;
        checksum_header2_reg <= 'b0;

        checksum_eth0_reg <= 'b0;
        checksum_eth1_reg <= 'b0;
        checksum_eth2_reg <= 'b0;
        checksum_eth3_reg <= 'b0;
        checksum_eth4_reg <= 'b0;
        checksum_eth5_reg <= 'b0; 

        checksum_final <= 'b0;

        recv_dst_port_reg <= 'b0;
        recv_src_port_reg <= 'b0;
        recv_length_reg   <= 'b0;
        recv_checksum_reg <= 'b0;
        
        app_rx_axis_reg0_tdata <= 'b0;
        app_rx_axis_reg0_tkeep <= 'b0;
        app_rx_axis_reg0_tlast <= 'b0;
        app_rx_axis_reg0_tvalid<= 'b0;
        app_rx_axis_reg0_tuser <= 'b0;
        
    end else begin 
        recv_state_reg <= recv_state_next;
        
        checksum_header0_reg <= checksum_header0_next;
        checksum_header1_reg <= checksum_header1_next;
        checksum_header2_reg <= checksum_header2_next;

        recv_dst_port_reg <= recv_dst_port;
        recv_src_port_reg <= recv_src_port;
        recv_length_reg   <= recv_length;
        recv_checksum_reg <= recv_checksum;
        
        // Combine new data
        // datapath_accept: 只有"端口匹配的数据报"的拍才进打包器.
        // 被过滤帧(RECV_DRP)的拍必须排除, 否则会把别的端口的数据混进输出流.
        if(datapath_accept)begin 
            app_rx_axis_reg0_tdata <= udp_rx_axis_tdata;
            app_rx_axis_reg0_tkeep <= udp_rx_axis_tkeep;
            app_rx_axis_reg0_tlast <= udp_rx_axis_tlast;
            app_rx_axis_reg0_tvalid<= 1'b1;
            app_rx_axis_reg0_tuser <= udp_rx_axis_tuser;
        end
        // 新增: 打包器取走这一拍后清valid, 否则同一拍会被重复消费.
        // 反压期间(没有新拍)reg0保持原数据, 打包器每拍只处理一次.
        else if (app_rx_axis_reg0_tvalid & app_rx_axis_reg0_tready) begin 
            app_rx_axis_reg0_tvalid <= 1'b0;
        end

        // Calcute checksum
        if (udp_rx_axis_tvalid & udp_rx_axis_tready) begin
            if (udp_rx_axis_tlast) begin
                for (int i = 0; i < 32; i++) begin
                    case ({udp_rx_axis_tkeep[2*i+1],udp_rx_axis_tkeep[2*i]})
                        2'b11 : checksum_payload_reg[i] <= calc_checksum(
                            {udp_rx_axis_tdata[i*16+:8],udp_rx_axis_tdata[(i*2+1)*8+:8]},checksum_payload_reg[i]); 
                        
                        2'b01 : begin 
                            checksum_payload_reg[i] <= calc_checksum(
                                {udp_rx_axis_tdata[i*16+:8],8'h00},checksum_payload_reg[i]); 
                        end
        
                        2'b00 : begin 
                            checksum_payload_reg[i] <= checksum_payload_reg[i];
                        end
                        default: begin 
                            checksum_payload_reg[i] <= checksum_payload_reg[i];
                        end
                    endcase    
                    checksum_temp_load[i] <= 'b0;               
                end
             end
             else begin 
                for (int i = 0; i < 32; i++) begin 
                    checksum_temp_load[i] <= calc_checksum(
                            {udp_rx_axis_tdata[i*16+:8],udp_rx_axis_tdata[(i*2+1)*8+:8]},checksum_temp_load[i]); 
                end                    
             end
        end 

        //---------------------------------- stage1 ------------------------------//
        if(recv_state_reg == RECV_SUC)begin 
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
        checksum_final <= ~calc_checksum(checksum_eth5_reg,checksum_payload[30]);
    end
end

//-------------------------------------------------------------------------
// 2. 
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

always_comb begin 
    res_data_next = res_data_reg;
    res_keep_next = res_keep_reg;
    res_user_next = res_user_reg;
    
    pk_state_next = pk_state_reg;
    
    app_rx_axis_reg1_tdata = 'b0;
    app_rx_axis_reg1_tkeep = 'b0;
    app_rx_axis_reg1_tlast = 'b0;
    app_rx_axis_reg1_tvalid= 'b0;
    app_rx_axis_reg1_tuser = 'b0;
    
    case(pk_state_reg)
        PK_HEAD : begin 
            if (app_rx_axis_reg0_tvalid & app_rx_axis_reg0_tready) begin 
                res_data_next = app_rx_axis_reg0_tdata[511:64];
                res_keep_next = app_rx_axis_reg0_tkeep[63:8];
                res_user_next = app_rx_axis_reg0_tuser;
                pk_state_next = app_rx_axis_reg0_tlast ? PK_TAIL : PK_BODY;           
            end
        end
        
        PK_BODY : begin 
            if (app_rx_axis_reg0_tvalid & app_rx_axis_reg0_tready) begin  
                app_rx_axis_reg1_tdata = {app_rx_axis_reg0_tdata[63:0],res_data_reg};
                app_rx_axis_reg1_tkeep = {app_rx_axis_reg0_tkeep[7:0],res_keep_reg};
                app_rx_axis_reg1_tvalid= 1'b1;
                
                // 每拍都要把当前拍的高56字节存成新的残留,
                // 否则第3拍之后残留一直是第一拍的
                res_data_next = app_rx_axis_reg0_tdata[511:64];
                res_keep_next = app_rx_axis_reg0_tkeep[63:8];
                res_user_next = app_rx_axis_reg0_tuser;
                
                if(app_rx_axis_reg0_tlast)begin 
                    if(~|app_rx_axis_reg0_tkeep[63:8])begin 
                        app_rx_axis_reg1_tlast = 1'b1;
                        app_rx_axis_reg1_tuser = 1'b1;
                        pk_state_next = PK_HEAD;
                    end
                    else begin 
                        app_rx_axis_reg1_tlast = 1'b0;
                        app_rx_axis_reg1_tuser = 1'b0;
                        pk_state_next = PK_TAIL;                    
                    end
                end
                else begin 
                    app_rx_axis_reg1_tlast = 1'b0;
                    app_rx_axis_reg1_tuser = 1'b0;  
                    pk_state_next = PK_BODY;            
                end
            end
        end
        
        PK_TAIL : begin 
            // 补发的是上一拍暂存的残留字节(res_*), 不能读 reg0:
            // reg0 此时已经是下一拍的数据(背靠背帧时甚至是下一帧的首拍)
            app_rx_axis_reg1_tdata = {64'h0 , res_data_reg};
            app_rx_axis_reg1_tkeep = {8'h0  , res_keep_reg};
            app_rx_axis_reg1_tlast = 1'b1;
            app_rx_axis_reg1_tuser = res_user_reg; 
            app_rx_axis_reg1_tvalid= |res_keep_reg;
            pk_state_next = PK_HEAD;
        end
    endcase    
end

always_ff @(posedge clk or posedge rst) begin 
    if (rst) begin 
        pk_state_reg <= PK_HEAD;
        res_data_reg <= 'b0;
        res_keep_reg <= 'b0;
        res_user_reg <= 1'b0;
    end else begin 
        pk_state_reg <= pk_state_next;
        res_data_reg <= res_data_next;
        res_keep_reg <= res_keep_next;
        res_user_reg <= res_user_next;
    end
end

//-------------------------------------------------------------------------
// 3.
//  输出侧延迟线: 纯载荷经延迟线延迟到校验和算完, 在帧尾拍决定tuser
//-------------------------------------------------------------------------

localparam DLY_LENGTH = 5;

reg [511:0]  dly_data[0:DLY_LENGTH-1];
reg [63:0]   dly_keep[0:DLY_LENGTH-1];
reg [DLY_LENGTH-1:0] dly_last;
reg [DLY_LENGTH-1:0] dly_user;
reg [DLY_LENGTH-1:0] dly_valid;

generate
    for (genvar i = 0; i < DLY_LENGTH; i++) begin : dly_gen
        always_ff @(posedge clk) begin 
            if (rst) begin 
                dly_data[i] <= 'b0;
                dly_keep[i] <= 'b0;
                dly_last[i] <= 1'b0;
                dly_user[i] <= 1'b0;
                dly_valid[i]<= 1'b0;
            end else begin 
                if (i == 0) begin 
                    dly_data[i] <= app_rx_axis_reg1_tdata;
                    dly_keep[i] <= app_rx_axis_reg1_tkeep;
                    dly_last[i] <= app_rx_axis_reg1_tlast;
                    dly_valid[i]<= app_rx_axis_reg1_tvalid;
                end else begin 
                    dly_data[i] <= dly_data[i-1];
                    dly_keep[i] <= dly_keep[i-1];
                    dly_last[i] <= dly_last[i-1];
                    dly_valid[i]<= dly_valid[i-1];
                end

                if (i == 0) begin
                    dly_user[i] <= app_rx_axis_reg1_tuser;
                end 
                else if (i == DLY_LENGTH - 1) begin
                    if (~|checksum_final) begin
                        dly_user[i] <= dly_user[i-1];
                    end
                    else begin 
                        if (dly_last[DLY_LENGTH-2]) begin
                            dly_user[i] <= 1'b1;
                        end
                        else begin 
                            dly_user[i] <= 1'b0;
                        end
                    end
                end
                else begin 
                    dly_user[i] <= dly_user[i-1];
                end
            end
        end
    end    
endgenerate

//-------------------------------------------------------------------------
// 4.
//  加入fifo实现反压输出
//-------------------------------------------------------------------------

localparam  OUTPUT_FIFO_ADDR_WIDTH = 8;

reg [511:0] app_tx_axis_tdata_reg;
reg [63:0]  app_tx_axis_tkeep_reg;
reg        app_tx_axis_tlast_reg;
reg        app_tx_axis_tvalid_reg;

(* ram_style = "distributed", ramstyle = "no_rw_check, mlab" *)
reg [511:0] out_fifo_wdata[2**OUTPUT_FIFO_ADDR_WIDTH-1:0];
(* ram_style = "distributed", ramstyle = "no_rw_check, mlab" *)
reg [63:0]  out_fifo_wstrb[2**OUTPUT_FIFO_ADDR_WIDTH-1:0];
(* ram_style = "distributed", ramstyle = "no_rw_check, mlab" *)
reg out_fifo_eop[2**OUTPUT_FIFO_ADDR_WIDTH-1:0];

reg [OUTPUT_FIFO_ADDR_WIDTH+1-1:0] out_fifo_wr_ptr_reg = 0;
reg [OUTPUT_FIFO_ADDR_WIDTH+1-1:0] out_fifo_rd_ptr_reg = 0;

wire out_fifo_full = out_fifo_wr_ptr_reg == (out_fifo_rd_ptr_reg ^ {1'b1, {OUTPUT_FIFO_ADDR_WIDTH{1'b0}}});
wire out_fifo_empty = out_fifo_wr_ptr_reg == out_fifo_rd_ptr_reg;

// assign ip_tx_axis_tready_init = !out_fifo_full;


always @(posedge clk) begin
    app_tx_axis_tvalid_reg <= app_tx_axis_tvalid_reg && !app_rx_axis_tready;

    if (!out_fifo_full && dly_valid[DLY_LENGTH-1]) begin
        out_fifo_wdata[out_fifo_wr_ptr_reg[OUTPUT_FIFO_ADDR_WIDTH-1:0]] <= dly_data[DLY_LENGTH-1];
        out_fifo_wstrb[out_fifo_wr_ptr_reg[OUTPUT_FIFO_ADDR_WIDTH-1:0]] <= dly_keep[DLY_LENGTH-1];
        out_fifo_eop[out_fifo_wr_ptr_reg[OUTPUT_FIFO_ADDR_WIDTH-1:0]] <= dly_last[DLY_LENGTH-1];

        out_fifo_wr_ptr_reg <= out_fifo_wr_ptr_reg + 1;
    end

    if (!out_fifo_empty && (!app_tx_axis_tvalid_reg || app_rx_axis_tready)) begin
        app_tx_axis_tdata_reg <= out_fifo_wdata[out_fifo_rd_ptr_reg[OUTPUT_FIFO_ADDR_WIDTH-1:0]];
        app_tx_axis_tkeep_reg <= out_fifo_wstrb[out_fifo_rd_ptr_reg[OUTPUT_FIFO_ADDR_WIDTH-1:0]];
        app_tx_axis_tlast_reg <= out_fifo_eop[out_fifo_rd_ptr_reg[OUTPUT_FIFO_ADDR_WIDTH-1:0]];
        app_tx_axis_tvalid_reg <= 1'b1;
        out_fifo_rd_ptr_reg <= out_fifo_rd_ptr_reg + 1;
    end

    if (rst) begin
        out_fifo_wr_ptr_reg <= 0;
        out_fifo_rd_ptr_reg <= 0;
        app_tx_axis_tvalid_reg <= 1'b0;
    end
end

//-------------------------------------------------------------------------
// 5. 输入侧反压
//
//   udp_rx_axis_tready = ~in_stall & reg0_ready
//
//   in_stall   : 输出FIFO占用达到 DEPTH-MARGIN. 流水(reg0/打包器/延迟线)里
//                还有几拍在途, 必须在FIFO还留出余量时就停止接收, 否则溢出.
//   reg0_ready : 打包器在 PK_TAIL(补发帧尾残留拍)那一拍不消费reg0,
//                这一拍不能收新拍, 否则该拍会被处理两次.
//
//   反压只掐输入, 不冻结流水: 状态机/校验和/打包器都以 tvalid&tready 推进,
//   输入一停它们自然停; 流水里的拍继续往FIFO排空, 不改变数据与判决的相对时序.
//-------------------------------------------------------------------------
localparam integer FIFO_DEPTH = 2**OUTPUT_FIFO_ADDR_WIDTH;
// 在途拍余量: reg0(1) + 打包器输出(1) + 延迟线(5), 再加几拍富余
localparam integer IN_FLIGHT_MARGIN = 16;

wire [OUTPUT_FIFO_ADDR_WIDTH:0] out_fifo_used = out_fifo_wr_ptr_reg - out_fifo_rd_ptr_reg;
wire out_fifo_almost_full = (out_fifo_used >= (FIFO_DEPTH - IN_FLIGHT_MARGIN));

wire in_stall   = out_fifo_almost_full;
wire pk_consume = (pk_state_reg != PK_TAIL);
wire reg0_ready = (~app_rx_axis_reg0_tvalid) | pk_consume;


// 端口匹配判定(与状态机内部的比较一致), 只用于把被过滤帧挡在打包器之外
wire hdr_slot = (recv_state_reg == RECV_DES) || (recv_state_reg == RECV_SUC)
             || (recv_state_reg == RECV_FAI);
wire hdr_ports_match = ({udp_rx_axis_tdata[23:16],udp_rx_axis_tdata[31:24]} == local_udp_port)
                    && ({udp_rx_axis_tdata[7:0]  ,udp_rx_axis_tdata[15:8] } == dst_udp_port);
assign datapath_accept = (udp_rx_axis_tvalid & udp_rx_axis_tready)
                    && ((hdr_slot & hdr_ports_match) | (recv_state_reg == RECV_DAT));

assign app_rx_axis_reg0_tready = pk_consume;
assign udp_rx_axis_tready   = ~in_stall & reg0_ready & ~rst;

assign app_rx_axis_tdata  = app_tx_axis_tdata_reg;
assign app_rx_axis_tkeep  = app_tx_axis_tkeep_reg;
assign app_rx_axis_tvalid = app_tx_axis_tvalid_reg;
assign app_rx_axis_tlast  = app_tx_axis_tlast_reg;

endmodule

`resetall