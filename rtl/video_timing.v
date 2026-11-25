
module video_timing
(
    input       clk,
    input       clk_pix,
    input       reset,

    input        h288,          // 288x224 picture (Legion / Crazy Climber 2 boards)
    input        dv,            // Direct Video: sys_top only shows lines VS_OFF+3 .. VS_ON-3
    input  signed [3:0] hs_offset,
    input  signed [3:0] vs_offset,

    input  signed [3:0] hs_width,
    input  signed [3:0] vs_width,

    output [8:0] hc,
    output [8:0] vc,

    output reg  hsync,
    output reg  vsync,

    output reg  hbl,
    output reg  vbl 
);

// 6MHz
wire [8:0] h_ofs = 0;
wire [8:0] HBL_START  = h288 ? 288+32 : 320 + 16;
wire [8:0] HBL_END    = h288 ? 32 : 16;
wire [8:0] HS_START   = HBL_START + 8;
wire [8:0] HS_END     = HBL_START + 40;
wire [8:0] HTOTAL     = 387 -1;

wire [8:0] v_ofs = 0;
wire [8:0] VBL_START  = h288 ? 240 : 256;
wire [8:0] VBL_END    = h288 ? 16 : 16;
wire [8:0] VS_START   = h288 ? 244 : 0;
wire [8:0] VS_END     = h288 ? 248 : 8;
wire [8:0] VTOTAL     = 262 ;

// Wraps a signed position into 0..last.
function [8:0] wrap;
    input signed [10:0] x;
    input        [8:0]  last;
    begin
        if ( x < 11'sd0 )
            wrap = x + $signed({2'b00, last}) + 11'sd1;
        else if ( x > $signed({2'b00, last}) )
            wrap = x - $signed({2'b00, last}) - 11'sd1;
        else
            wrap = x[8:0];
    end
endfunction

// Sync edges with the signed OSD adjustments; V-sync stays at least one line long.
wire signed [10:0] hs_on  = $signed({2'b00, HS_START}) + hs_offset;
wire signed [10:0] hs_off = $signed({2'b00, HS_END}) + hs_offset + hs_width;
wire signed [10:0] vs_len = $signed({2'b00, VS_END - VS_START}) + vs_width;
wire signed [10:0] vs_on  = $signed({2'b00, VS_START}) + vs_offset;

wire [8:0] HS_ON  = wrap( hs_on,  HTOTAL );
wire [8:0] HS_OFF = wrap( hs_off, HTOTAL );

// Direct Video: V-sync starts at VBL_START+2 or later and ends by VBL_END-3, so no active line falls outside
// sys_top's window. Starts inside the picture go to the nearer end of that range; the length is cut to fit.
wire [8:0] DV_FIRST = VBL_START + 9'd2;
wire [8:0] DV_W     = VBL_END - 9'd3 + 9'd263 - DV_FIRST;                 // range length, mod 263
wire [8:0] DV_MID   = ( VBL_END + VBL_START ) >> 1;

// V-sync edges are worked out over four registered stages (inputs only change on a core load or OSD change).
reg  [8:0] vs_pos_r, vs_len1_r;                                           // stage 1: wrapped start, length >= 1
reg  [8:0] vs_on_r, dv_r_on_r, vs_len1_r2;                                // stage 2: normal start, DV start offset
reg  [8:0] vs_on_r3, vs_off_a_r, dv_on_r, dv_len_r;                       // stage 3: normal end, DV start and length
reg  [8:0] vs_on_q, vs_off_q;                                             // stage 4: edges used by the counter

wire [9:0] dv_wrap  = { 1'b0, vs_pos_r } + 10'd263 - { 1'b0, DV_FIRST };
wire [8:0] dv_rel   = ( vs_pos_r >= DV_FIRST ) ? vs_pos_r - DV_FIRST : dv_wrap[8:0];
wire [8:0] dv_room  = DV_W - dv_r_on_r;

always @ (posedge clk) begin
    vs_pos_r   <= wrap( vs_on, VTOTAL );
    vs_len1_r  <= ( vs_len < 11'sd1 ) ? 9'd1 : vs_len[8:0];

    // V-sync starts no earlier than the first blank line, where HDMI and rotation begin a frame.
    vs_on_r    <= ( vs_pos_r >= VBL_END && vs_pos_r < VBL_START ) ? VBL_START : vs_pos_r;
    dv_r_on_r  <= ( dv_rel < DV_W ) ? dv_rel : ( vs_pos_r >= DV_MID ) ? 9'd0 : DV_W - 9'd1;
    vs_len1_r2 <= vs_len1_r;

    vs_on_r3   <= vs_on_r;
    vs_off_a_r <= wrap( $signed({2'b00, vs_on_r}) + $signed({2'b00, vs_len1_r2}), VTOTAL );
    dv_on_r    <= wrap( $signed({2'b00, DV_FIRST}) + $signed({2'b00, dv_r_on_r}), VTOTAL );
    dv_len_r   <= ( vs_len1_r2 > dv_room ) ? dv_room : vs_len1_r2;

    vs_on_q    <= dv ? dv_on_r : vs_on_r3;
    vs_off_q   <= dv ? wrap( $signed({2'b00, dv_on_r}) + $signed({2'b00, dv_len_r}), VTOTAL ) : vs_off_a_r;
end

reg [8:0] v;
reg [8:0] h;

assign vc = v - v_ofs;
assign hc = h - h_ofs;

always @ (posedge clk) begin
    if (reset) begin
        h <= 0;
        v <= 0;

        hbl <= 0;
        vbl <= 0;

        hsync <= 0;
        vsync <= 0;
    end else if ( clk_pix == 1 ) begin 
        // counter
        if (h == HTOTAL) begin
            h <= 0;
            v <= v + 1'd1;

            if ( v == VTOTAL ) begin
                v <= 0;
            end
        end else begin
            h <= h + 1'd1;
        end

        // h signals
        if ( h == HBL_START ) begin
            hbl <= 1;
        end else if ( h == HBL_END ) begin
            hbl <= 0;
        end

        // v signals
        if ( v == VBL_START ) begin
            vbl <= 1;
        end else if ( v == VBL_END ) begin
            vbl <= 0;
        end
   
        if ( v == vs_on_q ) begin
            vsync <= 1;
        end else if ( v == vs_off_q ) begin
            vsync <= 0;
        end

        if ( h == HS_ON ) begin
            hsync <= 1;
        end else if ( h == HS_OFF ) begin
            hsync <= 0;
        end
    end

end

endmodule


