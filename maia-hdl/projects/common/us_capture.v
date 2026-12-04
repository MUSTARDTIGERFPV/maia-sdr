`timescale 1ns/100ps
// us_capture: DOCSIS upstream capture for the PlutoSky CMTS (docs/fpga_interface.md).
//
//   ADC RX1 {Q, I} (via a clock-crossing FIFO) -> timebase tick to j83b_mod -> half-band decimate by 2 (19 taps)
//   -> sample FIFO -> capture windows (from WIN commands, 64-entry FIFO) -> SAMPLES records (<= 256 samples,
//   4 record buffers) + STATUS records every STATUS_PERIOD ADC samples + optional idle fill beats
//   -> m_axis (64-bit records) -> clock-crossing FIFO -> docsis_rx_mux -> RX DMA
//
// Timestamps: ADC sample n (n = 0 is the first sample after RUN) has ts n * TS_INC (32.32, from j83b_mod). The
// decimated sample computed when ADC sample j (odd) arrives is centred on ADC sample j - 9 (the filter's group delay)
// and carries that sample's timestamp, so decimated sample m sits at ts (2m - 8) * TS_INC.
// Output units: ADC value * 16 (a 12-bit ADC's full scale +-2048 maps to +-32768), saturated to int16. 8-bit records
// carry sat8((v + 128) >> 8).
//
// enable (DAC GPIO bit 11) = 0: held in reset; docsis_rx_mux passes the normal RX stream through.
module us_capture (
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 clk CLK" *)
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF s_axis:m_axis, ASSOCIATED_RESET resetn" *)
    input             clk,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 resetn RST" *)
    (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
    input             resetn,
    input             enable,
    // ADC samples: {Q[15:0], I[15:0]}
    input      [31:0] s_axis_tdata,
    input             s_axis_tvalid,
    output            s_axis_tready,
    // records out
    output     [63:0] m_axis_tdata,
    output            m_axis_tvalid,
    input             m_axis_tready,
    input      [10:0] ofifo_count,     // beats in the output clock-crossing FIFO (write side)
    // timebase (j83b_mod)
    output            adc_tick,
    input             tb_start,
    input             tb_run,
    input      [31:0] ts_int,
    input      [31:0] ts_frac,
    // side bus (j83b_mod)
    input             cfg_we,
    input      [7:0]  cfg_addr,
    input      [31:0] cfg_data,
    input             win_we,
    input      [7:0]  win_id,
    input      [31:0] win_start,
    input      [31:0] win_len,
    input      [31:0] st_sent,
    input      [31:0] st_underruns,
    input      [31:0] st_fifo_fill
);
    localparam OFIFO_DEPTH = 1024;
    reg        emit_drop;             // emitter: no room, the oldest record is dropped
    reg        st_taken;              // emitter: a STATUS record starts
    reg        fill_now;              // emitter: an idle fill beat
    reg  [8:0] nsmp;                  // emitter: samples in the oldest closed buffer (registered)
    (* ASYNC_REG = "TRUE" *) reg [1:0] en_s = 2'b00;
    always @(posedge clk) en_s <= {en_s[0], enable};
    wire en = en_s[1];
    reg  rst = 1'b1;
    always @(posedge clk) rst <= !resetn || !en;
    assign s_axis_tready = 1'b1;

    // ------------------------------------------------------------ registers
    reg        f_8bit;
    reg [31:0] r_tsinc, r_period, r_fill;
    reg [35:0] gd;                     // 9 * TS_INC
    always @(posedge clk) begin
        if (rst) begin
            f_8bit <= 1'b0; r_tsinc <= 32'd2051122169; r_period <= 32'd214421; r_fill <= 32'd0;
        end else if (cfg_we) begin
            case (cfg_addr)
            8'd2: f_8bit <= cfg_data[3];
            8'd4: r_tsinc <= cfg_data;
            8'd6: r_period <= cfg_data;
            8'd7: r_fill <= cfg_data;
            default: ;
            endcase
        end
        gd <= {r_tsinc, 3'b000} + {4'd0, r_tsinc};
    end

    // ------------------------------------------------------------ tick, half-band decimator
    assign adc_tick = !rst && s_axis_tvalid && tb_run && !tb_start;
    wire signed [15:0] in_i = s_axis_tdata[15:0];
    wire signed [15:0] in_q = s_axis_tdata[31:16];
    reg  signed [15:0] di [0:17];       // previous samples, di[0] newest
    reg  signed [15:0] dq [0:17];
    reg         par;                    // index parity of the next sample
    integer k;
    // the delay line as it is after this sample: e[0] = input, e[k] = d[k-1]
    function signed [16:0] pair(input signed [15:0] a, input signed [15:0] b);
        pair = a + b;
    endfunction
    wire signed [16:0] pi0 = pair(in_i, di[17]);   // taps 0, 18: 300
    wire signed [16:0] pi1 = pair(di[1], di[15]);  // taps 2, 16: -1367
    wire signed [16:0] pi2 = pair(di[3], di[13]);  // taps 4, 14: 4126
    wire signed [16:0] pi3 = pair(di[5], di[11]);  // taps 6, 12: -10890
    wire signed [16:0] pi4 = pair(di[7], di[9]);   // taps 8, 10: 40610
    wire signed [16:0] pq0 = pair(in_q, dq[17]);
    wire signed [16:0] pq1 = pair(dq[1], dq[15]);
    wire signed [16:0] pq2 = pair(dq[3], dq[13]);
    wire signed [16:0] pq3 = pair(dq[5], dq[11]);
    wire signed [16:0] pq4 = pair(dq[7], dq[9]);
    reg  signed [16:0] hi0, hi1, hi2, hi3, hi4, hq0, hq1, hq2, hq3, hq4;
    reg  signed [15:0] hci, hcq;        // centre tap (65536)
    reg  [63:0] h_ts;
    reg         h1, h2, h3;
    reg  signed [34:0] mi0, mi1, mi2, mi3, mi4, mq0, mq1, mq2, mq3, mq4, mci, mcq;
    reg  signed [34:0] si, sq;
    reg  [63:0] h2_ts, h3_ts;
    function [15:0] sat_hb(input signed [34:0] x);
        reg signed [34:0] y;
        begin
            y = (x + 35'sd4096) >>> 13;
            if (y > 35'sd32767) sat_hb = 16'h7FFF;
            else if (y < -35'sd32768) sat_hb = 16'h8000;
            else sat_hb = y[15:0];
        end
    endfunction
    always @(posedge clk) begin
        h1 <= 1'b0;
        if (rst || tb_start) begin
            for (k = 0; k < 18; k = k + 1) begin di[k] <= 16'sd0; dq[k] <= 16'sd0; end
            par <= 1'b0;
        end else if (adc_tick) begin
            for (k = 17; k > 0; k = k - 1) begin di[k] <= di[k - 1]; dq[k] <= dq[k - 1]; end
            di[0] <= in_i; dq[0] <= in_q;
            par <= !par;
            if (par) begin                  // odd sample: an output
                h1 <= 1'b1;
                hi0 <= pi0; hi1 <= pi1; hi2 <= pi2; hi3 <= pi3; hi4 <= pi4;
                hq0 <= pq0; hq1 <= pq1; hq2 <= pq2; hq3 <= pq3; hq4 <= pq4;
                hci <= di[8]; hcq <= dq[8];  // tap 9
                h_ts <= {ts_int, ts_frac} - {28'd0, gd};
            end
        end
    end
    always @(posedge clk) begin
        h2 <= h1; h3 <= h2;
        mi0 <= hi0 * 35'sd300; mi1 <= hi1 * -35'sd1367; mi2 <= hi2 * 35'sd4126; mi3 <= hi3 * -35'sd10890;
        mi4 <= hi4 * 35'sd40610; mci <= hci * 35'sd65536;
        mq0 <= hq0 * 35'sd300; mq1 <= hq1 * -35'sd1367; mq2 <= hq2 * 35'sd4126; mq3 <= hq3 * -35'sd10890;
        mq4 <= hq4 * 35'sd40610; mcq <= hcq * 35'sd65536;
        h2_ts <= h_ts;
        si <= mi0 + mi1 + mi2 + mi3 + mi4 + mci;
        sq <= mq0 + mq1 + mq2 + mq3 + mq4 + mcq;
        h3_ts <= h2_ts;
    end

    // ------------------------------------------------------------ decimated sample FIFO (32)
    reg [95:0] df_d [0:31];
    reg [4:0]  df_wp, df_rp;
    reg [5:0]  df_n;
    wire       df_pop;
    wire       df_push = h3 && (df_n != 6'd32);
    reg [31:0] samples_dropped;
    wire       sd_inc_df = h3 && (df_n == 6'd32);
    always @(posedge clk) begin
        if (rst) begin
            df_wp <= 5'd0; df_rp <= 5'd0; df_n <= 6'd0;
        end else begin
            if (df_push) begin df_d[df_wp] <= {h3_ts, sat_hb(sq), sat_hb(si)}; df_wp <= df_wp + 1'b1; end
            if (df_pop) df_rp <= df_rp + 1'b1;
            df_n <= df_n + df_push - df_pop;
        end
    end
    wire [95:0] dh = df_d[df_rp];
    wire [31:0] d_iq = dh[31:0];
    wire [31:0] d_tsf = dh[63:32];
    wire [31:0] d_tsi = dh[95:64];

    // ------------------------------------------------------------ window FIFO (64)
    reg [71:0] wf_d [0:63];
    reg [5:0]  wf_wp, wf_rp;
    reg [6:0]  wf_n;
    wire       wf_pop;
    reg [31:0] windows_dropped;
    wire       wf_push = win_we && (wf_n != 7'd64);
    always @(posedge clk) begin
        if (rst) begin
            wf_wp <= 6'd0; wf_rp <= 6'd0; wf_n <= 7'd0;
        end else begin
            if (wf_push) begin wf_d[wf_wp] <= {win_id, win_start, win_len}; wf_wp <= wf_wp + 1'b1; end
            if (wf_pop) wf_rp <= wf_rp + 1'b1;
            wf_n <= wf_n + wf_push - wf_pop;
        end
    end
    wire [71:0] wh = wf_d[wf_rp];

    // ------------------------------------------------------------ record buffers: 4 x 256 samples
    reg [31:0] bk_ram [0:1023];
    reg        bk_we;
    reg [9:0]  bk_wa, bk_ra;
    reg [31:0] bk_wd, bk_q;
    always @(posedge clk) begin
        if (bk_we) bk_ram[bk_wa] <= bk_wd;
        bk_q <= bk_ram[bk_ra];
    end
    reg [8:0]  bk_n [0:3];
    reg [7:0]  bk_id [0:3];
    reg [7:0]  bk_fl [0:3];
    reg [15:0] bk_seq [0:3];
    reg [31:0] bk_tsi [0:3];
    reg [31:0] bk_tsf [0:3];
    reg [7:0]  bk_x [0:3];             // XOR of the stored sample bytes (for the header check byte)
    reg        r_8;                    // the open buffer holds 8-bit samples
    function [7:0] x4(input [31:0] v);
        x4 = v[31:24] ^ v[23:16] ^ v[15:8] ^ v[7:0];
    endfunction
    reg [1:0]  eb;                     // oldest closed buffer (emitter)
    reg [2:0]  bq_n;                   // closed buffers
    wire       bq_release;

    // ------------------------------------------------------------ window processor
    reg        w_act, w_started, w_late;
    reg [7:0]  w_id;
    reg [31:0] w_start, w_len;
    reg [15:0] w_seq;
    reg        r_open;                 // a buffer is being filled
    reg [1:0]  fb;                     // buffer being filled
    reg [8:0]  r_n;
    reg        r_first;
    wire [31:0] dd = d_tsi - w_start;
    // the window comparison is registered (timing): ev = before_r / inside_r / dnz_r describe the current head sample
    // and window; every action clears ev for a cycle
    reg         before, inside, dnz, ev;
    // close the open buffer: hand it to the emitter
    wire        can_open = !r_open && (bq_n != 3'd4);
    wire        wstate = !ev;
    reg         close_now, close_last, push_now, open_now, drop_now;
    always @* begin
        close_now = 1'b0; close_last = 1'b0; push_now = 1'b0; open_now = 1'b0; drop_now = 1'b0;
        if (df_n != 6'd0 && w_act && !wstate) begin
            if (!before && !inside && w_started && r_open) begin close_now = 1'b1; close_last = 1'b1; end
            else if (inside) begin
                if (r_open && r_n == 9'd256) close_now = 1'b1;           // full: close it, the sample goes next
                else if (r_open) push_now = 1'b1;
                else if (bq_n != 3'd4) open_now = 1'b1;               // opens and takes the sample
                else drop_now = 1'b1;
            end
        end
    end
    assign df_pop = (df_n != 6'd0) && !wstate &&
                    ((!w_act && wf_n == 7'd0) || (w_act && (before || push_now || open_now || drop_now)));
    assign wf_pop = !wstate && (df_n != 6'd0) && !w_act && (wf_n != 7'd0);
    wire w_end = (df_n != 6'd0) && !wstate && w_act && !before && !inside;
    always @(posedge clk) begin
        bk_we <= 1'b0;
        if (rst) begin
            w_act <= 1'b0; r_open <= 1'b0; fb <= 2'd0; ev <= 1'b0;
            windows_dropped <= 32'd0; samples_dropped <= 32'd0;
        end else begin
            ev <= (df_n != 6'd0) && !df_pop && !wf_pop && !w_end && !close_now;
            before <= dd[31]; inside <= !dd[31] && (dd < w_len); dnz <= (dd != 32'd0);
            if (wf_pop) begin
                w_act <= 1'b1; w_started <= 1'b0; w_late <= 1'b0; w_id <= wh[71:64]; w_start <= wh[63:32];
                w_len <= wh[31:0]; w_seq <= 16'd0;
            end
            if (w_end) begin
                w_act <= 1'b0;
                if (!w_started) windows_dropped <= windows_dropped + 1'b1;
            end
            if (close_now) begin
                r_open <= 1'b0;
                bk_n[fb] <= r_n;
                bk_fl[fb] <= bk_fl[fb] | (close_last ? 8'd2 : 8'd0);
                fb <= fb + 1'b1;
                w_seq <= w_seq + 1'b1;
            end
            if (open_now) begin
                r_open <= 1'b1; r_n <= 9'd1;
                bk_we <= 1'b1; bk_wa <= {fb, 8'd0}; bk_wd <= d_iq;
                bk_id[fb] <= w_id; bk_seq[fb] <= w_seq; bk_tsi[fb] <= d_tsi; bk_tsf[fb] <= d_tsf;
                bk_fl[fb] <= {4'd0, f_8bit, (w_late || (!w_started && dnz)), 1'b0, !w_started};
                bk_x[fb] <= f_8bit ? (to8(d_iq[31:16]) ^ to8(d_iq[15:0])) : x4(d_iq);
                r_8 <= f_8bit;
                if (!w_started) begin w_started <= 1'b1; w_late <= dnz; end
            end
            if (push_now) begin
                bk_we <= 1'b1; bk_wa <= {fb, r_n[7:0]}; bk_wd <= d_iq;
                r_n <= r_n + 1'b1;
                bk_x[fb] <= bk_x[fb] ^ (r_8 ? (to8(d_iq[31:16]) ^ to8(d_iq[15:0])) : x4(d_iq));
            end
            if (drop_now || sd_inc_df) samples_dropped <= samples_dropped + 1'b1;
            if (emit_drop) samples_dropped <= samples_dropped + nsmp + (drop_now || sd_inc_df);
        end
    end
    wire       bq_close = close_now;

    // ------------------------------------------------------------ STATUS and fill timers
    reg [31:0] scnt;
    reg        st_pend, st_lat;
    reg [31:0] s_tsi, s_tsf, s_sent, s_und, s_fill, s_wdrop, s_sdrop, s_wfill;
    reg [31:0] fcnt;
    wire       beat_pushed;
    always @(posedge clk) begin
        st_lat <= 1'b0;
        if (rst || tb_start) begin
            scnt <= 32'd0; st_pend <= 1'b0;
        end else begin
            if (adc_tick) begin
                if (scnt + 1'b1 >= r_period) begin scnt <= 32'd0; st_lat <= 1'b1; end
                else scnt <= scnt + 1'b1;
            end
            if (st_lat) begin                   // ts has advanced past the sample: ts = k * PERIOD * TS_INC
                st_pend <= 1'b1;
                s_tsi <= ts_int; s_tsf <= ts_frac; s_sent <= st_sent; s_und <= st_underruns;
                s_fill <= st_fifo_fill; s_wdrop <= windows_dropped; s_sdrop <= samples_dropped;
                s_wfill <= {25'd0, wf_n};
            end else if (st_taken) st_pend <= 1'b0;
        end
        if (rst || beat_pushed || fill_now) fcnt <= 32'd0;
        else if (s_axis_tvalid && fcnt != 32'hFFFFFFFF) fcnt <= fcnt + 1'b1;
    end

    // ------------------------------------------------------------ emitter -> 16-beat FIFO -> m_axis
    reg [63:0] of_d [0:15];
    reg [3:0]  of_wp, of_rp;
    reg [4:0]  of_n;
    reg        e_push;
    reg [63:0] e_beat;
    wire       of_pop = m_axis_tvalid && m_axis_tready;
    assign beat_pushed = e_push;
    always @(posedge clk) begin
        if (rst) begin
            of_wp <= 4'd0; of_rp <= 4'd0; of_n <= 5'd0;
        end else begin
            if (e_push) begin of_d[of_wp] <= e_beat; of_wp <= of_wp + 1'b1; end
            if (of_pop) of_rp <= of_rp + 1'b1;
            of_n <= of_n + e_push - of_pop;
        end
    end
    assign m_axis_tvalid = (of_n != 5'd0);
    assign m_axis_tdata = of_d[of_rp];

    localparam E_IDLE = 0, E_ST = 1, E_HDR = 2, E_TS = 3, E_RD = 4, E_RD1 = 5, E_RD2 = 6, E_PUT = 7;
    reg [2:0]  es;
    reg [2:0]  ecnt;
    reg [8:0]  e_left;                 // samples left to read
    reg [8:0]  e_idx;
    reg [1:0]  e_k;                    // samples in the beat so far
    reg        e_8, e_has;
    reg [63:0] e_acc;
    // the oldest buffer's header fields and room check, registered (timing); usable once meta_age == 2, i.e. two
    // clocks after the buffer was closed or eb moved on
    reg        b8;
    reg  [7:0] smp_chk;
    reg  [1:0] meta_age;
    reg        room_rec;
    wire       meta_ok = (meta_age == 2'd2);
    wire [7:0] st_chk = x4(s_tsi) ^ x4(s_tsf) ^ x4(s_sent) ^ x4(s_und) ^ x4(s_fill) ^ x4(s_wdrop) ^ x4(s_sdrop) ^ x4(s_wfill);
    wire [1:0] pad = b8 ? (2'd0 - nsmp[1:0]) : {1'b0, nsmp[0]};   // zero samples padding the last beat
    wire [8:0] nbeats = 9'd1 + (b8 ? ((nsmp + 9'd3) >> 2) : ((nsmp + 9'd1) >> 1));
    wire [11:0] used = {1'b0, ofifo_count} + {7'd0, of_n} + 12'd8;
    function room(input [11:0] u, input [9:0] n);
        room = (u + {2'd0, n} + 12'd1) <= OFIFO_DEPTH;
    endfunction
    wire       of_space = (of_n <= 5'd12);
    function [7:0] to8(input [15:0] v);
        reg signed [16:0] y;
        reg [7:0] b;
        begin
            y = ($signed({v[15], v}) + 17'sd128) >>> 8;
            b = (y > 17'sd127) ? 8'h7F : y[7:0];
            to8 = b;
        end
    endfunction
    always @* begin
        emit_drop = (es == E_IDLE) && !st_pend && (bq_n != 3'd0) && meta_ok && !room_rec;
        st_taken = (es == E_IDLE) && st_pend && room(used, 10'd5) && of_space;
        fill_now = (es == E_IDLE) && !st_pend && (bq_n == 3'd0) && r_fill != 32'd0 && fcnt >= r_fill &&
                   room(used, 10'd1) && of_space;
    end
    wire e_done = (es == E_PUT) && of_space && (e_left == 9'd0);
    wire eb_move = emit_drop || e_done;
    always @(posedge clk) begin
        nsmp <= bk_n[eb]; b8 <= bk_fl[eb][3];
        smp_chk <= bk_x[eb] ^ x4(bk_tsi[eb]) ^ x4(bk_tsf[eb]);
        room_rec <= room(used, {1'b0, nbeats});
        if (rst || close_now || eb_move) meta_age <= 2'd0;
        else if (meta_age != 2'd2) meta_age <= meta_age + 1'b1;
    end
    assign bq_release = emit_drop || e_done;
    always @(posedge clk) begin
        e_push <= 1'b0;
        if (rst) begin
            es <= E_IDLE; eb <= 2'd0;
        end else begin
            case (es)
            E_IDLE: if (st_taken) begin
                e_push <= 1'b1; e_beat <= {32'd0, 8'hC5, 4'd2, 4'd0, st_chk, 8'd4}; ecnt <= 3'd0; es <= E_ST;
            end else if (emit_drop) begin
                eb <= eb + 1'b1;
            end else if (bq_n != 3'd0 && meta_ok && of_space) begin
                e_push <= 1'b1;
                e_beat <= {bk_id[eb], bk_fl[eb][7:6], pad, bk_fl[eb][3:0], bk_seq[eb], 8'hC5, 4'd1, 4'd0, smp_chk, nbeats[7:0]};
                e_left <= nsmp; e_idx <= 9'd0; e_8 <= b8; e_k <= 2'd0; e_acc <= 64'd0; e_has <= 1'b0;
                es <= E_TS;
            end else if (fill_now) begin
                e_push <= 1'b1; e_beat <= 64'd0;
            end
            E_ST: if (of_space) begin
                e_push <= 1'b1;
                case (ecnt)
                3'd0: e_beat <= {s_tsi, s_tsf};
                3'd1: e_beat <= {s_und, s_sent};
                3'd2: e_beat <= {s_wdrop, s_fill};
                default: e_beat <= {s_wfill, s_sdrop};
                endcase
                ecnt <= ecnt + 1'b1;
                if (ecnt == 3'd3) es <= E_IDLE;
            end
            E_TS: if (of_space) begin
                e_push <= 1'b1; e_beat <= {bk_tsi[eb], bk_tsf[eb]};
                es <= (e_left == 9'd0) ? E_PUT : E_RD;
            end
            E_RD: begin bk_ra <= {eb, e_idx[7:0]}; e_idx <= e_idx + 1'b1; es <= E_RD1; end
            E_RD1: es <= E_RD2;
            E_RD2: begin                       // bk_q valid
                e_left <= e_left - 1'b1; e_has <= 1'b1;
                if (e_8) begin
                    e_acc <= e_acc | ({48'd0, to8(bk_q[31:16]), to8(bk_q[15:0])} << {e_k, 4'd0});
                    e_k <= e_k + 1'b1;
                    es <= (e_k == 2'd3 || e_left == 9'd1) ? E_PUT : E_RD;
                end else begin
                    e_acc <= e_k[0] ? {bk_q, e_acc[31:0]} : {32'd0, bk_q};
                    e_k <= e_k + 1'b1;
                    es <= (e_k[0] || e_left == 9'd1) ? E_PUT : E_RD;
                end
            end
            E_PUT: if (of_space) begin
                if (e_has) begin
                    e_push <= 1'b1; e_beat <= e_acc;
                end
                e_acc <= 64'd0; e_k <= 2'd0; e_has <= 1'b0;
                if (e_left == 9'd0) begin es <= E_IDLE; eb <= eb + 1'b1; end
                else es <= E_RD;
            end
            default: es <= E_IDLE;
            endcase
        end
    end
    always @(posedge clk) begin
        if (rst) bq_n <= 3'd0;
        else bq_n <= bq_n + bq_close - bq_release;
    end
endmodule

// docsis_rx_mux: in DOCSIS mode (DAC GPIO bit 11) the RX DMA gets us_capture's records instead of the packed ADC
// samples (or whatever the previous mux, e.g. lte_rx_mux, delivers). Same structure as lte_rx_mux.
module docsis_rx_mux (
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
