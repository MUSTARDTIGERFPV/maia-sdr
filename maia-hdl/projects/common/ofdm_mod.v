`timescale 1ns/100ps
// ofdm_mod: generic OFDM symbol assembler in front of a Xilinx xfft (inverse, unscaled, natural order, cyclic prefix
// inserted by the core). Command stream format: rust/hdz-tx/src/fabric.rs. enable = 0: the AXI stream passes through
// untouched (combinational), so every other TX path is unchanged.
//
// Resources: template RAM 16384 x 32, slot RAM 2 x 1024 x 32 (ping-pong), constellation RAM 4 x 256 x 32.
module ofdm_mod (
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 clk CLK" *)
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF s_axis:m_axis:fft_cfg:fft_in:fft_out, ASSOCIATED_RESET resetn" *)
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
    output            fft_out_tready
);
    // ------------------------------------------------------------ enable sync, soft reset of the state machines
    (* ASYNC_REG = "TRUE" *) reg [1:0] en_s = 2'b00;
    always @(posedge clk) en_s <= {en_s[0], enable};
    wire en = en_s[1];
    wire rst = !resetn || !en;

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

    // ------------------------------------------------------------ command parser
    localparam P_HDR = 0, P_LUT = 1, P_TPL1 = 2, P_TPL = 3, P_CFG1 = 4, P_SYM1 = 5, P_SYMW = 6, P_SYM = 7, P_ALIGN = 8;
    reg [3:0]  ps;
    reg [31:0] hdr;
    reg [15:0] cnt;                    // words left in the payload
    reg [13:0] waddr;
    reg [11:0] nslots;
    reg [9:0]  sword;
    reg        wsel;                   // slot buffer being written
    reg [1:0]  busy;                   // slot buffers owned by a queued / running job
    // job queue (depth 2: one per slot buffer)
    reg [3:0]  jq_tpl [0:1];
    reg [3:0]  jq_bits [0:1];
    reg [11:0] jq_nslots [0:1];
    reg        jq_buf [0:1];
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
    function [15:0] sym_words(input [11:0] n, input [3:0] b);
        sym_words = (({4'd0, n} * {12'd0, b}) + 16'd31) >> 5;
    endfunction

    always @(posedge clk) begin
        if (rst) begin
            ps <= P_HDR; wsel <= 1'b0; jq_w <= 1'b0;
        end else if (w_take || w_skip) begin
            case (ps)
            P_HDR: begin
                hdr <= w_data;
                case (op)
                8'h01: begin cnt <= w_data[15:0]; waddr <= {w_data[17:16], 8'd0}; ps <= (w_data[15:0] == 0) ? (last_word_lo ? P_ALIGN : P_HDR) : P_LUT; end
                8'h02: ps <= P_TPL1;
                8'h03: ps <= P_SYM1;
                8'h04: begin shift <= w_data[4:0]; ps <= P_CFG1; end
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
                cnt <= 16'd1 << hdr[11:8];
                ps <= P_TPL;
            end
            P_TPL: begin
                tram[waddr] <= w_data;
                waddr <= waddr + 1'b1;
                cnt <= cnt - 1'b1;
                if (cnt == 1) ps <= last_word_lo ? P_ALIGN : P_HDR;
            end
            P_CFG1: ps <= P_HDR;                // w1 is the high half: aligned
            P_SYM1: begin
                nslots <= w_data[11:0];
                cnt <= sym_words(w_data[11:0], hdr[11:8]);
                sword <= 10'd0;
                ps <= P_SYMW;
            end
            P_SYMW, P_SYM: begin
                sram[{wsel, sword}] <= w_data;
                sword <= sword + 1'b1;
                cnt <= cnt - 1'b1;
                if (cnt == 1) begin
                    jq_tpl[jq_w] <= hdr[19:16]; jq_bits[jq_w] <= hdr[11:8];
                    jq_nslots[jq_w] <= nslots; jq_buf[jq_w] <= wsel;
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

    // ------------------------------------------------------------ assembler: template -> slot -> constellation
    // credit-counted 32-entry FIFO in front of the FFT input
    reg [31:0] fq_d [0:31];
    reg        fq_l [0:31];
    reg [4:0]  fq_wp, fq_rp;
    reg [5:0]  fq_n;                   // entries + in flight
    reg [5:0]  fq_have;                // entries present

    localparam A_IDLE = 0, A_CFG = 1, A_RUN = 2;
    reg [1:0]  as;
    reg [3:0]  a_tpl, a_bits;
    reg [11:0] a_nslots;
    reg        a_buf;
    reg [13:0] a_base;
    reg [12:0] a_m, a_n;               // bin counter, N
    wire       issue = (as == A_RUN) && (a_m < a_n) && (fq_n < 6'd28);
    assign job_pop = (as == A_IDLE) && (jq_n != 0);

    // pipeline: s1 template read, s2 slot read, s3 constellation read, s4 into the FIFO
    reg        v1, v2, v3, v4;
    reg        l1, l2, l3, l4;
    reg        e1_free, e2_free, e3_free, e4_free;     // last bin of the job: release its buffer
    reg        b1, b2, b3, b4;
    reg [31:0] te2;                     // template entry
    reg [31:0] sw3;                     // slot word
    reg [31:0] te3;
    reg [31:0] lv4;                     // constellation value
    reg [31:0] te4;
    reg [11:0] ns2, ns3;
    reg [3:0]  bits2, bits3;
    reg [13:0] taddr1;
    always @(posedge clk) begin
        if (rst) begin
            as <= A_IDLE; fft_cfg_tvalid <= 1'b0;
            v1 <= 0; v2 <= 0; v3 <= 0; v4 <= 0;
        end else begin
            case (as)
            A_IDLE: if (jq_n != 0) begin
                a_tpl <= jq_tpl[jq_r]; a_bits <= jq_bits[jq_r]; a_nslots <= jq_nslots[jq_r]; a_buf <= jq_buf[jq_r];
                a_base <= t_base[jq_tpl[jq_r]];
                a_n <= 13'd1 << t_log2n[jq_tpl[jq_r]];
                a_m <= 13'd0;
                // xfft config: NFFT [4:0], CP_LEN [19:8], FWD_INV [24] = 0 (inverse). The core reads CP_LEN as a
                // 12-bit field (NFFT_MAX = 4096) and, for a smaller run-time N, uses only its top log2(N) bits:
                // the prefix length goes in shifted left by 12 - log2(N) (found in simulation: 32 gave 8 at N = 1024)
                fft_cfg_tdata <= {7'd0, 1'b0, 4'd0, t_cp[jq_tpl[jq_r]] << (4'd12 - t_log2n[jq_tpl[jq_r]]), 3'd0, 1'b0, t_log2n[jq_tpl[jq_r]]};
                fft_cfg_tvalid <= 1'b1;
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
            ns2 <= a_nslots; bits2 <= a_bits;
            // s3: slot word
            v3 <= v2; l3 <= l2; b3 <= b2; e3_free <= e2_free; te3 <= te2; ns3 <= ns2; bits3 <= bits2;
            sw3 <= sram[{b2, slot_word(te2[11:0], bits2)}];
            // s4: constellation value
            v4 <= v3; l4 <= l3; b4 <= b3; e4_free <= e3_free; te4 <= te3;
            lv4 <= lram[{te3[29:28], slot_val(sw3, te3[11:0], bits3, ns3)}];
        end
    end
    function [9:0] slot_word(input [11:0] s, input [3:0] b);
        slot_word = ({5'd0, s} * {13'd0, b}) >> 5;   // 17-bit product: up to 4095 slots x 8 bits
    endfunction
    function [7:0] slot_val(input [31:0] w, input [11:0] s, input [3:0] b, input [11:0] n);
        reg [16:0] bitpos;
        begin
            bitpos = s * b;
            if (s >= n) slot_val = 8'd0;
            else if (b == 4'd8) slot_val = w[{bitpos[4:3], 3'b000} +: 8];
            else if (b == 4'd4) slot_val = {4'd0, w[{bitpos[4:2], 2'b00} +: 4]};
            else if (b == 4'd2) slot_val = {6'd0, w[{bitpos[4:1], 1'b0} +: 2]};
            else slot_val = {7'd0, w[bitpos[4:0]]};
        end
    endfunction
    assign buf_free = v4 && e4_free;
    assign buf_free_id = b4;

    // s4 value: null / fixed (14+14 bit, sign-extended to 16) / constellation
    wire [1:0]  kind4 = te4[31:30];
    wire [15:0] fre = {{2{te4[13]}}, te4[13:0]};
    wire [15:0] fim = {{2{te4[27]}}, te4[27:14]};
    wire [31:0] val4 = (kind4 == 2'd1) ? {fim, fre} : (kind4 == 2'd2) ? lv4 : 32'd0;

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

    // ------------------------------------------------------------ output: >> shift, saturate, two samples per beat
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
    assign fft_out_tready = en && (!have_half || ob_free);
    always @(posedge clk) begin
        if (rst) begin
            have_half <= 1'b0; ob_v <= 1'b0;
        end else begin
            if (ob_v && m_axis_tready) ob_v <= 1'b0;
            if (fft_out_tvalid && fft_out_tready) begin
                if (!have_half) begin
                    half <= {sat(fft_out_tdata[63:32], shift), sat(fft_out_tdata[31:0], shift)};
                    have_half <= 1'b1;
                end else begin
                    ob <= {sat(fft_out_tdata[63:32], shift), sat(fft_out_tdata[31:0], shift), half};
                    ob_v <= 1'b1;
                    have_half <= 1'b0;
                end
            end
        end
    end

    // ------------------------------------------------------------ bypass
    assign m_axis_tdata = en ? ob : s_axis_tdata;
    assign m_axis_tvalid = en ? ob_v : s_axis_tvalid;
    assign s_axis_tready = en ? s_ready_int : m_axis_tready;
endmodule
