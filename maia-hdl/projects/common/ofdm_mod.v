`timescale 1ns/100ps
// ofdm_mod: generic OFDM symbol assembler in front of a Xilinx xfft (inverse, unscaled, natural order, cyclic prefix
// inserted by the core). enable = 0: the AXI stream passes through untouched (combinational), so every other TX path
// is unchanged.
//
// Command stream (little-endian 32-bit words, every command padded to a 64-bit beat). Commands 1-4 are the HDZero
// set (unchanged); 5-7 and template kind 3 were added for the LTE fronthaul (docs/fronthaul.md):
//   0x01 LUT   w0 = 1<<24 | lut<<16 | count, then count complex words (I = 15:0, Q = 31:16)
//   0x02 TPL   w0 = 2<<24 | tpl<<16 | log2N<<8, w1 = base | cp<<16, then N entries
//   0x03 SYM   w0 = 3<<24 | tpl<<16 | bits<<8 | xs, w1 = nslots, then the packed slots. bits = 1, 2, 4, 8 or 16;
//              xs = left shift for kind-3 (direct int8) bins
//   0x04 CFG   w0 = 4<<24 | shift, w1 = 0
//   0x05 TIME  w0 = 5<<24, w1 = tx sample count at which the next SYM's first sample (its CP) must leave
//   0x06 RUN   w0 = 6<<24 | timed (bit 0), w1 = starve threshold (samples). Starts the shared TX/RX timebase.
//   0x07 ULCFG w0 = 7<<24 | reg<<16, w1 = value: a register write for lte_ul
// Template entry kinds (bits 31:30): 0 null, 1 fixed (14+14 bit), 2 table (table 29:28, slot 11:0),
//   3 direct (slot 11:0): the slot is {Q8, I8}; the bin is (I8 << xs, Q8 << xs). Needs 16-bit slots.
//
// Timed mode (RUN with bit 0): the output stage keeps tx_cnt, the number of samples handed downstream since RUN, and
// every FFT frame carries the timestamp of its first sample (TIME, else the previous frame's end). A frame that is
// early waits (zeros go out), one that is late is dropped sample by sample. If no data is ready and the output is
// close to running dry (tx_cnt - rx_cnt < threshold, rx_cnt being lte_ul's ADC sample count) zeros go out, so the DAC
// never underflows and the DAC sample clock stays locked to tx_cnt.
//
// Resources: template RAM 16384 x 32, slot RAM 2 x 1024 x 32 (ping-pong), constellation RAM 4 x 256 x 32.
module ofdm_mod (
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 clk CLK" *)
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF s_axis:m_axis:fft_cfg:fft_in:fft_out, ASSOCIATED_RESET resetn:fft_aresetn" *)
    input             clk,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 resetn RST" *)
    (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
    input             resetn,
    input             enable,          // async (GPIO), synchronised here
    // command / sample stream in (from the DAC DMA)
    input      [63:0] s_axis_tdata,
    input             s_axis_tvalid,
    output            s_axis_tready,
    // IQ stream out (towards upack): I0, Q0, I1, Q1 as int16, I0 in bits 15:0
    output     [63:0] m_axis_tdata,
    output            m_axis_tvalid,
    input             m_axis_tready,
    // xfft
    output reg [31:0] fft_cfg_tdata,
    output reg        fft_cfg_tvalid,
    input             fft_cfg_tready,
    output     [31:0] fft_in_tdata,    // {im, re}
    output            fft_in_tvalid,
    output            fft_in_tlast,
    input             fft_in_tready,
    input      [63:0] fft_out_tdata,   // {im[31:0], re[31:0]} (29-bit values, sign-extended)
    input             fft_out_tvalid,
    output            fft_out_tready,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 fft_aresetn RST" *)
    (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
    output reg        fft_aresetn,     // the xfft is held in reset while the module is disabled
    // LTE fronthaul: timebase and lte_ul configuration (all on clk)
    output reg        tb_start,        // one-cycle pulse: RUN
    output reg        tb_run,
    input      [31:0] rx_cnt,          // lte_ul: ADC samples since RUN
    output reg        ulcfg_we,
    output reg [7:0]  ulcfg_addr,
    output reg [31:0] ulcfg_data,
    output reg [31:0] dl_late,         // samples dropped because they were late
    output reg [31:0] dl_starve        // zeros sent because nothing was ready and the output was running dry
);
    // ------------------------------------------------------------ enable sync, soft reset of the state machines
    (* ASYNC_REG = "TRUE" *) reg [1:0] en_s = 2'b00;
    always @(posedge clk) en_s <= {en_s[0], enable};
    wire en = en_s[1];
    wire rst = !resetn || !en;
    always @(posedge clk) fft_aresetn <= !rst;

    // ------------------------------------------------------------ 64 -> 32 bit word serializer
    reg  [63:0] beat;
    reg         have, hi;              // have a beat; next word is its high half
    wire        w_valid = have;
    wire [31:0] w_data = hi ? beat[63:32] : beat[31:0];
    wire        w_take;                // parser consumes w_data this cycle
    wire        w_skip;                // parser drops the rest of this beat (command padding)
    wire        beat_done = w_valid && (w_skip || (w_take && hi));
    wire        s_ready_int = !have || beat_done;
    always @(posedge clk) begin
        if (rst) begin
            have <= 1'b0; hi <= 1'b0;
        end else begin
            if (beat_done) begin
                have <= 1'b0; hi <= 1'b0;
            end else if (w_take) begin
                hi <= 1'b1;
            end
            if (s_ready_int && s_axis_tvalid) begin
                beat <= s_axis_tdata; have <= 1'b1; hi <= 1'b0;
            end
        end
    end

    // ------------------------------------------------------------ RAMs
    reg [31:0] tram [0:16383];
    reg [31:0] sram [0:2047];          // {buffer, word}
    reg [31:0] lram [0:1023];          // {lut, index}
    reg [13:0] t_base [0:15];
    reg [3:0]  t_log2n [0:15];
    reg [11:0] t_cp [0:15];
    reg [4:0]  shift = 5'd0;           // CFG sets it; flip-flops power up at 0 anyway
    reg        timed;
    reg [15:0] starve_thr;

    // ------------------------------------------------------------ command parser
    localparam P_HDR = 0, P_LUT = 1, P_TPL1 = 2, P_TPL = 3, P_CFG1 = 4, P_SYM1 = 5, P_SYMW = 6, P_SYM = 7, P_ALIGN = 8,
               P_TIME1 = 9, P_RUN1 = 10, P_ULC1 = 11;
    reg [3:0]  ps;
    reg [31:0] hdr;
    reg [16:0] cnt;                    // words left in the payload
    reg [13:0] waddr;
    reg [11:0] nslots;
    reg [9:0]  sword;
    reg        wsel;                   // slot buffer being written
    reg [1:0]  busy;                   // slot buffers owned by a queued / running job
    reg        ts_pend;                // TIME seen, not yet attached to a SYM
    reg [31:0] ts_val;
    // job queue (depth 2: one per slot buffer)
    reg [3:0]  jq_tpl [0:1];
    reg [4:0]  jq_bits [0:1];
    reg [3:0]  jq_xs [0:1];
    reg [11:0] jq_nslots [0:1];
    reg        jq_buf [0:1];
    reg        jq_hasts [0:1];
    reg [31:0] jq_ts [0:1];
    reg        jq_w, jq_r;
    reg [1:0]  jq_n;
    wire       job_push;
    wire       job_pop;
    wire       buf_free;               // from the assembler: release this buffer
    wire       buf_free_id;

    wire [7:0] op = w_data[31:24];
    // the SYM payload waits for a free slot buffer
    wire sym_stall = (ps == P_SYMW) && busy[wsel];
    assign w_take = w_valid && !sym_stall && (ps != P_ALIGN);
    assign w_skip = w_valid && (ps == P_ALIGN);
    // after a command's last word: if it was the low half of a beat, drop the high half (padding)
    wire last_word_lo = !hi;

    // words of a SYM payload: ceil(nslots * bits / 32)
    function [16:0] sym_words(input [11:0] n, input [4:0] b);
        sym_words = (({5'd0, n} * {12'd0, b}) + 17'd31) >> 5;
    endfunction

    always @(posedge clk) begin
        tb_start <= 1'b0;
        ulcfg_we <= 1'b0;
        if (rst) begin
            ps <= P_HDR; wsel <= 1'b0; jq_w <= 1'b0; ts_pend <= 1'b0;
            tb_run <= 1'b0; timed <= 1'b0;
        end else if (w_take || w_skip) begin
            case (ps)
            P_HDR: begin
                hdr <= w_data;
                case (op)
                8'h01: begin cnt <= {1'b0, w_data[15:0]}; waddr <= {w_data[17:16], 8'd0}; ps <= (w_data[15:0] == 0) ? (last_word_lo ? P_ALIGN : P_HDR) : P_LUT; end
                8'h02: ps <= P_TPL1;
                8'h03: ps <= P_SYM1;
                8'h04: begin shift <= w_data[4:0]; ps <= P_CFG1; end
                8'h05: ps <= P_TIME1;
                8'h06: begin timed <= w_data[0]; ps <= P_RUN1; end
                8'h07: ps <= P_ULC1;
                default: ps <= P_HDR;           // padding / unknown: one word
                endcase
            end
            P_LUT: begin
                lram[waddr[9:0]] <= w_data;
                waddr <= waddr + 1'b1;
                cnt <= cnt - 1'b1;
                if (cnt == 1) ps <= last_word_lo ? P_ALIGN : P_HDR;
            end
            P_TPL1: begin
                t_base[hdr[19:16]] <= w_data[13:0];
                t_cp[hdr[19:16]] <= w_data[27:16];
                t_log2n[hdr[19:16]] <= hdr[11:8];
                waddr <= w_data[13:0];
                cnt <= 17'd1 << hdr[11:8];
                ps <= P_TPL;
            end
            P_TPL: begin
                tram[waddr] <= w_data;
                waddr <= waddr + 1'b1;
                cnt <= cnt - 1'b1;
                if (cnt == 1) ps <= last_word_lo ? P_ALIGN : P_HDR;
            end
            P_CFG1: ps <= P_HDR;                // w1 is the high half: aligned
            P_TIME1: begin ts_val <= w_data; ts_pend <= 1'b1; ps <= P_HDR; end
            P_RUN1: begin starve_thr <= w_data[15:0]; tb_run <= 1'b1; tb_start <= 1'b1; ps <= P_HDR; end
            P_ULC1: begin ulcfg_we <= 1'b1; ulcfg_addr <= hdr[23:16]; ulcfg_data <= w_data; ps <= P_HDR; end
            P_SYM1: begin
                nslots <= w_data[11:0];
                cnt <= sym_words(w_data[11:0], hdr[12:8]);
                sword <= 10'd0;
                ps <= P_SYMW;
            end
            P_SYMW, P_SYM: begin
                sram[{wsel, sword}] <= w_data;
                sword <= sword + 1'b1;
                cnt <= cnt - 1'b1;
                if (cnt == 1) begin
                    jq_tpl[jq_w] <= hdr[19:16]; jq_bits[jq_w] <= hdr[12:8]; jq_xs[jq_w] <= hdr[3:0];
                    jq_nslots[jq_w] <= nslots; jq_buf[jq_w] <= wsel;
                    jq_hasts[jq_w] <= ts_pend; jq_ts[jq_w] <= ts_val; ts_pend <= 1'b0;
                    jq_w <= !jq_w; wsel <= !wsel;
                    ps <= last_word_lo ? P_ALIGN : P_HDR;
                end else
                    ps <= P_SYM;
            end
            P_ALIGN: ps <= P_HDR;
            default: ps <= P_HDR;
            endcase
        end
    end
    // a SYM with no payload words (nslots = 0) is not supported (the host always sends >= 1 slot)
    assign job_push = (w_take && (ps == P_SYMW || ps == P_SYM) && cnt == 1);

    always @(posedge clk) begin
        if (rst) begin
            busy <= 2'b00; jq_n <= 2'd0; jq_r <= 1'b0;
        end else begin
            busy <= (busy | (job_push ? (2'b01 << wsel) : 2'b00)) & ~(buf_free ? (2'b01 << buf_free_id) : 2'b00);
            jq_n <= jq_n + job_push - job_pop;
            if (job_pop) jq_r <= !jq_r;
        end
    end

    // ------------------------------------------------------------ frame metadata, in FFT order (for the timed output)
    // pushed when a job starts, popped when its first output sample is consumed. Depth 8 > frames in flight.
    reg        mq_hasts [0:7];
    reg [31:0] mq_ts [0:7];
    reg [12:0] mq_len [0:7];
    reg [2:0]  mq_wp, mq_rp;
    wire       mq_push;
    wire       mq_pop;

    // ------------------------------------------------------------ assembler: template -> slot -> constellation
    // credit-counted 32-entry FIFO in front of the FFT input
    reg [31:0] fq_d [0:31];
    reg        fq_l [0:31];
    reg [4:0]  fq_wp, fq_rp;
    reg [5:0]  fq_n;                   // entries + in flight
    reg [5:0]  fq_have;                // entries present

    localparam A_IDLE = 0, A_CFG = 1, A_RUN = 2;
    reg [1:0]  as;
    reg [3:0]  a_tpl, a_xs;
    reg [4:0]  a_bits;
    reg [11:0] a_nslots;
    reg        a_buf;
    reg [13:0] a_base;
    reg [12:0] a_m, a_n;               // bin counter, N
    wire       issue = (as == A_RUN) && (a_m < a_n) && (fq_n < 6'd28);
    assign job_pop = (as == A_IDLE) && (jq_n != 0);
    assign mq_push = job_pop;

    // pipeline: s1 template read, s2 slot read, s3 constellation read, s4 into the FIFO
    reg        v1, v2, v3, v4;
    reg        l1, l2, l3, l4;
    reg        e1_free, e2_free, e3_free, e4_free;     // last bin of the job: release its buffer
    reg        b1, b2, b3, b4;
    reg [31:0] te2;                     // template entry
    reg [31:0] sw3;                     // slot word
    reg [31:0] te3;
    reg [31:0] lv4;                     // constellation value
    reg [15:0] sv4;                     // raw slot value (kind 3)
    reg [31:0] te4;
    reg [11:0] ns2, ns3;
    reg [4:0]  bits2, bits3;
    reg [3:0]  xs2, xs3, xs4;
    reg [13:0] taddr1;
    wire [15:0] sv3 = slot_val(sw3, te3[11:0], bits3, ns3);
    always @(posedge clk) begin
        if (rst) begin
            as <= A_IDLE; fft_cfg_tvalid <= 1'b0;
            v1 <= 0; v2 <= 0; v3 <= 0; v4 <= 0;
            mq_wp <= 3'd0;
        end else begin
            case (as)
            A_IDLE: if (jq_n != 0) begin
                a_tpl <= jq_tpl[jq_r]; a_bits <= jq_bits[jq_r]; a_xs <= jq_xs[jq_r];
                a_nslots <= jq_nslots[jq_r]; a_buf <= jq_buf[jq_r];
                a_base <= t_base[jq_tpl[jq_r]];
                a_n <= 13'd1 << t_log2n[jq_tpl[jq_r]];
                a_m <= 13'd0;
                // xfft config: NFFT [4:0], CP_LEN [19:8], FWD_INV [24] = 0 (inverse). The core reads CP_LEN as a
                // 12-bit field (NFFT_MAX = 4096) and, for a smaller run-time N, uses only its top log2(N) bits:
                // the prefix length goes in shifted left by 12 - log2(N) (found in simulation: 32 gave 8 at N = 1024)
                fft_cfg_tdata <= {7'd0, 1'b0, 4'd0, t_cp[jq_tpl[jq_r]] << (4'd12 - t_log2n[jq_tpl[jq_r]]), 3'd0, 1'b0, t_log2n[jq_tpl[jq_r]]};
                fft_cfg_tvalid <= 1'b1;
                // frame metadata for the output stage
                mq_hasts[mq_wp] <= jq_hasts[jq_r];
                mq_ts[mq_wp] <= jq_ts[jq_r];
                mq_len[mq_wp] <= (13'd1 << t_log2n[jq_tpl[jq_r]]) + {1'b0, t_cp[jq_tpl[jq_r]]};
                mq_wp <= mq_wp + 1'b1;
                as <= A_CFG;
            end
            A_CFG: if (fft_cfg_tready) begin
                fft_cfg_tvalid <= 1'b0;
                as <= A_RUN;
            end
            A_RUN: if (a_m == a_n) as <= A_IDLE;
            default: as <= A_IDLE;
            endcase
            // s1: template address
            v1 <= issue; l1 <= issue && (a_m == a_n - 1'b1); b1 <= a_buf;
            e1_free <= issue && (a_m == a_n - 1'b1);
            taddr1 <= a_base + {1'b0, a_m};
            if (issue) a_m <= a_m + 1'b1;
            // s2: template entry
            v2 <= v1; l2 <= l1; b2 <= b1; e2_free <= e1_free;
            te2 <= tram[taddr1];
            ns2 <= a_nslots; bits2 <= a_bits; xs2 <= a_xs;
            // s3: slot word
            v3 <= v2; l3 <= l2; b3 <= b2; e3_free <= e2_free; te3 <= te2; ns3 <= ns2; bits3 <= bits2; xs3 <= xs2;
            sw3 <= sram[{b2, slot_word(te2[11:0], bits2)}];
            // s4: constellation value
            v4 <= v3; l4 <= l3; b4 <= b3; e4_free <= e3_free; te4 <= te3; xs4 <= xs3;
            lv4 <= lram[{te3[29:28], sv3[7:0]}];
            sv4 <= sv3;
        end
    end
    function [9:0] slot_word(input [11:0] s, input [4:0] b);
        slot_word = ({5'd0, s} * {12'd0, b}) >> 5;   // 17-bit product: up to 4095 slots x 16 bits
    endfunction
    function [15:0] slot_val(input [31:0] w, input [11:0] s, input [4:0] b, input [11:0] n);
        reg [16:0] bitpos;
        begin
            bitpos = s * b;
            if (s >= n) slot_val = 16'd0;
            else if (b == 5'd16) slot_val = w[{bitpos[4], 4'b0000} +: 16];
            else if (b == 5'd8) slot_val = {8'd0, w[{bitpos[4:3], 3'b000} +: 8]};
            else if (b == 5'd4) slot_val = {12'd0, w[{bitpos[4:2], 2'b00} +: 4]};
            else if (b == 5'd2) slot_val = {14'd0, w[{bitpos[4:1], 1'b0} +: 2]};
            else slot_val = {15'd0, w[bitpos[4:0]]};
        end
    endfunction
    assign buf_free = v4 && e4_free;
    assign buf_free_id = b4;

    // s4 value: null / fixed (14+14 bit, sign-extended to 16) / constellation / direct int8 << xs
    wire [1:0]  kind4 = te4[31:30];
    wire [15:0] fre = {{2{te4[13]}}, te4[13:0]};
    wire [15:0] fim = {{2{te4[27]}}, te4[27:14]};
    wire [15:0] dre = {{8{sv4[7]}}, sv4[7:0]} << xs4;
    wire [15:0] dim = {{8{sv4[15]}}, sv4[15:8]} << xs4;
    wire [31:0] val4 = (kind4 == 2'd1) ? {fim, fre} : (kind4 == 2'd2) ? lv4 : (kind4 == 2'd3) ? {dim, dre} : 32'd0;

    // FIFO
    wire fq_pop = fft_in_tvalid && fft_in_tready;
    always @(posedge clk) begin
        if (rst) begin
            fq_wp <= 0; fq_rp <= 0; fq_n <= 0; fq_have <= 0;
        end else begin
            if (v4) begin fq_d[fq_wp] <= val4; fq_l[fq_wp] <= l4; fq_wp <= fq_wp + 1'b1; end
            if (fq_pop) fq_rp <= fq_rp + 1'b1;
            fq_n <= fq_n + issue - fq_pop;
            fq_have <= fq_have + v4 - fq_pop;
        end
    end
    assign fft_in_tvalid = (fq_have != 0);
    assign fft_in_tdata = fq_d[fq_rp];
    assign fft_in_tlast = fq_l[fq_rp];

    // ------------------------------------------------------------ output: >> shift, saturate, timing, 2 samples/beat
    function [15:0] sat(input [31:0] x, input [4:0] sh);
        reg signed [31:0] y;
        begin
            y = $signed(x) >>> sh;
            if (y > 32767) sat = 16'h7FFF;
            else if (y < -32768) sat = 16'h8000;
            else sat = y[15:0];
        end
    endfunction
    reg [31:0] half;                   // first sample of the pair
    reg        have_half;
    reg [63:0] ob;
    reg        ob_v;
    wire       ob_free = !ob_v || m_axis_tready;
    wire       slot_free = !have_half || ob_free;          // the packer takes one sample this cycle

    // xfft output -> 8-entry FIFO. The core's tready is a registered "room for more": the timestamp logic below only
    // pops this FIFO and never sits in the core's internal enable path (which fans out across the whole pipeline).
    reg [63:0] xq_d [0:7];
    reg [2:0]  xq_wp, xq_rp;
    reg [3:0]  xq_n;
    reg        xq_room;
    wire       xq_push = fft_out_tvalid && fft_out_tready;
    wire       xq_pop;
    wire [3:0] xq_next = xq_n + xq_push - xq_pop;
    always @(posedge clk) begin
        if (rst) begin
            xq_wp <= 3'd0; xq_rp <= 3'd0; xq_n <= 4'd0; xq_room <= 1'b0;
        end else begin
            if (xq_push) begin xq_d[xq_wp] <= fft_out_tdata; xq_wp <= xq_wp + 1'b1; end
            if (xq_pop) xq_rp <= xq_rp + 1'b1;
            xq_n <= xq_next;
            xq_room <= (xq_next <= 4'd5);  // a push needs n <= 5 now, so n stays <= 6 < 8 after the lag cycle
        end
    end
    assign fft_out_tready = en && xq_room;
    wire        xv = (xq_n != 4'd0);
    wire [63:0] xd = xq_d[xq_rp];
    wire [31:0] fsamp = {sat(xd[63:32], shift), sat(xd[31:0], shift)};

    // timing state
    reg [31:0] tx_cnt;                 // samples handed to the packer since RUN
    reg [31:0] cur_ts;                 // timestamp of the next FFT output sample
    reg [12:0] f_left;                 // samples left in the current output frame (0: next sample starts a frame)
    reg        seen;                   // a symbol sample has gone out since RUN
    wire       fstart = (f_left == 13'd0);
    wire [31:0] hts = (fstart && mq_hasts[mq_rp]) ? mq_ts[mq_rp] : cur_ts;  // this sample's timestamp
    wire signed [31:0] dts = hts - tx_cnt;
    wire signed [31:0] lead = tx_cnt - rx_cnt;
    wire       tmode = timed && tb_run;
    wire       late = tmode && xv && (dts < 0) && !tb_start;
    wire       ontime = !tmode || (dts == 0);
    // emit the FFT sample / a zero this cycle. Nothing goes out in the RUN cycle itself: tx_cnt restarts at 0 there,
    // and a sample emitted then would not be counted (found in simulation: everything came out one sample late).
    wire       take = xv && !late && ontime && slot_free && !tb_start;
    // Normally drain late symbols without emitting so cur_ts catches up to tx_cnt; only zero-fill during
    // late drain if lead drops below 8 samples (below starve_thr=24) so the AD9361 DAC FIFO can never underflow and slip timing.
    wire       zfill = tmode && slot_free && !take && !tb_start &&
                       ((xv && !late && dts > 0) ||
                        (!xv && lead < $signed({16'd0, starve_thr})) ||
                        (late && lead < $signed(32'd8)));
    wire       consume = take || late;
    assign xq_pop = consume;
    assign mq_pop = consume && fstart;
    wire       emit = take || zfill;
    wire [31:0] esamp = take ? fsamp : 32'd0;

    always @(posedge clk) begin
        if (rst) begin
            have_half <= 1'b0; ob_v <= 1'b0;
            tx_cnt <= 32'd0; cur_ts <= 32'd0; f_left <= 13'd0; mq_rp <= 3'd0;
            dl_late <= 32'd0; dl_starve <= 32'd0; seen <= 1'b0;
        end else begin
            if (ob_v && m_axis_tready) ob_v <= 1'b0;
            if (emit) begin
                if (!have_half) begin
                    half <= esamp;
                    have_half <= 1'b1;
                end else begin
                    ob <= {esamp, half};
                    ob_v <= 1'b1;
                    have_half <= 1'b0;
                end
            end
            if (tb_start) tx_cnt <= 32'd0;
            else if (emit) tx_cnt <= tx_cnt + 1'b1;
            if (consume) begin
                cur_ts <= hts + 1'b1;
                f_left <= fstart ? mq_len[mq_rp] - 1'b1 : f_left - 1'b1;
                if (fstart) mq_rp <= mq_rp + 1'b1;
            end
            if (tb_start) begin dl_late <= 32'd0; dl_starve <= 32'd0; seen <= 1'b0; end
            else begin
                if (take) seen <= 1'b1;
                if (late) dl_late <= dl_late + 1'b1;
                // only once samples have flowed, and while a frame is on its way: the start-up and idle gaps are not
                // underruns
                if (zfill && !xv && seen && (!fstart || mq_wp != mq_rp)) dl_starve <= dl_starve + 1'b1;
            end
        end
    end

    // ------------------------------------------------------------ bypass
    assign m_axis_tdata = en ? ob : s_axis_tdata;
    assign m_axis_tvalid = en ? ob_v : s_axis_tvalid;
    assign s_axis_tready = en ? s_ready_int : m_axis_tready;
endmodule
