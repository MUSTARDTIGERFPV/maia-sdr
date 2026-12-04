`timescale 1ns/100ps
// lte_ul: LTE uplink front end. ADC samples in, resource-grid records out (docs/fronthaul.md has the record format).
//
// Per OFDM symbol, exactly what srsRAN's srsran_ofdm_rx_sf() does for srsenb (freq_shift -0.5, rx_window_offset 0.5):
//   - FFT window: N samples starting w samples before the end of the cyclic prefix (w = round(0.5 * cp))
//   - half-subcarrier shift before the FFT: x[m] * exp(-j*pi*(m - w)/N), m = 0..N-1 within the window
//   - forward FFT (xfft, unscaled), then the window offset undone per bin: Y[k] * exp(j*2*pi*w*k/N)
//   - keep nre bins: k = dc .. dc+nre/2-1 (emitted first), then N-nre/2 .. N-1. The host swaps the two halves.
//   - block floating point per 12 bins (one PRB's worth in emission order): 8- or 16-bit mantissas + an exponent.
// Raw time-domain IQ of whole subframes goes out too, for the subframes in prach_mask (srsenb's PRACH detector works on
// time-domain samples), in 128-sample chunks.
//
// Scale: the FFT input is ADC * 16 (12-bit ADC), the output is cut to Y >> 3, so a bin value v = mant << exp equals
// 4096 * FFT(adc / 2048), i.e. the host divides by 4096 to get what srsenb would compute from float samples adc / 2048.
//
// The timebase (rx_cnt, subframe 0) starts at tb_start, from ofdm_mod's RUN command. Everything runs on clk (100 MHz);
// samples come in at the AD9361 rate through a clock-crossing FIFO, records go out through another one.
module lte_ul (
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 clk CLK" *)
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF s_axis:m_axis:fft_cfg:fft_in:fft_out, ASSOCIATED_RESET resetn:fft_aresetn" *)
    input             clk,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 resetn RST" *)
    (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
    input             resetn,
    input             enable,          // async (GPIO), synchronised here
    // ADC samples (RX1): {Q[15:0], I[15:0]}, 12-bit values sign-extended
    input      [31:0] s_axis_tdata,
    input             s_axis_tvalid,
    output            s_axis_tready,
    // records out
    output reg [63:0] m_axis_tdata,
    output reg        m_axis_tvalid,
    input             m_axis_tready,
    input      [10:0] ofifo_count,     // words in the output FIFO (write side)
    // timebase and configuration from ofdm_mod
    input             tb_start,
    input             tb_run,
    input             cfg_we,
    input      [7:0]  cfg_addr,
    input      [31:0] cfg_data,
    output reg [31:0] rx_cnt,
    input      [31:0] dl_late,
    input      [31:0] dl_starve,
    // xfft (forward, unscaled, natural order, no cyclic prefix, NFFT_MAX 2048)
    output reg [15:0] fft_cfg_tdata,
    output reg        fft_cfg_tvalid,
    input             fft_cfg_tready,
    output     [31:0] fft_in_tdata,    // {im, re}
    output            fft_in_tvalid,
    output            fft_in_tlast,
    input             fft_in_tready,
    input      [63:0] fft_out_tdata,   // {im[31:0], re[31:0]} (28-bit values, sign-extended)
    input             fft_out_tvalid,
    output            fft_out_tready,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 fft_aresetn RST" *)
    (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
    output reg        fft_aresetn      // the xfft is reset with the module and at every RUN
);
    localparam OFIFO_DEPTH = 1024;

    (* ASYNC_REG = "TRUE" *) reg [1:0] en_s = 2'b00;
    always @(posedge clk) en_s <= {en_s[0], enable};
    wire en = en_s[1];
    wire rst = !resetn || !en;
    assign s_axis_tready = 1'b1;       // never stalls the ADC side

    // ------------------------------------------------------------ configuration
    reg [3:0]  log2n;
    reg [10:0] nre;                    // 72 .. 1200, a multiple of 12
    reg [7:0]  cp0, cp1, w;
    reg        f_shift, f_dc, f_m8, f_rawall, f_fd;
    reg [9:0]  prach_mask;
    reg [7:0]  nblk;                   // PRB blocks per symbol: nre / 12
    reg        cfg_dirty;              // xfft needs (re)configuring
    always @(posedge clk) begin
        if (!resetn) begin
            log2n <= 4'd9; nre <= 11'd300; nblk <= 8'd25; cp0 <= 8'd40; cp1 <= 8'd36; w <= 8'd18;
            {f_fd, f_rawall, f_m8, f_dc, f_shift} <= 5'b00001; prach_mask <= 10'd0;
        end else if (cfg_we) begin
            case (cfg_addr)
            8'd0: log2n <= cfg_data[3:0];
            8'd1: begin nre <= cfg_data[10:0]; nblk <= cfg_data[10:0] / 12; end
            8'd2: cp0 <= cfg_data[7:0];
            8'd3: cp1 <= cfg_data[7:0];
            8'd4: w <= cfg_data[7:0];
            8'd5: {f_fd, f_rawall, f_m8, f_dc, f_shift} <= cfg_data[4:0];
            8'd6: prach_mask <= cfg_data[9:0];
            default: ;
            endcase
        end
    end
    wire [11:0] nfft = 12'd1 << log2n;
    wire [10:0] nhalf = nre >> 1;

    // ------------------------------------------------------------ input sequencer
    reg [3:0]  sym;                    // 0..13
    reg [11:0] t;                      // sample within the symbol, CP included
    reg [14:0] pos;                    // sample within the subframe
    reg [31:0] sf_cnt;                 // subframes since tb_start
    reg [3:0]  sf10;
    reg        raw_on;                 // this subframe goes out as raw samples
    reg        active;                 // tb_run seen, sequencer running
    wire [7:0]  cpl = (sym == 4'd0 || sym == 4'd7) ? cp0 : cp1;
    wire [11:0] symlen = {4'd0, cpl} + nfft;
    wire [11:0] wstart = {4'd0, cpl} - {4'd0, w};
    wire [11:0] m = t - wstart;
    wire        in_win = (t >= wstart) && (t < wstart + nfft);
    wire        smp = s_axis_tvalid && active;
    wire        sf_first = (pos == 15'd0);
    wire        raw_now = sf_first ? (f_rawall || prach_mask[sf10]) : raw_on;
    wire        last_in_sym = (t == symlen - 1'b1);
    wire        last_in_sf = last_in_sym && (sym == 4'd13);

    // error counters
    reg [15:0] e_fftin, e_raw, e_fd;   // FFT input FIFO overflow, raw FIFO overflow, FD record had no room

    // raw path: sample FIFO (1024) + chunk metadata FIFO (8)
    reg [63:0] rf_d [0:511];           // sample pairs
    reg [8:0]  rf_wp, rf_rp;
    reg [10:0] rf_n;                   // samples
    reg [31:0] rf_even;
    reg [31:0] rm_sf [0:7];
    reg [14:0] rm_pos [0:7];
    reg [31:0] rm_cnt [0:7];
    reg [2:0]  rm_wp, rm_rp;
    wire       raw_push = smp && raw_now && rf_n < 11'd1022;
    wire       raw_pop;                // two samples per output beat
    // frame metadata (FFT order)
    reg [31:0] fm_sf [0:3];
    reg [3:0]  fm_sym [0:3];
    reg [31:0] fm_cnt [0:3];
    reg [1:0]  fm_wp, fm_rp;
    wire       fm_pop;

    // rotation pipeline into the FFT input FIFO
    // FD on/off takes effect at a window start only: a frame cut in half would misalign every later xfft frame
    // (seen on hardware when FD was switched on mid-stream)
    reg         fd_on;
    wire        fd_now = (in_win && m == 12'd0) ? f_fd : fd_on;
    wire        win_smp = smp && fd_now && in_win;
    reg  [11:0] pa_j;                  // phase index (4096 per turn)
    reg         pa_v, pa_first, pa_last;
    reg  [15:0] pa_i, pa_q;
    always @(posedge clk) begin
        if (rst || tb_start) begin
            rx_cnt <= 32'd0; active <= 1'b0; sym <= 4'd0; t <= 12'd0; pos <= 15'd0; sf_cnt <= 32'd0; sf10 <= 4'd0;
            raw_on <= 1'b0; rf_wp <= 9'd0; rm_wp <= 3'd0; fm_wp <= 2'd0; pa_v <= 1'b0; fd_on <= 1'b0;
            e_raw <= 16'd0;
            if (tb_start) active <= 1'b1;
        end else begin
            if (s_axis_tvalid && tb_run) rx_cnt <= rx_cnt + 1'b1;
            pa_v <= 1'b0;
            if (smp) begin
                // raw
                if (sf_first) raw_on <= raw_now;
                if (raw_push) begin
                    if (pos[0]) begin rf_d[rf_wp] <= {s_axis_tdata, rf_even}; rf_wp <= rf_wp + 1'b1; end
                    else rf_even <= s_axis_tdata;
                    if (pos[6:0] == 7'd0) begin
                        rm_sf[rm_wp] <= sf_cnt; rm_pos[rm_wp] <= pos; rm_cnt[rm_wp] <= rx_cnt; rm_wp <= rm_wp + 1'b1;
                    end
                end else if (raw_now) e_raw <= e_raw + 1'b1;
                // FFT window
                if (in_win && m == 12'd0) fd_on <= f_fd;
                if (win_smp) begin
                    pa_v <= 1'b1; pa_i <= s_axis_tdata[15:0]; pa_q <= s_axis_tdata[31:16];
                    pa_first <= (m == 12'd0); pa_last <= (m == nfft - 1'b1);
                    // -pi*(m - w)/N  ->  index (w - m) * 2048 / N
                    pa_j <= f_shift ? (({4'd0, w} - m) << (4'd11 - log2n)) : 12'd0;
                    if (m == 12'd0) begin
                        fm_sf[fm_wp] <= sf_cnt; fm_sym[fm_wp] <= sym; fm_cnt[fm_wp] <= rx_cnt; fm_wp <= fm_wp + 1'b1;
                    end
                end
                // advance
                pos <= last_in_sf ? 15'd0 : pos + 1'b1;
                if (last_in_sym) begin
                    t <= 12'd0;
                    sym <= (sym == 4'd13) ? 4'd0 : sym + 1'b1;
                    if (sym == 4'd13) begin
                        sf_cnt <= sf_cnt + 1'b1;
                        sf10 <= (sf10 == 4'd9) ? 4'd0 : sf10 + 1'b1;
                    end
                end else
                    t <= t + 1'b1;
            end
        end
    end

    // stage b: ROM, stage c: multiply, stage d: round + FIFO
    wire [15:0] rom_c, rom_s;
    lte_cos_rom rom_pre (.clk(clk), .a0(pa_j), .a1(pa_j - 12'd1024), .d0(rom_c), .d1(rom_s));
    reg         pb_v, pb_first, pb_last, pc_v, pc_last, pc_first;
    reg  [15:0] pb_i, pb_q;
    reg  signed [31:0] pc_ii, pc_qs, pc_is, pc_qc;
    reg  signed [15:0] pc_i16, pc_q16;
    always @(posedge clk) begin
        pb_v <= pa_v && !rst; pb_first <= pa_first; pb_last <= pa_last; pb_i <= pa_i; pb_q <= pa_q;
        pc_v <= pb_v && !rst; pc_first <= pb_first; pc_last <= pb_last;
        pc_ii <= $signed(pb_i) * $signed(rom_c);
        pc_qs <= $signed(pb_q) * $signed(rom_s);
        pc_is <= $signed(pb_i) * $signed(rom_s);
        pc_qc <= $signed(pb_q) * $signed(rom_c);
        pc_i16 <= pb_i; pc_q16 <= pb_q;   // bypass: the rotation is skipped exactly when the shift is off
    end
    function [15:0] sat16(input signed [33:0] x);
        sat16 = (x > 34'sd32767) ? 16'h7FFF : (x < -34'sd32768) ? 16'h8000 : x[15:0];
    endfunction
    wire signed [33:0] rre = ($signed({{2{pc_ii[31]}}, pc_ii}) - $signed({{2{pc_qs[31]}}, pc_qs}) + 34'sd1024) >>> 11;
    wire signed [33:0] rim = ($signed({{2{pc_is[31]}}, pc_is}) + $signed({{2{pc_qc[31]}}, pc_qc}) + 34'sd1024) >>> 11;
    wire [15:0] d_re = f_shift ? sat16(rre) : {pc_i16[11:0], 4'd0};
    wire [15:0] d_im = f_shift ? sat16(rim) : {pc_q16[11:0], 4'd0};

    // FFT input FIFO (64): the FFT can stall briefly while records go out
    reg [32:0] qi_d [0:63];
    reg [5:0]  qi_wp, qi_rp;
    reg [6:0]  qi_n;
    wire       qi_push = pc_v && (qi_n < 7'd64);
    reg        cfg_done;
    assign fft_in_tvalid = (qi_n != 0) && cfg_done;
    assign fft_in_tdata = qi_d[qi_rp][31:0];
    assign fft_in_tlast = qi_d[qi_rp][32];
    wire       qi_pop = fft_in_tvalid && fft_in_tready;
    always @(posedge clk) begin
        if (rst || tb_start) begin
            qi_wp <= 6'd0; qi_rp <= 6'd0; qi_n <= 7'd0; e_fftin <= 16'd0;
        end else begin
            if (qi_push) begin qi_d[qi_wp] <= {pc_last, d_im, d_re}; qi_wp <= qi_wp + 1'b1; end
            else if (pc_v) e_fftin <= e_fftin + 1'b1;
            if (qi_pop) qi_rp <= qi_rp + 1'b1;
            qi_n <= qi_n + qi_push - qi_pop;
        end
    end
    // xfft: held in reset for 16 cycles at every RUN (no half frame from before survives), then configured:
    // NFFT [4:0], FWD_INV [8] = 1
    reg [4:0] frst;
    always @(posedge clk) begin
        if (rst || tb_start) begin
            frst <= 5'd16; fft_aresetn <= 1'b0; fft_cfg_tvalid <= 1'b0; cfg_done <= 1'b0;
        end else if (frst != 0) begin
            frst <= frst - 1'b1;
            if (frst == 5'd5) fft_aresetn <= 1'b1;
            if (frst == 5'd1) begin fft_cfg_tdata <= {7'd0, 1'b1, 4'd0, log2n}; fft_cfg_tvalid <= 1'b1; end
        end else if (fft_cfg_tvalid && fft_cfg_tready) begin
            fft_cfg_tvalid <= 1'b0; cfg_done <= 1'b1;
        end
    end

    // ------------------------------------------------------------ output side
    // record arbiter: FD (one per FFT frame), RAW (128-sample chunk), STAT (once per 10 subframes)
    // FD records are built by their own writer (fs) into fdq and go out whole: the FFT output, and with it the
    // record, is paced by the ADC (the pipelined xfft unloads frame k while frame k+1 loads), so a record written
    // straight to the output would hold it for a whole symbol and starve the raw chunks at 10 and 20 MHz.
    localparam O_IDLE = 0, O_FDOUT = 1, O_RAWH0 = 4, O_RAWH1 = 5, O_RAW = 6, O_ST = 7;
    localparam F_IDLE = 0, F_H0 = 1, F_H1 = 2, F_BIN = 3;
    reg  [2:0]  os;
    reg  [1:0]  fs;
    reg  [3:0]  ocnt;
    reg  [6:0]  rcnt;
    wire [6:0]  m_beats_per_blk = f_m8 ? 7'd3 : 7'd6;
    wire [10:0] trl_beats = ({3'd0, nblk} + 11'd7) >> 3;
    wire [15:0] fd_beats = {9'd0, m_beats_per_blk} * {8'd0, nblk} + {5'd0, trl_beats};   // after the 2 header beats
    wire [10:0] room = OFIFO_DEPTH[10:0] - ofifo_count;
    wire        rawready = (rm_wp != rm_rp) && (rf_n >= 11'd128);
    wire        fdready = fft_out_tvalid && (fm_wp != fm_rp);
    reg         st_pend;
    reg  [31:0] st_sf, st_cnt;
    // FD bin pipeline
    reg  [11:0] k;                     // FFT output bin
    reg  [11:0] kj;                    // post-rotation phase index (w*k*4096/N)
    wire        fd_take = (fs == F_BIN) && fft_out_tvalid;  // no back-pressure inside a record (room checked)
    assign fft_out_tready = fd_take;
    wire        k_sel = ((k >= {1'b0, f_dc}) && (k < {1'b0, f_dc} + {1'b0, nhalf})) || (k >= nfft - {1'b0, nhalf});
    // post rotation
    wire [15:0] rom2_c, rom2_s;
    lte_cos_rom rom_post (.clk(clk), .a0(kj), .a1(kj - 12'd1024), .d0(rom2_c), .d1(rom2_s));
    reg         q1_v, q2_v, q3_v, q1_last, q2_last, q3_last;
    reg  signed [24:0] q1_re, q1_im, q2_re, q2_im;
    reg  signed [40:0] q2_rc, q2_is, q2_rs, q2_ic;
    reg  signed [24:0] q3_re, q3_im;
    reg  [10:0] sel_n;                 // selected bins so far in this frame
    wire        last_bin = (k == nfft - 1'b1);
    function [24:0] sat25(input signed [42:0] x);
        sat25 = (x > 43'sd16777215) ? 25'h0FFFFFF : (x < -43'sd16777216) ? 25'h1000000 : x[24:0];
    endfunction
    wire signed [42:0] z_re = ($signed({{2{q2_rc[40]}}, q2_rc}) - $signed({{2{q2_is[40]}}, q2_is}) + 43'sd16384) >>> 15;
    wire signed [42:0] z_im = ($signed({{2{q2_rs[40]}}, q2_rs}) + $signed({{2{q2_ic[40]}}, q2_ic}) + 43'sd16384) >>> 15;
    reg  signed [24:0] q2b_re, q2b_im;
    always @(posedge clk) begin
        if (rst || tb_start) begin
            q1_v <= 1'b0; q2_v <= 1'b0; q3_v <= 1'b0;
        end else begin
            // q1: bin selected, Y >> 3, ROM address registered (kj)
            q1_v <= fd_take && k_sel; q1_last <= fd_take && last_bin;
            q1_re <= fft_out_tdata[27:3]; q1_im <= fft_out_tdata[59:35];
            // q2: multiply (ROM data valid now)
            q2_v <= q1_v; q2_last <= q1_last;
            q2_rc <= q1_re * $signed(rom2_c); q2_is <= q1_im * $signed(rom2_s);
            q2_rs <= q1_re * $signed(rom2_s); q2_ic <= q1_im * $signed(rom2_c);
            q2b_re <= q1_re; q2b_im <= q1_im;
            // q3: round, saturate (or bypass when w = 0)
            q3_v <= q2_v; q3_last <= q2_last;
            q3_re <= (w == 8'd0) ? q2b_re : sat25(z_re);
            q3_im <= (w == 8'd0) ? q2b_im : sat25(z_im);
        end
    end
    // k / kj counters: kj is the ROM address for the bin being taken this cycle
    wire [11:0] kstep = {4'd0, w} << (4'd12 - log2n);
    always @(posedge clk) begin
        if (rst || tb_start || fs != F_BIN) begin
            k <= 12'd0; kj <= 12'd0;
        end else if (fd_take) begin
            k <= last_bin ? 12'd0 : k + 1'b1;
            kj <= last_bin ? 12'd0 : kj + kstep;
        end
    end
    // The ROM has one cycle of latency, so the address must lead the data by one: present kj for the bin in the
    // input register. q1 latches the bin taken this cycle and the ROM output for kj of this cycle appears next cycle,
    // which is when q2 multiplies q1. That lines up.

    // block floating point: two banks of 12 bins
    reg  signed [24:0] bk_re [0:31];     // bank b at 16*b, 12 used
    reg  signed [24:0] bk_im [0:31];
    reg         bw_bank;               // bank being written
    reg  [3:0]  bw_i;
    reg  [24:0] bw_or;                 // magnitude OR of the block being written
    reg  [4:0]  be_exp;                // exponent of the block being read
    reg         br_bank, br_act;
    reg  [3:0]  br_i;
    reg  [7:0]  blk_w, blk_r;          // blocks written / read in this frame
    reg  [4:0]  exps [0:127];
    function [4:0] bitlen(input [24:0] x);
        integer b;
        begin
            bitlen = 0;
            for (b = 0; b < 25; b = b + 1) if (x[b]) bitlen = b + 1;
        end
    endfunction
    wire [24:0] mag_re = q3_re ^ {25{q3_re[24]}};
    wire [24:0] mag_im = q3_im ^ {25{q3_im[24]}};
    wire [24:0] blk_or = bw_or | mag_re | mag_im;
    wire [4:0]  bl = bitlen(blk_or);
    wire [4:0]  mw1 = f_m8 ? 5'd7 : 5'd15;   // mantissa bits - 1
    wire [4:0]  blk_exp = (bl > mw1) ? bl - mw1 : 5'd0;
    wire        blk_done = q3_v && (bw_i == 4'd11);
    always @(posedge clk) begin
        if (rst || tb_start || fs == F_IDLE) begin
            bw_bank <= 1'b0; bw_i <= 4'd0; bw_or <= 25'd0; blk_w <= 8'd0;
        end else if (q3_v) begin
            bk_re[{bw_bank, 4'd0} + bw_i] <= q3_re; bk_im[{bw_bank, 4'd0} + bw_i] <= q3_im;
            if (blk_done) begin
                exps[blk_w[6:0]] <= blk_exp;
                bw_i <= 4'd0; bw_or <= 25'd0; bw_bank <= !bw_bank; blk_w <= blk_w + 1'b1;
            end else begin
                bw_i <= bw_i + 1'b1; bw_or <= blk_or;
            end
        end
    end
    // read side: one bin per cycle, starts when a block completes (the next block fills the other bank meanwhile)
    function [15:0] quant(input signed [24:0] x, input [4:0] e, input m8);
        reg signed [25:0] r;
        begin
            // both arms signed: an unsigned arm makes the whole ?: unsigned and >>> a logical shift (simulation)
            r = (e == 5'd0) ? $signed({x[24], x}) : (($signed({x[24], x}) + (26'sd1 <<< (e - 1'b1))) >>> e);
            if (m8) quant = (r > 26'sd127) ? 16'h007F : (r < -26'sd128) ? 16'hFF80 : {{8{r[7]}}, r[7:0]};
            else    quant = (r > 26'sd32767) ? 16'h7FFF : (r < -26'sd32768) ? 16'h8000 : r[15:0];
        end
    endfunction
    wire [4:0]  rd_addr = {br_bank, 4'd0} + br_i;
    // r1: the bin read from its bank (registered, for timing), r2: quantised and packed
    reg         r1_v;
    reg  signed [24:0] r1_re, r1_im;
    reg  [4:0]  r1_e;
    wire [15:0] qre = quant(r1_re, r1_e, f_m8);
    wire [15:0] qim = quant(r1_im, r1_e, f_m8);
    // packer: 8-bit mode 4 bins/beat ({Q,I} bytes), 16-bit mode 2 bins/beat ({Q,I} halfwords)
    reg  [63:0] pk;
    reg  [1:0]  pk_n;
    reg         pk_v;                  // pk holds a full beat this cycle
    reg  [63:0] pk_out;
    always @(posedge clk) begin
        pk_v <= 1'b0;
        r1_v <= 1'b0;
        if (rst || tb_start || fs == F_IDLE) begin
            br_act <= 1'b0; br_bank <= 1'b0; br_i <= 4'd0; blk_r <= 8'd0; pk_n <= 2'd0;
        end else begin
            if (r1_v) begin
                if (f_m8) begin
                    pk[{pk_n, 4'd0} +: 16] <= {qim[7:0], qre[7:0]};
                    pk_n <= pk_n + 1'b1;
                    if (pk_n == 2'd3) begin pk_v <= 1'b1; pk_out <= {qim[7:0], qre[7:0], pk[47:0]}; end
                end else begin
                    pk[{pk_n[0], 5'd0} +: 32] <= {qim, qre};
                    pk_n <= {1'b0, !pk_n[0]};
                    if (pk_n[0]) begin pk_v <= 1'b1; pk_out <= {qim, qre, pk[31:0]}; end
                end
            end
            if (blk_done && !br_act) begin
                br_act <= 1'b1; br_bank <= bw_bank; br_i <= 4'd0; be_exp <= blk_exp;
            end else if (br_act) begin
                r1_v <= 1'b1; r1_re <= bk_re[rd_addr]; r1_im <= bk_im[rd_addr]; r1_e <= be_exp;
                if (br_i == 4'd11) begin
                    blk_r <= blk_r + 1'b1;
                    // a block that completed while this one was being read starts right away
                    if (blk_done) begin br_bank <= bw_bank; br_i <= 4'd0; be_exp <= blk_exp; end
                    else br_act <= 1'b0;
                end else
                    br_i <= br_i + 1'b1;
            end
        end
    end
    // (a block can complete while another is being read only if bins arrive faster than one per cycle, which they
    // cannot: block k+1 needs 12 cycles to fill while block k takes 12 to read. The case above keeps it safe anyway.)

    // record emission
    reg  [15:0] beats_left;
    reg  [10:0] trl_i;
    reg  [31:0] fd_sf, fd_cnt;
    reg  [3:0]  fd_sym;
    // fdq: FD records, built by the writer below, read out whole by the arbiter
    localparam FDQ = 2048;
    (* ram_style = "block" *) reg [63:0] fdq [0:FDQ-1];
    reg  [10:0] fq_wa, fq_ra;
    reg  [11:0] fq_n;                  // beats in fdq, complete records or not
    reg  [2:0]  fd_full;               // complete records waiting
    reg         fdq_we, fd_done_d;
    reg  [63:0] fdq_wd;
    wire [11:0] fd_len = fd_beats[11:0] + 12'd2;
    wire        fdq_room = (FDQ - fq_n) >= ({1'b0, fd_len} + 13'd8);
    assign fm_pop = (fs == F_IDLE) && fdready && fdq_room;
    wire       fd_go = (os == O_IDLE) && (fd_full != 0) && (room >= fd_len[10:0] + 11'd4);
    wire       raw_go = (os == O_IDLE) && !fd_go && rawready && (room >= 11'd70);
    wire       st_go = (os == O_IDLE) && !fd_go && !raw_go && st_pend && (room >= 11'd8);
    reg  [11:0] fo_left;               // beats of the record being copied out
    reg         fo_v;
    reg  [63:0] fo_d;
    wire        fo_rd = (os == O_FDOUT) && (fo_left != 0);
    always @(posedge clk) fo_d <= fdq[fq_ra];        // BRAM read: data for the address of the previous cycle
    always @(posedge clk) if (fdq_we) fdq[fq_wa] <= fdq_wd;
    always @(posedge clk) begin
        if (rst || tb_start) begin
            fq_wa <= 11'd0; fq_ra <= 11'd0; fq_n <= 12'd0; fd_full <= 3'd0; fo_v <= 1'b0;
        end else begin
            if (fdq_we) fq_wa <= fq_wa + 1'b1;
            if (fo_rd) fq_ra <= fq_ra + 1'b1;
            fq_n <= fq_n + fdq_we - fo_rd;
            fo_v <= fo_rd;
            fd_full <= fd_full + fd_done_d - fd_go;
        end
    end
    // the writer: header, payload beats from the packer, exponent trailer
    always @(posedge clk) begin
        fdq_we <= 1'b0; fd_done_d <= 1'b0;
        if (rst || tb_start) begin
            fs <= F_IDLE; fm_rp <= 2'd0; e_fd <= 16'd0;
        end else begin
            case (fs)
            F_IDLE: begin
                if (fdready && !fdq_room) e_fd <= e_fd + 1'b1;
                if (fm_pop) begin
                    fd_sf <= fm_sf[fm_rp]; fd_sym <= fm_sym[fm_rp]; fd_cnt <= fm_cnt[fm_rp]; fm_rp <= fm_rp + 1'b1;
                    fs <= F_H0;
                end
            end
            F_H0: begin
                fdq_wd <= {fd_sf, 8'hA5, 4'd1, fd_sym, fd_beats}; fdq_we <= 1'b1; fs <= F_H1;
            end
            F_H1: begin
                // fmt[31:28] (0: 16-bit mantissas, 1: 8-bit), nre[27:16], [15:0] = 0
                fdq_wd <= {fd_cnt, 3'd0, f_m8, 1'b0, nre, 16'd0}; fdq_we <= 1'b1; fs <= F_BIN;
                beats_left <= fd_beats; trl_i <= 11'd0;
            end
            F_BIN: begin
                if (pk_v) begin fdq_wd <= pk_out; fdq_we <= 1'b1; beats_left <= beats_left - 1'b1; end
                else if (blk_r == nblk && !br_act && !r1_v && beats_left != 0) begin
                    fdq_wd <= trl_word; fdq_we <= 1'b1; beats_left <= beats_left - 1'b1; trl_i <= trl_i + 1'b1;
                end
                if (beats_left == 0 && !q1_v && !q2_v && !q3_v && !br_act && !r1_v) begin
                    fs <= F_IDLE; fd_done_d <= 1'b1;   // the last beat is written this cycle; readable next
                end
            end
            default: fs <= F_IDLE;
            endcase
        end
    end
    // exponent trailer beat trl_i: blocks 8*trl_i .. +7, one byte each, zero past the last block
    reg  [63:0] trl_word;
    integer tb;
    always @(*) begin
        for (tb = 0; tb < 8; tb = tb + 1)
            trl_word[8 * tb +: 8] = ({trl_i[3:0], tb[2:0]} < {1'b0, nblk[6:0]}) ? {3'd0, exps[{trl_i[3:0], tb[2:0]}]} : 8'd0;
    end
    assign raw_pop = (os == O_RAW) && (rcnt != 7'd0);
    always @(posedge clk) begin
        m_axis_tvalid <= 1'b0;
        if (rst || tb_start) begin
            os <= O_IDLE; rm_rp <= 3'd0; rf_rp <= 9'd0; st_pend <= 1'b0;
        end else begin
            // status once per 10 subframes, snapshot at subframe 0
            if (smp && sf_first && sf10 == 4'd0) begin st_pend <= 1'b1; st_sf <= sf_cnt; st_cnt <= rx_cnt; end
            case (os)
            O_IDLE: begin
                if (fd_go) begin os <= O_FDOUT; fo_left <= fd_len; end
                else if (raw_go) os <= O_RAWH0;
                else if (st_go) os <= O_ST;
            end
            O_FDOUT: begin
                // a complete record from fdq, one beat per cycle (read address this cycle, data next)
                if (fo_rd) fo_left <= fo_left - 1'b1;
                if (fo_v) begin m_axis_tdata <= fo_d; m_axis_tvalid <= 1'b1; end
                if (fo_left == 0 && !fo_v) os <= O_IDLE;
            end
            O_RAWH0: begin
                m_axis_tdata <= {rm_sf[rm_rp], 8'hA5, 4'd2, 4'd0, 16'd64};
                m_axis_tvalid <= 1'b1; os <= O_RAWH1;
            end
            O_RAWH1: begin
                m_axis_tdata <= {rm_cnt[rm_rp], 17'd0, rm_pos[rm_rp]};
                m_axis_tvalid <= 1'b1; os <= O_RAW; rcnt <= 7'd64; rm_rp <= rm_rp + 1'b1;
            end
            O_RAW: begin
                if (rcnt != 0) begin
                    m_axis_tdata <= rf_d[rf_rp]; m_axis_tvalid <= 1'b1;
                    rf_rp <= rf_rp + 1'b1; rcnt <= rcnt - 1'b1;
                end else os <= O_IDLE;
            end
            O_ST: begin
                case (ocnt)
                4'd0: m_axis_tdata <= {st_sf, 8'hA5, 4'd3, 4'd0, 16'd3};
                4'd1: m_axis_tdata <= {st_cnt, dl_late};
                4'd2: m_axis_tdata <= {dl_starve, e_fd, e_raw};
                default: m_axis_tdata <= {16'd0, e_fftin, 32'd0};
                endcase
                m_axis_tvalid <= 1'b1;
                if (ocnt == 4'd3) begin os <= O_IDLE; st_pend <= 1'b0; end
            end
            default: os <= O_IDLE;
            endcase
        end
    end
    always @(posedge clk) begin
        if (rst || tb_start || os != O_ST) ocnt <= 4'd0;
        else ocnt <= ocnt + 1'b1;
    end
    // raw FIFO occupancy
    always @(posedge clk) begin
        if (rst || tb_start) rf_n <= 11'd0;
        else rf_n <= rf_n + raw_push - (raw_pop ? 11'd2 : 11'd0);
    end
endmodule

// lte_rx_mux: in front of the ADC DMA's FIFO write port (AD9361 divided clock). enable = 0: cpack -> DMA untouched.
// enable = 1: the LTE record stream goes to the DMA instead. The DMA has no back-pressure; the record FIFO is always
// drained (records the DMA drops between buffers are lost, the host resyncs on the record headers).
module lte_rx_mux (
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 clk CLK" *)
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF s_axis" *)
    input         clk,
    input         enable,
    input         cp_en,
    input  [63:0] cp_data,
    output        cp_ovf,
    input  [63:0] s_axis_tdata,
    input         s_axis_tvalid,
    output        s_axis_tready,
    output        dma_en,
    output [63:0] dma_data,
    input         dma_ovf
);
    (* ASYNC_REG = "TRUE" *) reg [1:0] en_s = 2'b00;
    always @(posedge clk) en_s <= {en_s[0], enable};
    wire en = en_s[1];
    assign s_axis_tready = 1'b1;
    assign dma_en   = en ? s_axis_tvalid : cp_en;
    assign dma_data = en ? s_axis_tdata : cp_data;
    assign cp_ovf   = en ? 1'b0 : dma_ovf;
endmodule
