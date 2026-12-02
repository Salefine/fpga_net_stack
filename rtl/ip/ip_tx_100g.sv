/****************************************************************************
 * @file    ip_tx_100g.sv
 * @brief  
 * @author  zzhi (zzhi4832@gmail.com)
 * @version 1.0
 * @date    2026-11-22
 * 
 * @par :
 * ___________________________________________________________________________
 * |    Date       |  Version    |       Author     |       Description      |
 * |---------------|-------------|------------------|------------------------|
 * |               |   v1.0      |    zzhi          | ip tx 100g             |
 * |---------------|-------------|------------------|------------------------|
 * 
 * @copyright Copyright (c) 2026 zzhi
 * ***************************************************************************/


`resetall
`timescale 1ns / 1ps
`default_nettype wire

`include "define.svh"

module ip_tx_100g(
    input  wire  [7:0]    ip_send_type,
    input  wire  [31:0]   src_ip_addr ,
    input  wire  [31:0]   dst_ip_addr ,

    input  wire  clk,
    input  wire  rst,  
	
    /* ip tx axis interface */			
    /* transport payload from the tx arbiter (standard axi4-stream) */
    input  wire  [511:0] udp_tx_axis_tdata,
    input  wire  [63:0] udp_tx_axis_tkeep,
    input  wire        udp_tx_axis_tvalid,
    input  wire        udp_tx_axis_tlast,
    input  wire        udp_tx_axis_tuser,
    output wire        udp_tx_axis_tready,

    /* complete ip packets to the ethernet tx arbiter (standard axi4-stream) */
    output wire  [511:0] ip_tx_axis_tdata,
    output wire  [63:0] ip_tx_axis_tkeep,
    output wire        ip_tx_axis_tvalid,
    output wire        ip_tx_axis_tlast,
    output wire        ip_tx_axis_tuser,
    input  wire        ip_tx_axis_tready
);


//----------------------------- logic define ------------------------//
logic [3:0]ip_version = 4'h4;
logic [3:0]header_len = 4'h5;
logic [7:0] TTL = 8'hff;
logic [15:0] identification = 0;
logic [7:0]  ip_frame_type_reg  = 8'd0;
logic [15:0] ip_payload_length_reg      = 16'd0;
logic [15:0] ip_payload_length_temp_reg = 16'd0;

always_ff @(posedge clk) begin
    if (rst) begin
        ip_payload_length_reg      <= 16'd0;
        ip_payload_length_temp_reg <= 16'd0;
        ip_frame_type_reg          <= 8'd0;
    end
    else if (udp_tx_axis_tvalid && udp_tx_axis_tready) begin
        if (udp_tx_axis_tlast) begin
            ip_payload_length_reg <= ip_payload_length_temp_reg + count_valid_bytes(udp_tx_axis_tkeep);
            ip_payload_length_temp_reg <= 16'd0;
            ip_frame_type_reg <= ip_send_type;
        end
        else begin
            ip_payload_length_temp_reg <= ip_payload_length_temp_reg + count_valid_bytes(udp_tx_axis_tkeep);
        end
    end
end

//-------------------------------- fifo ----------------------------//
localparam      WIDTH               = 512+64+2    ;	
localparam      DEPTH               = 8    ;   	
localparam      FIFO_TYPE = "fwft";
localparam      FIFO_MEMORY         = "auto";
localparam      USER_ADV_FEATURES   = "1f1f";
localparam      CASCADE_HEIGHT      = 0;
localparam      DOUT_RESET_VALUE    = "0";
localparam      ECC_MODE            = (FIFO_MEMORY == "auto") ? "no_ecc" : "en_ecc";
localparam      FIFO_MEMORY_TYPE    = FIFO_MEMORY;
localparam      FIFO_READ_LATENCY   = (FIFO_TYPE == "fwft") ? 0 : 1;
localparam      FIFO_WRITE_DEPTH    = 2**DEPTH;
localparam      FULL_RESET_VALUE    = 0;
localparam      PROG_EMPTY_THRESH   = 10;
localparam      PROG_FULL_THRESH    = 10;
localparam      RD_DATA_COUNT_WIDTH = DEPTH + 1;
localparam      READ_DATA_WIDTH     = WIDTH;
localparam      READ_MODE           = FIFO_TYPE;
localparam      SIM_ASSERT_CHK      = 1;
localparam      USE_ADV_FEATURES    = USER_ADV_FEATURES;
localparam      WAKEUP_TIME         = (FIFO_MEMORY_TYPE == "auto") ? 0 : 2;
localparam      WRITE_DATA_WIDTH    = WIDTH;  
localparam      WR_DATA_COUNT_WIDTH = DEPTH + 1;

wire  [WIDTH-1:0] ip_payload_init = {udp_tx_axis_tlast,udp_tx_axis_tvalid,udp_tx_axis_tkeep,udp_tx_axis_tdata};
logic ip_payload_fifo_alfull;
logic ip_payload_fifo_empty;
logic [WIDTH-1:0]ip_payload_fifo_dout;
logic ip_payload_fifo_rden_next = 'b0;

// fields of the payload fifo head entry
wire [511:0] ip_payload_tdata  = ip_payload_fifo_dout[511:0];
wire [63:0]  ip_payload_tkeep  = ip_payload_fifo_dout[575:512];
wire         ip_payload_tlast  = ip_payload_fifo_dout[577];

// the 20-byte IPv4 header shifts the datagram by 20 bytes, i.e. by less than
// one 64-byte beat, so the upper 20 bytes (lanes 44..63) of every consumed
// beat have to be carried over into the next output beat
logic [159:0] ip_residual_data_next = 'b0, ip_residual_data_reg = 'b0;
logic [19:0]  ip_residual_keep_next = 'b0, ip_residual_keep_reg = 'b0;

logic ip_desc_fifo_alfull;
logic ip_desc_fifo_empty;
logic [15:0] ip_desc_length;
logic [7:0] ip_type;
logic ip_desc_fifo_rden_next,ip_desc_fifo_rden_reg = 'b0;
logic ip_desc_fifo_wren_next,ip_desc_fifo_wren_reg = 'b0;


assign udp_tx_axis_tready = ~ip_payload_fifo_alfull;

xpm_fifo_sync #(
      .CASCADE_HEIGHT       (CASCADE_HEIGHT      ),       
      .DOUT_RESET_VALUE     (DOUT_RESET_VALUE    ),    
      .ECC_MODE             (ECC_MODE            ),     
      .FIFO_MEMORY_TYPE     (FIFO_MEMORY_TYPE    ),
      .FIFO_READ_LATENCY    (FIFO_READ_LATENCY   ),   
      .FIFO_WRITE_DEPTH     (FIFO_WRITE_DEPTH    ),  
      .FULL_RESET_VALUE     (FULL_RESET_VALUE    ),     
      .PROG_EMPTY_THRESH    (PROG_EMPTY_THRESH   ),   
      .PROG_FULL_THRESH     (PROG_FULL_THRESH    ),   
      .RD_DATA_COUNT_WIDTH  (RD_DATA_COUNT_WIDTH ),  
      .READ_DATA_WIDTH      (READ_DATA_WIDTH     ),   
      .READ_MODE            (READ_MODE           ),        
      .SIM_ASSERT_CHK       (SIM_ASSERT_CHK      ),        
      .USE_ADV_FEATURES     (USE_ADV_FEATURES    ), 
      .WAKEUP_TIME          (WAKEUP_TIME         ),          
      .WRITE_DATA_WIDTH     (WRITE_DATA_WIDTH    ),     
      .WR_DATA_COUNT_WIDTH  (WR_DATA_COUNT_WIDTH )    
)ip_payload_fifo (
      .sleep                (0            ), 
      .injectdbiterr        (1'b0         ),
      .injectsbiterr        (1'b0         ), 
      .almost_full          (ip_payload_fifo_alfull),   
      .dout                 (ip_payload_fifo_dout),      
      .empty                (ip_payload_fifo_empty),                 
      .din                  (ip_payload_init),              
      .rd_en                (ip_payload_fifo_rden_next),               
      .rst                  (rst),                  
      .wr_clk               (clk),              
      .wr_en                (udp_tx_axis_tready & udp_tx_axis_tvalid)            
);

xpm_fifo_sync #(
      .CASCADE_HEIGHT       (CASCADE_HEIGHT      ),       
      .DOUT_RESET_VALUE     (DOUT_RESET_VALUE    ),    
      .ECC_MODE             (ECC_MODE            ),     
      .FIFO_MEMORY_TYPE     (FIFO_MEMORY_TYPE    ),
      .FIFO_READ_LATENCY    (1                  ),   
      .FIFO_WRITE_DEPTH     (FIFO_WRITE_DEPTH    ),  
      .FULL_RESET_VALUE     (FULL_RESET_VALUE    ),     
      .PROG_EMPTY_THRESH    (PROG_EMPTY_THRESH   ),   
      .PROG_FULL_THRESH     (PROG_FULL_THRESH    ),   
      .RD_DATA_COUNT_WIDTH  (RD_DATA_COUNT_WIDTH ),  
      .READ_DATA_WIDTH      (24),   
      .READ_MODE            ("std"),        
      .SIM_ASSERT_CHK       (SIM_ASSERT_CHK      ),        
      .USE_ADV_FEATURES     (USE_ADV_FEATURES    ), 
      .WAKEUP_TIME          (WAKEUP_TIME         ),          
      .WRITE_DATA_WIDTH     (24),     
      .WR_DATA_COUNT_WIDTH  (WR_DATA_COUNT_WIDTH )    
)ip_desc_fifo (
      .sleep                (0            ), 
      .injectdbiterr        (1'b0         ),
      .injectsbiterr        (1'b0         ), 
      .almost_full          (ip_desc_fifo_alfull),   
      .dout                 ({ip_desc_length , ip_type}),      
      .empty                (ip_desc_fifo_empty),                 
      .din                  ({ip_payload_length_reg,ip_frame_type_reg}),
      .rd_en                (ip_desc_fifo_rden_reg),               
      .rst                  (rst),                  
      .wr_clk               (clk),              
      .wr_en                (ip_desc_fifo_wren_reg)           
);

always_comb begin 
    ip_desc_fifo_wren_next = 1'b0;
    if(udp_tx_axis_tvalid & udp_tx_axis_tlast & udp_tx_axis_tready)begin 
        ip_desc_fifo_wren_next = 1'b1;
    end
end

always_ff @(posedge clk)begin 
    if(rst)begin 
        ip_desc_fifo_wren_reg <= 'b0;
    end
    else begin 
        ip_desc_fifo_wren_reg <= ip_desc_fifo_wren_next;
    end
end



typedef enum logic[5:0]{
    IP_STATE_IDLE = 6'b000001,
    IP_STATE_CAL0 = 6'b000010,
    IP_STATE_CAL1 = 6'b000100,
    IP_STATE_CAL2 = 6'b001000,
    IP_STATE_CAL3 = 6'b010000,
    IP_STATE_WAIT = 6'b100000
} ip_state;

ip_state ip_state_next,ip_state_reg = IP_STATE_IDLE;
logic [15:0] ip_checksum_header0_next,ip_checksum_header0_reg;
logic [15:0] ip_checksum_header1_next,ip_checksum_header1_reg;
logic [15:0] ip_checksum_header2_next,ip_checksum_header2_reg;
logic [15:0] ip_checksum_header3_next,ip_checksum_header3_reg;
logic [15:0] ip_checksum_header4_next,ip_checksum_header4_reg;
logic [15:0] ip_checksum_header5_next,ip_checksum_header5_reg;
logic [15:0] ip_checksum_header6_next,ip_checksum_header6_reg;
logic [15:0] ip_checksum_header7_next,ip_checksum_header7_reg;
logic [15:0] ip_checksum_header8_next,ip_checksum_header8_reg;
logic [15:0] ip_checksum_header9_next,ip_checksum_header9_reg;


logic ip_header_rden_next, ip_header_rden_reg = 'b0;
logic ip_header_wren_next, ip_header_wren_reg = 'b0;
logic [55:0] ip_header_din_next,ip_header_din_reg = 'b0;
logic [15:0] ip_header_length;
logic [7:0]  ip_header_type;
logic [15:0] ip_header_checksum;
logic [15:0] ip_header_idcode;
logic ip_header_alful;
logic ip_header_empty;

always_comb begin
    ip_state_next = ip_state_reg;
    ip_desc_fifo_rden_next = 1'b0;
    ip_header_wren_next = 1'b0;
    ip_header_din_next = ip_header_din_reg;

    ip_checksum_header0_next = ip_checksum_header0_reg;
    ip_checksum_header1_next = ip_checksum_header1_reg;
    ip_checksum_header2_next = ip_checksum_header2_reg;
    ip_checksum_header3_next = ip_checksum_header3_reg;
    ip_checksum_header4_next = ip_checksum_header4_reg;
    ip_checksum_header5_next = ip_checksum_header5_reg;
    ip_checksum_header6_next = ip_checksum_header6_reg;
    ip_checksum_header7_next = ip_checksum_header7_reg;
    ip_checksum_header8_next = ip_checksum_header8_reg;
    ip_checksum_header9_next = ip_checksum_header9_reg;   

    case(ip_state_reg)
        IP_STATE_IDLE: begin
            if(~ip_desc_fifo_empty)begin 
                ip_state_next = IP_STATE_WAIT;
                ip_desc_fifo_rden_next = 1'b1;
            end else begin 
                ip_state_next = IP_STATE_IDLE;
            end
        end

        IP_STATE_WAIT : begin 
            ip_state_next = IP_STATE_CAL0;
        end

        IP_STATE_CAL0 : begin 
            ip_checksum_header0_next = calc_checksum(ip_desc_length + 16'd20,16'h4500);
            ip_checksum_header1_next = calc_checksum(identification,16'h4000);
            ip_checksum_header2_next = calc_checksum({TTL,ip_type},16'h0000);
            ip_checksum_header3_next = calc_checksum(src_ip_addr[15:0] ,  src_ip_addr[31:16]);
            ip_checksum_header4_next = calc_checksum(dst_ip_addr[15:0] ,  dst_ip_addr[31:16]);
            ip_state_next = IP_STATE_CAL1;
        end

        IP_STATE_CAL1 : begin
            ip_checksum_header5_next = calc_checksum(ip_checksum_header0_reg, ip_checksum_header1_reg);
            ip_checksum_header6_next = calc_checksum(ip_checksum_header2_reg, ip_checksum_header3_reg);
            ip_checksum_header7_next = ip_checksum_header4_reg;
            ip_state_next = IP_STATE_CAL2;
        end

        IP_STATE_CAL2 : begin 
            ip_checksum_header9_next = calc_checksum(ip_checksum_header5_reg, ip_checksum_header6_reg);
            ip_state_next = IP_STATE_CAL3;
        end    

        IP_STATE_CAL3 : begin 
            ip_checksum_header8_next = ~calc_checksum(ip_checksum_header7_reg, ip_checksum_header9_reg);
            if (ip_checksum_header8_next == 16'd0) begin
                ip_checksum_header8_next = 16'hFFFF;
            end
            ip_header_wren_next = 1'b1;
            ip_header_din_next = {identification,ip_type, ip_desc_length + 16'd20, ip_checksum_header8_next};
            ip_state_next = IP_STATE_IDLE;
        end    
        default : begin 
            ip_state_next = IP_STATE_IDLE;
        end
    endcase 
end

always @(posedge clk)begin
    if(rst)begin
        ip_state_reg <= IP_STATE_IDLE;
        ip_desc_fifo_rden_reg <= 'b0;
        ip_header_wren_reg <= 'b0;
        ip_header_din_reg <= 'b0;
        identification <= 'b0;

        ip_checksum_header0_reg <= 'b0;
        ip_checksum_header1_reg <= 'b0;
        ip_checksum_header2_reg <= 'b0;
        ip_checksum_header3_reg <= 'b0;
        ip_checksum_header4_reg <= 'b0;
        ip_checksum_header5_reg <= 'b0;
        ip_checksum_header6_reg <= 'b0;
        ip_checksum_header7_reg <= 'b0;
        ip_checksum_header8_reg <= 'b0;
        ip_checksum_header9_reg <= 'b0;
    end else begin 
        ip_state_reg <= ip_state_next;
        ip_desc_fifo_rden_reg <= ip_desc_fifo_rden_next;
        ip_header_wren_reg <= ip_header_wren_next;
        if(ip_header_wren_reg)begin
           identification <= identification + 1'b1; 
        end 
        ip_header_din_reg <= ip_header_din_next;

        ip_checksum_header0_reg <= ip_checksum_header0_next;
        ip_checksum_header1_reg <= ip_checksum_header1_next;
        ip_checksum_header2_reg <= ip_checksum_header2_next;
        ip_checksum_header3_reg <= ip_checksum_header3_next;
        ip_checksum_header4_reg <= ip_checksum_header4_next;
        ip_checksum_header5_reg <= ip_checksum_header5_next;
        ip_checksum_header6_reg <= ip_checksum_header6_next;
        ip_checksum_header7_reg <= ip_checksum_header7_next;
        ip_checksum_header8_reg <= ip_checksum_header8_next;
        ip_checksum_header9_reg <= ip_checksum_header9_next;
    end
end

xpm_fifo_sync #(
      .CASCADE_HEIGHT       (CASCADE_HEIGHT      ),       
      .DOUT_RESET_VALUE     (DOUT_RESET_VALUE    ),    
      .ECC_MODE             (ECC_MODE            ),     
      .FIFO_MEMORY_TYPE     (FIFO_MEMORY_TYPE    ),
      .FIFO_READ_LATENCY    (1                  ),   
      .FIFO_WRITE_DEPTH     (FIFO_WRITE_DEPTH    ),  
      .FULL_RESET_VALUE     (FULL_RESET_VALUE    ),     
      .PROG_EMPTY_THRESH    (PROG_EMPTY_THRESH   ),   
      .PROG_FULL_THRESH     (PROG_FULL_THRESH    ),   
      .RD_DATA_COUNT_WIDTH  (RD_DATA_COUNT_WIDTH ),  
      .READ_DATA_WIDTH      (56),   
      .READ_MODE            ("std"),        
      .SIM_ASSERT_CHK       (SIM_ASSERT_CHK      ),        
      .USE_ADV_FEATURES     (USE_ADV_FEATURES    ), 
      .WAKEUP_TIME          (WAKEUP_TIME         ),          
      .WRITE_DATA_WIDTH     (56),     
      .WR_DATA_COUNT_WIDTH  (WR_DATA_COUNT_WIDTH )    
)ip_header (
      .sleep                (0            ), 
      .injectdbiterr        (1'b0         ),
      .injectsbiterr        (1'b0         ), 
      .almost_full          (ip_header_alful),   
      .dout                 ({ip_header_idcode,ip_header_type,ip_header_length,ip_header_checksum}),      
      .empty                (ip_header_empty),                 
      .din                  (ip_header_din_reg),              
      .rd_en                (ip_header_rden_reg),               
      .rst                  (rst),                  
      .wr_clk               (clk),              
      .wr_en                (ip_header_wren_reg)           
);

typedef enum logic[4:0]{
    IP_SEND_IDLE = 5'b0_0001,
    IP_SEND_WAIT = 5'b0_0010,
    IP_SEND_DES0 = 5'b0_0100,
    IP_SEND_DAT0 = 5'b0_1000,
    IP_SEND_DAT1 = 5'b1_0000
}ip_send;

ip_send ip_send_next, ip_send_reg = IP_SEND_IDLE;

// header stage output (plain signals)
logic [511:0] ip_tx_axis_init_tdata;
logic [63:0]  ip_tx_axis_init_tkeep;
logic         ip_tx_axis_init_tvalid;
logic         ip_tx_axis_init_tlast;
logic         ip_tx_axis_init_tuser;
logic         ip_tx_axis_init_tready;

always_comb begin 
    ip_send_next = ip_send_reg;
    ip_header_rden_next = 1'b0;
    ip_payload_fifo_rden_next = 1'b0;    

    ip_residual_data_next = ip_residual_data_reg;
    ip_residual_keep_next = ip_residual_keep_reg;

    ip_tx_axis_init_tvalid = 'b0;
    ip_tx_axis_init_tdata  = 'b0;
    ip_tx_axis_init_tlast  = 'b0;
    ip_tx_axis_init_tkeep  = 'b0;

    case(ip_send_reg)
        IP_SEND_IDLE : begin 
            if(~ip_header_empty) begin 
                ip_send_next = IP_SEND_WAIT;
                ip_header_rden_next = 1'b1;
            end
        end

        IP_SEND_WAIT : begin 
            ip_send_next = IP_SEND_DES0;
        end
        
        // first beat: 20-byte IPv4 header in lanes 0..19 followed by the first
        // 44 datagram bytes (beat lanes 0..43) in lanes 20..63; the remaining
        // 20 bytes of the beat (lanes 44..63) are carried into the next beat
        IP_SEND_DES0 : begin 
            if(ip_tx_axis_init_tready) begin 
                ip_tx_axis_init_tdata[7:0]     = {ip_version, header_len};
                ip_tx_axis_init_tdata[15:8]    = 8'h00;
                ip_tx_axis_init_tdata[23:16]   = ip_header_length[15:8];
                ip_tx_axis_init_tdata[31:24]   = ip_header_length[7:0];
                ip_tx_axis_init_tdata[39:32]   = ip_header_idcode[15:8];
                ip_tx_axis_init_tdata[47:40]   = ip_header_idcode[7:0];
                ip_tx_axis_init_tdata[55:48]   = 8'h40;
                ip_tx_axis_init_tdata[63:56]   = 8'h00;
                ip_tx_axis_init_tdata[71:64]   = TTL;
                ip_tx_axis_init_tdata[79:72]   = ip_header_type;
                ip_tx_axis_init_tdata[87:80]   = ip_header_checksum[15:8];
                ip_tx_axis_init_tdata[95:88]   = ip_header_checksum[7:0];
                ip_tx_axis_init_tdata[103:96]  = src_ip_addr[31:24];
                ip_tx_axis_init_tdata[111:104] = src_ip_addr[23:16];
                ip_tx_axis_init_tdata[119:112] = src_ip_addr[15:8];
                ip_tx_axis_init_tdata[127:120] = src_ip_addr[7:0];
                ip_tx_axis_init_tdata[135:128] = dst_ip_addr[31:24];
                ip_tx_axis_init_tdata[143:136] = dst_ip_addr[23:16];
                ip_tx_axis_init_tdata[151:144] = dst_ip_addr[15:8];
                ip_tx_axis_init_tdata[159:152] = dst_ip_addr[7:0];
                ip_tx_axis_init_tkeep[19:0]    = 20'hf_ffff;

                ip_tx_axis_init_tdata[511:160] = ip_payload_tdata[351:0];
                ip_tx_axis_init_tkeep[63:20]   = ip_payload_tkeep[43:0];
                ip_tx_axis_init_tvalid         = 1'b1;

                // the whole beat is consumed, the upper 20 bytes stay behind
                ip_payload_fifo_rden_next = 1'b1;
                ip_residual_data_next = ip_payload_tdata[511:352];
                ip_residual_keep_next = ip_payload_tkeep[63:44];

                if (ip_payload_tlast && !(|ip_payload_tkeep[63:44])) begin
                    // datagram ends inside the lower 44 bytes: packet complete
                    ip_tx_axis_init_tlast = 1'b1;
                    ip_send_next = IP_SEND_IDLE;
                end
                else if (ip_payload_tlast) begin
                    // end lies in the carried 20 bytes: one closing beat follows
                    ip_tx_axis_init_tlast = 1'b0;
                    ip_send_next = IP_SEND_DAT1;
                end
                else begin
                    ip_tx_axis_init_tlast = 1'b0;
                    ip_send_next = IP_SEND_DAT0;
                end                
            end
        end

        // steady state: the 20 carried bytes in lanes 0..19 followed by the
        // first 44 bytes of the next datagram beat in lanes 20..63
        IP_SEND_DAT0 : begin 
            if(ip_tx_axis_init_tready) begin 
                ip_tx_axis_init_tdata[159:0]   = ip_residual_data_reg;
                ip_tx_axis_init_tkeep[19:0]    = ip_residual_keep_reg;
                ip_tx_axis_init_tdata[511:160] = ip_payload_tdata[351:0];
                ip_tx_axis_init_tkeep[63:20]   = ip_payload_tkeep[43:0];
                ip_tx_axis_init_tvalid         = 1'b1;

                // remain valid while the output fifo is full: pop exactly one
                // payload beat per accepted output beat
                ip_payload_fifo_rden_next = 1'b1;
                ip_residual_data_next = ip_payload_tdata[511:352];
                ip_residual_keep_next = ip_payload_tkeep[63:44];

                if (ip_payload_tlast && !(|ip_payload_tkeep[63:44])) begin
                    // last beat of the datagram and nothing left to carry
                    ip_tx_axis_init_tlast = 1'b1;
                    ip_send_next = IP_SEND_IDLE;
                end
                else if (ip_payload_tlast) begin
                    // the carried 20 bytes contain the frame end
                    ip_tx_axis_init_tlast = 1'b0;
                    ip_send_next = IP_SEND_DAT1;
                end
                else begin
                    ip_tx_axis_init_tlast = 1'b0;
                    ip_send_next = IP_SEND_DAT0;
                end
            end                
        end

        // closing beat: only the carried 20 bytes, their keep pattern marks the
        // real end of the packet
        IP_SEND_DAT1 : begin 
            if(ip_tx_axis_init_tready) begin 
                ip_tx_axis_init_tdata[159:0] = ip_residual_data_reg;
                ip_tx_axis_init_tkeep[19:0]  = ip_residual_keep_reg;
                ip_tx_axis_init_tvalid       = 1'b1;
                ip_tx_axis_init_tlast        = 1'b1;

                ip_send_next = IP_SEND_IDLE;
            end            
        end
        default:begin 
            ip_send_next = IP_SEND_IDLE;
        end
    endcase    
end

always_ff @(posedge clk)begin 
    if(rst)begin 
        ip_send_reg <= IP_SEND_IDLE;
        ip_header_rden_reg <= 1'b0;
        ip_residual_data_reg <= 'b0;
        ip_residual_keep_reg <= 'b0;
    end else begin 
        ip_send_reg <= ip_send_next;
        ip_header_rden_reg <= ip_header_rden_next;
        ip_residual_data_reg <= ip_residual_data_next;
        ip_residual_keep_reg <= ip_residual_keep_next;
    end
end
//-------------------------------------------------------------------------------

localparam  OUTPUT_FIFO_ADDR_WIDTH = 9;

reg [511:0] frame_tx_axis_tdata_reg;
reg [63:0]  frame_tx_axis_tkeep_reg;
reg        frame_tx_axis_tlast_reg;
reg        frame_tx_axis_tvalid_reg;

(* ram_style = "distributed", ramstyle = "no_rw_check, mlab" *)
reg [511:0] out_fifo_wdata[2**OUTPUT_FIFO_ADDR_WIDTH-1:0];
(* ram_style = "distributed", ramstyle = "no_rw_check, mlab" *)
reg [63:0]  out_fifo_wstrb[2**OUTPUT_FIFO_ADDR_WIDTH-1:0];
(* ram_style = "distributed", ramstyle = "no_rw_check, mlab" *)
reg                      out_fifo_eop[2**OUTPUT_FIFO_ADDR_WIDTH-1:0];

reg [OUTPUT_FIFO_ADDR_WIDTH+1-1:0] out_fifo_wr_ptr_reg = 0;
reg [OUTPUT_FIFO_ADDR_WIDTH+1-1:0] out_fifo_rd_ptr_reg = 0;

wire out_fifo_full = out_fifo_wr_ptr_reg == (out_fifo_rd_ptr_reg ^ {1'b1, {OUTPUT_FIFO_ADDR_WIDTH{1'b0}}});
wire out_fifo_empty = out_fifo_wr_ptr_reg == out_fifo_rd_ptr_reg;

assign ip_tx_axis_init_tready = !out_fifo_full;


always @(posedge clk) begin
    frame_tx_axis_tvalid_reg <= frame_tx_axis_tvalid_reg && !ip_tx_axis_tready;

    if (!out_fifo_full && ip_tx_axis_init_tvalid) begin
        out_fifo_wdata[out_fifo_wr_ptr_reg[OUTPUT_FIFO_ADDR_WIDTH-1:0]] <= ip_tx_axis_init_tdata;
        out_fifo_wstrb[out_fifo_wr_ptr_reg[OUTPUT_FIFO_ADDR_WIDTH-1:0]] <= ip_tx_axis_init_tkeep;
        out_fifo_eop[out_fifo_wr_ptr_reg[OUTPUT_FIFO_ADDR_WIDTH-1:0]]   <= ip_tx_axis_init_tlast;     

        out_fifo_wr_ptr_reg <= out_fifo_wr_ptr_reg + 1;
    end

    if (!out_fifo_empty && (!frame_tx_axis_tvalid_reg || ip_tx_axis_tready)) begin
        frame_tx_axis_tdata_reg <= out_fifo_wdata[out_fifo_rd_ptr_reg[OUTPUT_FIFO_ADDR_WIDTH-1:0]];
        frame_tx_axis_tkeep_reg <= out_fifo_wstrb[out_fifo_rd_ptr_reg[OUTPUT_FIFO_ADDR_WIDTH-1:0]];
        frame_tx_axis_tlast_reg <= out_fifo_eop[out_fifo_rd_ptr_reg[OUTPUT_FIFO_ADDR_WIDTH-1:0]];
        frame_tx_axis_tvalid_reg <= 1'b1;
        out_fifo_rd_ptr_reg <= out_fifo_rd_ptr_reg + 1;
    end

    if (rst) begin
        out_fifo_wr_ptr_reg <= 0;
        out_fifo_rd_ptr_reg <= 0;
        frame_tx_axis_tvalid_reg <= 1'b0;
    end
end

assign ip_tx_axis_tdata = frame_tx_axis_tdata_reg ;
assign ip_tx_axis_tkeep = frame_tx_axis_tkeep_reg ;
assign ip_tx_axis_tlast = frame_tx_axis_tlast_reg ;
assign ip_tx_axis_tvalid= frame_tx_axis_tvalid_reg;


endmodule

`resetall