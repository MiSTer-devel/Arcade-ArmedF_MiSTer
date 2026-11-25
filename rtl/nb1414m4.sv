// NB1414M4 text/protection controller (Terra Force, Kozure Ookami, Legion, Crazy Climber 2).
// Command set follows MAME src/mame/nichibutsu/nb1414m4.cpp @ cdcbdf509292257dcdaedc8d8452f79d89ff20d4
// (Angelo Salese, Kevin Eshbach, BSD-3-Clause): 0000 insert coin / credits, 0200 fill or copy,
// 0600 service mode, 0e00 Kozure gameplay text; other commands do nothing.

`default_nettype none

module nb1414m4 (
    input  wire        clk,
    input  wire        reset,        // game reset: clears the in-game and repeat state
    input  wire        abort,        // save-state restore: back to idle, keep the saved state

    input  wire        start,        // vreg bit 14 written 0 -> 1
    input  wire        frame_tick,   // vblank start
    input  wire        flicker,      // frame counter bit 4

    // text RAM writes below 0x12 (the command / parameter block) are mirrored here
    input  wire        par_we,
    input  wire [11:0] par_addr,
    input  wire  [7:0] par_data,
    output wire [143:0] par,         // 18 parameter bytes, byte k at [k*8 +: 8]

    // data ROM: registered address, data valid one clock after it is captured
    output reg  [13:0] rom_addr,
    input  wire  [7:0] rom_q,

    // text RAM write port (always accepted)
    output reg         wr,
    output reg  [11:0] wr_addr,
    output reg   [7:0] wr_data,

    output wire        busy,

    // save state: { in_game, prev_valid, prev_cmd[7:0], prev_age[1:0] }
    output wire [11:0] ss_out,
    input  wire [11:0] ss_in,
    input  wire        ss_wr
);

// Parameter mirror (not reset: the text RAM keeps its contents over a reset too).
reg [7:0] p [18];
genvar gp;
generate for (gp = 0; gp < 18; gp = gp + 1) begin : g_par
    assign par[gp*8 +: 8] = p[gp];
end endgenerate

always @(posedge clk) begin
    if (par_we && par_addr < 12'd18) p[par_addr[4:0]] <= par_data;
end

wire [15:0] cmd_now = { p[0], p[1] };

// Board state kept between commands.
reg       in_game;
reg       prev_valid;
reg [7:0] prev_cmd;      // last 0200 command (& 0x87)
reg [1:0] prev_age;      // frames since it ran, saturating

assign ss_out = { in_game, prev_valid, prev_cmd, prev_age };

// Sequencer.
localparam [3:0] S_IDLE  = 4'd0,
                 S_PC    = 4'd1,
                 S_PTR   = 4'd2,
                 S_DMA   = 4'd3,
                 S_FILL  = 4'd4,
                 S_PUT   = 4'd5,
                 S_PUTR  = 4'd6,
                 S_SCORE = 4'd7;

reg  [3:0] state;
reg  [2:0] sub;          // step inside a sub-operation
reg  [7:0] pc, ret_pc;
reg [15:0] cmd;
reg        pend;         // a trigger arrived while busy
reg [15:0] pend_cmd;
reg        do_credit;
reg  [2:0] k;            // loop counter for the service-mode bit rows

reg [13:0] ptr;          // pointer read from the ROM
reg [13:0] op_src, op_dst;
reg [10:0] op_size, op_i;
reg        op_cond;
reg  [7:0] op_attr;      // DMA erase colour (m_data[0x13]) / fill colour
reg  [7:0] op_tile;
reg        op_b;         // score: player 2
reg        first;        // score: leading digit seen

assign busy = ( state != S_IDLE ) | pend;

wire [7:0] credits = p[15];
wire       is2p    = cmd[0];
wire [7:0] c8      = cmd[7:0];
wire [7:0] c0200   = cmd[7:0] & 8'h87;

// score digit for step op_i (0-5): high nibble on even steps
wire [7:0] score_byte = p[ 5 + ( op_b ? 3 : 0 ) + op_i[2:1] ];
wire [3:0] score_nib  = op_i[0] ? score_byte[3:0] : score_byte[7:4];

// service-mode bit rows
wire bit_sys = p[4][3'd4 - k];
wire bit_inp = p[2 + is2p][3'd6 - k];
wire bit_d1  = p[5][3'd7 - k];
wire bit_d2  = p[6][3'd7 - k];

wire [13:0] dma_pos = op_dst + { 3'd0, op_i };

task automatic call_ptr(input [13:0] a, input [7:0] ret);
    begin
        op_src <= a;
        sub    <= 3'd0;
        state  <= S_PTR;
        ret_pc <= ret;
    end
endtask

task automatic call_dma(input [13:0] src, input [13:0] dst, input [10:0] size, input cond, input [7:0] ret);
    begin
        op_src  <= src;
        op_dst  <= dst;
        op_size <= size;
        op_cond <= cond;
        op_i    <= 11'd0;
        sub     <= 3'd0;
        state   <= S_DMA;
        ret_pc  <= ret;
    end
endtask

task automatic call_put(input [13:0] dst, input [7:0] d, input [7:0] ret);
    begin
        op_dst  <= dst;
        op_tile <= d;
        state   <= S_PUT;
        ret_pc  <= ret;
    end
endtask

task automatic call_putr(input [13:0] dst, input [13:0] src, input [7:0] ret);
    begin
        op_dst <= dst;
        op_src <= src;
        sub    <= 3'd0;
        state  <= S_PUTR;
        ret_pc <= ret;
    end
endtask

task automatic call_score(input [13:0] dst, input b, input [7:0] ret);
    begin
        op_dst <= dst;
        op_b   <= b;
        op_i   <= 11'd0;
        first  <= 1'b0;
        sub    <= 3'd0;
        state  <= S_SCORE;
        ret_pc <= ret;
    end
endtask

localparam [7:0] PC_DONE = 8'hff;

task automatic begin_cmd(input [15:0] c);
    begin
        cmd   <= c;
        state <= S_PC;
        case (c[15:8])
            8'h00:   begin pc <= 8'h10; do_credit <= 1'b1; end
            8'h02:   pc <= 8'h20;
            8'h06:   pc <= 8'h30;
            8'h0e:   pc <= 8'h50;
            default: pc <= PC_DONE;
        endcase
    end
endtask

always @(posedge clk) begin
    wr <= 1'b0;

    if (frame_tick && prev_age != 2'd3) prev_age <= prev_age + 2'd1;

    case (state)
    S_IDLE: begin
        if (pend) begin
            pend <= 1'b0;
            begin_cmd(pend_cmd);
        end else if (start) begin
            begin_cmd(cmd_now);
        end
    end

    // Command programs.
    S_PC: begin
        case (pc)
        // insert coin / credits (0000, and 0e00 when the game is over)
        8'h10: if (in_game)            pc <= 8'h14;
               else if (credits == 0)  call_ptr(14'h001, 8'h11);
               else                    call_ptr(14'h049, 8'h12);
        8'h11: call_dma(14'h003, ptr, 11'h010, flicker, 8'h14);
        8'h12: call_dma(14'h04b, ptr, 11'h018, 1'b1, 8'h14);
        8'h14: if (!do_credit) pc <= PC_DONE;
               else call_ptr(14'h023, 8'h15);
        8'h15: call_dma(14'h025, ptr, 11'h010, 1'b1, 8'h16);
        8'h16: call_ptr(14'h045, 8'h17);
        8'h17: call_put(ptr, ( credits[7:4] != 0 ) ? { 4'h3, credits[7:4] } : 8'h20, 8'h18);
        8'h18: call_putr(ptr + 14'h400, 14'h047, 8'h19);
        8'h19: call_put(ptr + 14'h001, { 4'h3, credits[3:0] }, 8'h1a);
        8'h1a: call_putr(ptr + 14'h401, 14'h048, 8'h1b);
        8'h1b: if (in_game)            pc <= PC_DONE;
               else if (credits == 1)  call_ptr(14'h07b, 8'h1c);
               else if (credits > 1)   call_ptr(14'h0ad, 8'h1d);
               else                    pc <= PC_DONE;
        8'h1c: call_dma(14'h07d, ptr, 11'h018, flicker, PC_DONE);
        8'h1d: call_dma(14'h0af, ptr, 11'h018, flicker, PC_DONE);

        // 0200: fill or copy the whole screen; a repeat within a frame is ignored
        8'h20: begin
            in_game <= c0200[7];
            if (prev_valid && prev_cmd == c0200 && prev_age <= 2'd1) pc <= PC_DONE;
            else call_ptr(14'h330 + { 10'd0, c0200[2:0], 1'b0 }, 8'h21);
        end
        8'h21: begin
            prev_valid <= 1'b1;
            prev_cmd   <= c0200;
            prev_age   <= 2'd0;
            if (ptr[10:0] != 0) begin
                op_src <= ptr;
                sub    <= 3'd0;
                state  <= S_FILL;
                ret_pc <= PC_DONE;
            end else begin
                call_dma(ptr, 14'h000, 11'h400, 1'b1, PC_DONE);
            end
        end

        // 0600: service mode values
        8'h30: call_ptr(14'h1f5, 8'h31);
        8'h31: call_put(ptr, { 5'b00110, p[7][2:0] }, 8'h32);
        8'h32: call_ptr(14'h1f8, 8'h33);
        8'h33: call_dma(14'h1fa + ( p[7][5:4] * 14'h18 ), ptr, 11'd12, 1'b1, 8'h34);
        8'h34: call_ptr(14'h262, 8'h35);
        8'h35: call_dma(p[7][7] ? 14'h27c : 14'h264, ptr, 11'd12, 1'b1, 8'h36);
        8'h36: call_ptr(14'h294, 8'h37);
        8'h37: call_dma(p[7][6] ? 14'h2ae : 14'h296, ptr, 11'd12, 1'b1, 8'h38);
        8'h38: call_ptr(14'h2c6, 8'h39);
        8'h39: call_put(ptr, { 4'h3, p[15][7:4] }, 8'h3a);
        8'h3a: call_ptr(14'h2c9, 8'h3b);
        8'h3b: call_put(ptr, { 4'h3, p[15][3:0] }, 8'h3c);
        8'h3c: call_ptr(14'h2cc, 8'h3d);
        8'h3d: call_put(ptr, { 4'h3, p[16][7:4] }, 8'h3e);
        8'h3e: call_ptr(14'h2cf, 8'h3f);
        8'h3f: call_put(ptr, { 4'h3, p[16][3:0] }, 8'h40);
        8'h40: call_ptr(14'h2d2, 8'h41);
        8'h41: call_put(ptr, { 4'h3, p[17][7:4] }, 8'h42);
        8'h42: call_put(ptr + 14'h001, { 4'h3, p[17][3:0] }, 8'h43);
        8'h43: call_ptr(14'h2d6, 8'h44);
        8'h44: call_dma(is2p ? 14'h2f0 : 14'h2d8, ptr, 11'd12, 1'b1, 8'h45);
        8'h45: begin k <= 3'd0; call_ptr(14'h308, 8'h46); end
        8'h46: begin
            k <= k + 3'd1;
            call_dma(bit_sys ? 14'h316 : 14'h310, ptr + { 6'd0, k, 5'd0 }, 11'd3, 1'b1, ( k == 3'd4 ) ? 8'h47 : 8'h46);
        end
        8'h47: begin k <= 3'd0; call_ptr(14'h30a, 8'h48); end
        8'h48: begin
            k <= k + 3'd1;
            call_dma(bit_inp ? 14'h316 : 14'h310, ptr + { 6'd0, k, 5'd0 }, 11'd3, 1'b1, ( k == 3'd6 ) ? 8'h49 : 8'h48);
        end
        8'h49: begin k <= 3'd0; call_ptr(14'h30c, 8'h4a); end
        8'h4a: begin
            k <= k + 3'd1;
            call_dma(bit_d1 ? 14'h316 : 14'h310, ptr + { 6'd0, k, 5'd0 }, 11'd3, 1'b1, ( k == 3'd7 ) ? 8'h4b : 8'h4a);
        end
        8'h4b: begin k <= 3'd0; call_ptr(14'h30e, 8'h4c); end
        8'h4c: begin
            k <= k + 3'd1;
            call_dma(bit_d2 ? 14'h316 : 14'h310, ptr + { 6'd0, k, 5'd0 }, 11'd3, 1'b1, ( k == 3'd7 ) ? PC_DONE : 8'h4c);
        end

        // 0e00: Kozure gameplay text
        8'h50: call_ptr(14'h0df, 8'h51);
        8'h51: call_dma(14'h0e1, ptr, 11'd8, 1'b1, 8'h52);
        8'h52: call_ptr(14'h0fb, 8'h53);
        8'h53: call_dma(14'h0fd, ptr, 11'd8, ~c8[0], 8'h54);
        8'h54: call_ptr(14'h10d, 8'h55);
        8'h55: call_score(ptr, 1'b0, 8'h56);
        8'h56: if (c8[7]) call_ptr(14'h117, 8'h57);
               else       pc <= 8'h5a;
        8'h57: call_dma(14'h119, ptr, 11'd8, ~c8[1], 8'h58);
        8'h58: call_ptr(14'h129, 8'h59);
        8'h59: call_score(ptr, 1'b1, 8'h5a);
        8'h5a: if (c8[2]) pc <= PC_DONE;
               else       call_ptr(14'h133, 8'h5b);
        8'h5b: begin
            do_credit <= ( c8[4:3] == 2'b00 );
            call_dma(14'h135, ptr, 11'h010, 1'b1, 8'h10);
        end

        default: state <= S_IDLE;   // PC_DONE
        endcase
    end

    // ptr = { rom[a], rom[a+1] } & 0x3fff
    S_PTR: begin
        sub <= sub + 3'd1;
        case (sub)
        3'd0: rom_addr <= op_src;
        3'd1: rom_addr <= op_src + 14'd1;
        3'd2: ptr[13:8] <= rom_q[5:0];
        default: begin
            ptr[7:0] <= rom_q;
            pc       <= ret_pc;
            state    <= S_PC;
        end
        endcase
    end

    // for i < size, dst + i >= 18: vram[dst+i] = cond ? rom[src+i] : 0x20, vram[dst+i+0x400] = cond ? rom[src+size+i] : rom[0x13]
    S_DMA: begin
        case (sub)
        3'd0: begin                            // erase colour
            rom_addr <= 14'h013;
            sub      <= 3'd1;
        end
        3'd1: sub <= 3'd2;
        3'd2: begin
            op_attr <= rom_q;
            sub     <= 3'd3;
        end
        3'd3: begin
            if (op_i == op_size) begin
                pc    <= ret_pc;
                state <= S_PC;
            end else if (dma_pos < 14'd18) begin
                op_i <= op_i + 11'd1;
            end else begin
                rom_addr <= op_src + { 3'd0, op_i };
                sub      <= 3'd4;
            end
        end
        3'd4: begin
            rom_addr <= op_src + { 3'd0, op_size } + { 3'd0, op_i };
            sub      <= 3'd5;
        end
        3'd5: begin
            wr      <= 1'b1;
            wr_addr <= dma_pos[11:0];
            wr_data <= op_cond ? rom_q : 8'h20;
            sub     <= 3'd6;
        end
        default: begin
            wr      <= 1'b1;
            wr_addr <= dma_pos[11:0] + 12'h400;
            wr_data <= op_cond ? rom_q : op_attr;
            op_i    <= op_i + 11'd1;
            sub     <= 3'd3;
        end
        endcase
    end

    // for 18 <= i < 0x400: vram[i] = rom[src], vram[i+0x400] = rom[src+1]
    S_FILL: begin
        case (sub)
        3'd0: begin rom_addr <= op_src;          sub <= 3'd1; end
        3'd1: begin rom_addr <= op_src + 14'd1;  sub <= 3'd2; end
        3'd2: begin op_tile  <= rom_q;           sub <= 3'd3; end
        3'd3: begin op_attr  <= rom_q; op_i <= 11'd18; sub <= 3'd4; end
        3'd4: begin
            wr      <= 1'b1;
            wr_addr <= { 1'b0, op_i };
            wr_data <= op_tile;
            sub     <= 3'd5;
        end
        default: begin
            wr      <= 1'b1;
            wr_addr <= { 1'b0, op_i } + 12'h400;
            wr_data <= op_attr;
            op_i    <= op_i + 11'd1;
            if (op_i == 11'h3ff) begin
                pc    <= ret_pc;
                state <= S_PC;
            end else begin
                sub <= 3'd4;
            end
        end
        endcase
    end

    S_PUT: begin
        wr      <= 1'b1;
        wr_addr <= op_dst[11:0];
        wr_data <= op_tile;
        pc      <= ret_pc;
        state   <= S_PC;
    end

    // vram[dst] = rom[src]
    S_PUTR: begin
        case (sub)
        3'd0: begin rom_addr <= op_src; sub <= 3'd1; end
        3'd1: sub <= 3'd2;
        default: begin
            wr      <= 1'b1;
            wr_addr <= op_dst[11:0];
            wr_data <= rom_q;
            pc      <= ret_pc;
            state   <= S_PC;
        end
        endcase
    end

    // six score digits with leading blanks, then "00"; colours from rom[0x10f + b*0x1c + i]
    S_SCORE: begin
        case (sub)
        3'd0: begin
            rom_addr <= 14'h10f + ( op_b ? 14'h01c : 14'h000 ) + { 3'd0, op_i };
            sub      <= 3'd1;
        end
        3'd1: begin
            wr      <= 1'b1;
            wr_addr <= op_dst[11:0] + { 1'b0, op_i };
            if (op_i < 11'd6) begin
                wr_data <= ( first || score_nib != 0 ) ? { 4'h3, score_nib } : 8'h20;
                if (score_nib != 0) first <= 1'b1;
            end else if (op_i == 11'd6) begin
                wr_data <= first ? 8'h30 : 8'h20;
            end else begin
                wr_data <= 8'h30;
            end
            sub <= 3'd2;
        end
        default: begin
            wr      <= 1'b1;
            wr_addr <= op_dst[11:0] + { 1'b0, op_i } + 12'h400;
            wr_data <= rom_q;
            op_i    <= op_i + 11'd1;
            if (op_i == 11'd7) begin
                pc    <= ret_pc;
                state <= S_PC;
            end else begin
                sub <= 3'd0;
            end
        end
        endcase
    end

    default: state <= S_IDLE;
    endcase

    // a trigger while busy runs after the current command
    if (start && (state != S_IDLE || pend)) begin
        pend     <= 1'b1;
        pend_cmd <= cmd_now;
    end

    if (ss_wr) { in_game, prev_valid, prev_cmd, prev_age } <= ss_in;

    if (abort) begin
        state <= S_IDLE;
        pend  <= 1'b0;
    end

    if (reset) begin
        state      <= S_IDLE;
        pend       <= 1'b0;
        in_game    <= 1'b0;
        prev_valid <= 1'b0;
        prev_cmd   <= 8'd0;
        prev_age   <= 2'd0;
    end
end

endmodule

`default_nettype wire
