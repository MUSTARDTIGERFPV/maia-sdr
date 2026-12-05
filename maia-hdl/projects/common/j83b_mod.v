`timescale 1ns/100ps
// j83b_mod: ITU-T J.83 Annex B 256-QAM modulator for the PlutoSky CMTS (docs/fpga_interface.md is the contract,
// src/j83b.rs the bit-exact model, src/fpga_model.rs the fixed-point filter model).
//
//   TX DMA commands (64-bit AXI-S, backpressure) -> parser -> TS packet FIFO (64 x 188 bytes, BRAM)
//   -> byte source: SYNC / PCR stamping, null packets on underrun, MPEG checksum in place of the sync byte
//   -> 7-bit symbols -> RS(128,122) -> convolutional interleaver (I x J <= 128 x 4, BRAM) -> randomizer
//   -> FEC frame (88 RS blocks + 40-bit sync trailer, bit serial) -> trellis coder + 256-QAM labels
//   -> symbol FIFO -> root-raised-cosine x4 interpolator (161 taps, alpha 0.12) -> GAIN -> m_axis (DAC rate)
//
// enable (DAC GPIO bit 11) = 0: s_axis passes to m_axis untouched (combinational) and everything here is held in
// reset. The module also owns the CMTS timebase (ts 10.24 MHz NCO, 27 MHz PCR NCO, ADC sample count), stepped by
// adc_tick from us_capture, and forwards CFG / WIN commands to us_capture on a side bus.
//
// Clock: sys_cpu_clk (100 MHz). Throughput needed: 5.36 Msym/s = one symbol per 18.65 clocks; the encoder needs
// about 10 clocks per symbol (bit-serial frame assembly), the filter 13.
module j83b_mod (
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 clk CLK" *)
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF s_axis:m_axis, ASSOCIATED_RESET resetn" *)
    input             clk,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 resetn RST" *)
    (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
    input             resetn,
    input             enable,          // DAC GPIO bit 11 (synchronised here)
    // commands (from the DAC DMA)
    input      [63:0] s_axis_tdata,
    input             s_axis_tvalid,
    output            s_axis_tready,
    // IQ out (towards upack): {Q1, I1, Q0, I0} int16, sample 0 in bits 31:0
    output     [63:0] m_axis_tdata,
    output            m_axis_tvalid,
    input             m_axis_tready,
    // timebase
    input             adc_tick,        // one ADC sample (from us_capture, already gated with tb_run && !tb_start)
    output reg        tb_start,        // one-cycle pulse: RUN
    output reg        tb_run,
    output reg [31:0] ts_int,
    output reg [31:0] ts_frac,
    output reg [32:0] pcr_base,
    output reg [8:0]  pcr_ext,
    output reg [31:0] adc_count,       // ADC samples since RUN
    // side bus to us_capture
    output reg        cfg_we,
    output reg [7:0]  cfg_addr,
    output reg [31:0] cfg_data,
    output reg        win_we,
    output reg [7:0]  win_id,
    output reg [31:0] win_start,
    output reg [31:0] win_len,
    // counters for STATUS
    output reg [31:0] st_sent,         // host TS packets sent to the encoder
    output reg [31:0] st_underruns,    // null packets inserted
    output     [31:0] st_fifo_fill     // TS packets in the FIFO
);
    // ------------------------------------------------------------ enable, soft reset
    (* ASYNC_REG = "TRUE" *) reg [1:0] en_s = 2'b00;
    always @(posedge clk) en_s <= {en_s[0], enable};
    wire en = en_s[1];
    reg  rst = 1'b1;
    always @(posedge clk) rst <= !resetn || !en;

    // ------------------------------------------------------------ registers (CFG)
    localparam [31:0] TS_INC_DEF = 32'd2051122169;   // round(10.24e6 / 21442148 * 2^32)
    localparam [31:0] PCR_INC_DEF = 32'd338014518;   // round(27e6 / 21442148 * 2^28), Q4.28
    reg [3:0]  r_il;
    reg [15:0] r_gain;
    reg [3:0]  r_flags;
    reg [31:0] r_tsinc, r_pcrinc;

    // ------------------------------------------------------------ 64 -> 32 bit word serializer
    reg  [63:0] beat;
    reg         have, hi;
    wire [31:0] w_data = hi ? beat[63:32] : beat[31:0];
    wire        w_take;
    wire        beat_done = have && w_take && hi;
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

    // ------------------------------------------------------------ TS packet FIFO: 64 slots x 64 words
    // slot words 0..46: packet bytes (byte 4k+n in bits 8n+7:8n of word k), 47: command word 0, 48: crc_start
    reg [31:0] pk_ram [0:4095];
    reg        pk_we;
    reg [11:0] pk_wa, pk_ra;
    reg [31:0] pk_wd, pk_q;
    always @(posedge clk) begin
        if (pk_we) pk_ram[pk_wa] <= pk_wd;
        pk_q <= pk_ram[pk_ra];
    end
    reg [5:0]  wr_slot, rd_slot;
    reg [6:0]  pk_count;
    reg        pk_commit;              // parser: a packet is complete (one cycle after its last write is issued)
    wire       pk_free;                // byte source: done with slot rd_slot
    wire       pk_full = (pk_count == 7'd64);
    assign st_fifo_fill = {25'd0, pk_count};

    // ------------------------------------------------------------ command parser
    localparam P_HDR = 0, P_TS1 = 1, P_TSD = 2, P_CFG1 = 3, P_RUN1 = 4, P_WIN1 = 5, P_WIN2 = 6, P_WIN3 = 7;
    reg [2:0]  ps;
    reg [31:0] hdr;
    reg [5:0]  widx;
    reg [31:0] win_s1;
    wire [7:0] op = w_data[31:24];
    assign w_take = have && !(ps == P_HDR && op == 8'h10 && pk_full);
    always @(posedge clk) begin
        pk_we <= 1'b0; pk_commit <= 1'b0;
        cfg_we <= 1'b0; win_we <= 1'b0; tb_start <= 1'b0;
        if (rst) begin
            ps <= P_HDR; wr_slot <= 6'd0; tb_run <= 1'b0;
            r_il <= 4'b0101; r_gain <= 16'h4000; r_flags <= 4'd0;
            r_tsinc <= TS_INC_DEF; r_pcrinc <= PCR_INC_DEF;
        end else if (w_take) begin
            case (ps)
            P_HDR: begin
                hdr <= w_data;
                case (op)
                8'h10: begin pk_we <= 1'b1; pk_wa <= {wr_slot, 6'd47}; pk_wd <= w_data; ps <= P_TS1; end
                8'h11: ps <= P_CFG1;
                8'h12: ps <= P_RUN1;
                8'h13: ps <= P_WIN1;
                default: ps <= P_HDR;       // 0 (padding) or unknown: a one-word no-op
                endcase
            end
            P_TS1: begin pk_we <= 1'b1; pk_wa <= {wr_slot, 6'd48}; pk_wd <= w_data; widx <= 6'd0; ps <= P_TSD; end
            P_TSD: begin
                pk_we <= 1'b1; pk_wa <= {wr_slot, widx}; pk_wd <= w_data;
                widx <= widx + 1'b1;
                if (widx == 6'd46) begin pk_commit <= 1'b1; wr_slot <= wr_slot + 1'b1; ps <= P_HDR; end
            end
            P_CFG1: begin
                cfg_we <= 1'b1; cfg_addr <= hdr[23:16]; cfg_data <= w_data;
                case (hdr[23:16])
                8'd0: r_il <= w_data[3:0];
                8'd1: r_gain <= w_data[15:0];
                8'd2: r_flags <= w_data[3:0];
                8'd4: r_tsinc <= w_data;
                8'd5: r_pcrinc <= w_data;
                default: ;
                endcase
                ps <= P_HDR;
            end
            P_RUN1: begin tb_start <= 1'b1; tb_run <= 1'b1; ps <= P_HDR; end
            P_WIN1: begin win_s1 <= w_data; ps <= P_WIN2; end
            P_WIN2: begin
                win_we <= 1'b1; win_id <= hdr[7:0]; win_start <= win_s1; win_len <= w_data;
                ps <= P_WIN3;
            end
            P_WIN3: ps <= P_HDR;
            default: ps <= P_HDR;
            endcase
        end
    end
    always @(posedge clk) begin
        if (rst) begin
            pk_count <= 7'd0; rd_slot <= 6'd0;
        end else begin
            pk_count <= pk_count + pk_commit - pk_free;
            if (pk_free) rd_slot <= rd_slot + 1'b1;
        end
    end

    // ------------------------------------------------------------ timebase
    reg [27:0] pcr_frac;
    wire [32:0] pcr_sum = {5'd0, pcr_frac} + {1'b0, r_pcrinc};
    wire [9:0]  ext_sum = {1'b0, pcr_ext} + {5'd0, pcr_sum[32:28]};
    always @(posedge clk) begin
        if (rst || tb_start) begin
            ts_int <= 32'd0; ts_frac <= 32'd0; pcr_frac <= 28'd0; pcr_base <= 33'd0; pcr_ext <= 9'd0;
            adc_count <= 32'd0;
        end else if (tb_run && adc_tick) begin
            {ts_int, ts_frac} <= {ts_int, ts_frac} + {32'd0, r_tsinc};
            pcr_frac <= pcr_sum[27:0];
            if (ext_sum >= 10'd300) begin
                pcr_ext <= ext_sum - 10'd300;
                pcr_base <= pcr_base + 1'b1;
            end else
                pcr_ext <= ext_sum[8:0];
            adc_count <= adc_count + 1'b1;
        end
    end

    // ------------------------------------------------------------ interleaver RAM clear, encoder start
    reg [15:0] clr;                    // bit 15: done
    wire       clr_done = clr[15];
    always @(posedge clk) begin
        if (rst) clr <= 16'd0;
        else if (!clr_done) clr <= clr + 1'b1;
    end
    reg        go;                     // encoder running
    reg [3:0]  ctrl;                   // interleaver control word sent in the trailer
    reg [7:0]  il_i;                   // I
    reg [4:0]  il_j;                   // J
    always @(posedge clk) begin
        if (rst) begin
            go <= 1'b0;
        end else if (!go && tb_run && clr_done) begin
            go <= 1'b1;
            case (r_il)
            4'b0000, 4'b0001: begin ctrl <= r_il;    il_i <= 8'd128; il_j <= 5'd1; end
            4'b0010:          begin ctrl <= r_il;    il_i <= 8'd128; il_j <= 5'd2; end
            4'b0011:          begin ctrl <= r_il;    il_i <= 8'd64;  il_j <= 5'd2; end
            4'b0100:          begin ctrl <= r_il;    il_i <= 8'd128; il_j <= 5'd3; end
            4'b0101:          begin ctrl <= r_il;    il_i <= 8'd32;  il_j <= 5'd4; end
            4'b0111:          begin ctrl <= r_il;    il_i <= 8'd16;  il_j <= 5'd8; end
            4'b1001:          begin ctrl <= r_il;    il_i <= 8'd8;   il_j <= 5'd16; end
            default:          begin ctrl <= 4'b0110; il_i <= 8'd128; il_j <= 5'd4; end  // 128 x 4 (and > 128 x 4)
            endcase
        end
    end
    reg  [6:0] imask;                  // I - 1 (registered: off the interleaver's critical path)
    reg        go2;                    // go, one cycle later (imask valid)
    always @(posedge clk) begin
        imask <= il_i[6:0] - 1'b1;
        go2 <= go && !rst;
    end

    // ------------------------------------------------------------ byte source: packet reader, stamps, checksum
    reg        bs_valid;
    reg  [7:0] bs_byte;
    wire       bs_take;
    localparam B_IDLE = 0, B_START = 1, B_M1 = 2, B_M2 = 3, B_M3 = 4, B_M4 = 5, B_M5 = 6, B_M6 = 7, B_M7 = 8,
               B_RD = 9, B_RD1 = 10, B_RD2 = 11, B_FIN = 12;
    reg [3:0]  bst;
    reg        real_pkt;
    reg [5:0]  slot;
    reg [8:0]  bi;                     // index of the byte being produced
    reg [1:0]  st;                     // stamp type
    reg [8:0]  off, crcs;
    reg [31:0] tsl;
    reg [32:0] pb;
    reg [8:0]  pe;
    reg [31:0] pw0, pw1;
    reg [47:0] pnew;
    reg [31:0] crc;
    reg [7:0]  csum, next0;
    reg [7:0]  cs_a;
    wire [63:0] cs_rom_q;
    reg  [63:0] cs_q;
    wire [7:0]  cs_inv_q;
    j83b_cs_rom u_cs_rom(.a(cs_a), .q(cs_rom_q));
    j83b_cs_inv u_cs_inv(.a(csum ^ 8'h47), .q(cs_inv_q));
    always @(posedge clk) cs_q <= cs_rom_q;

    function [31:0] crc32_byte(input [31:0] c, input [7:0] b);
        integer k;
        reg [31:0] x;
        begin
            x = c ^ {24'd0, b};
            for (k = 0; k < 8; k = k + 1)
                x = x[0] ? ((x >> 1) ^ 32'hEDB88320) : (x >> 1);
            crc32_byte = x;
        end
    endfunction
    function [7:0] cs_contrib(input [63:0] r, input [7:0] b);
        integer k;
        reg [7:0] s;
        begin
            s = 8'd0;
            for (k = 0; k < 8; k = k + 1)
                if (b[7 - k]) s = s ^ r[8 * k +: 8];
            cs_contrib = s;
        end
    endfunction

    // the stamped byte at index bi (raw byte from the slot or the null packet)
    wire [7:0] raw = !real_pkt ? ((bi == 9'd1) ? 8'h1F : (bi == 9'd2) ? 8'hFF : (bi == 9'd3) ? 8'h10 : 8'hFF)
                               : pk_q[{bi[1:0], 3'b000} +: 8];
    wire [8:0] rel = bi - off;
    wire [8:0] rel4 = bi - off - 9'd4;
    wire       in_ts  = real_pkt && st == 2'd1 && bi >= off && bi < off + 9'd4;
    wire       in_crc = real_pkt && st == 2'd1 && bi >= off + 9'd4 && bi < off + 9'd8;
    wire       in_pcr = real_pkt && st == 2'd2 && bi >= off && bi < off + 9'd6;
    wire [31:0] crc_fin = ~crc;
    wire [7:0] stamped = in_ts  ? tsl[(5'd24 - {rel[1:0], 3'b000}) +: 8] :
                         in_crc ? crc_fin[{rel4[1:0], 3'b000} +: 8] :
                         in_pcr ? pnew[(6'd40 - {rel[2:0], 3'b000}) +: 8] : raw;
    wire       crc_on = real_pkt && st == 2'd1 && bi >= crcs && bi < off + 9'd4;
    // PCR field: bytes off .. off+5 out of the three words read
    wire [95:0] pwin = {pk_q, pw1, pw0};
    wire [47:0] pfld_le = pwin[{off[1:0], 3'b000} +: 48];
    wire [47:0] pfld = {pfld_le[7:0], pfld_le[15:8], pfld_le[23:16], pfld_le[31:24], pfld_le[39:32], pfld_le[47:40]};
    wire [9:0]  pext_s = {1'b0, pfld[8:0]} + {1'b0, pe};
    wire        pcarry = (pext_s >= 10'd300);

    always @(posedge clk) begin
        if (rst) begin
            bst <= B_IDLE; bs_valid <= 1'b0; next0 <= 8'h47; st_sent <= 32'd0; st_underruns <= 32'd0;
        end else begin
            if (bs_take) bs_valid <= 1'b0;
            case (bst)
            B_IDLE: if (go) bst <= B_START;
            B_START: if (!bs_valid) begin
                bs_byte <= next0; bs_valid <= 1'b1;
                bi <= 9'd1; csum <= 8'd0; crc <= 32'hFFFFFFFF;
                tsl <= ts_int; pb <= pcr_base; pe <= pcr_ext;
                st <= 2'd0;
                if (pk_count != 7'd0) begin
                    real_pkt <= 1'b1; slot <= rd_slot; pk_ra <= {rd_slot, 6'd47}; bst <= B_M1;
                end else begin
                    real_pkt <= 1'b0; st_underruns <= st_underruns + 1'b1; bst <= B_RD;
                end
            end
            B_M1: begin pk_ra <= {slot, 6'd48}; bst <= B_M2; end
            B_M2: begin                                        // pk_q = command word 0
                st <= pk_q[17:16]; off <= {1'b0, pk_q[7:0]};
                pk_ra <= {slot, pk_q[7:2]};
                bst <= B_M3;
            end
            B_M3: begin                                        // pk_q = crc_start
                crcs <= {1'b0, pk_q[7:0]};
                pk_ra <= {slot, off[7:2] + 6'd1};
                bst <= (st == 2'd2) ? B_M4 : B_RD;
            end
            B_M4: begin pw0 <= pk_q; pk_ra <= {slot, off[7:2] + 6'd2}; bst <= B_M5; end
            B_M5: begin pw1 <= pk_q; bst <= B_M6; end
            B_M6: begin                                        // pk_q = third word
                pnew <= {pfld[47:15] + pb + pcarry, 6'b111111, pcarry ? pext_s[8:0] - 9'd300 : pext_s[8:0]};
                bst <= B_RD;
            end
            B_RD: if (!bs_valid) begin
                pk_ra <= {slot, bi[7:2]}; cs_a <= bi[7:0] - 1'b1;
                bst <= B_RD1;
            end
            B_RD1: bst <= B_RD2;
            B_RD2: begin
                bs_byte <= stamped; bs_valid <= 1'b1;
                csum <= csum ^ cs_contrib(cs_q, stamped);
                if (crc_on) crc <= crc32_byte(crc, stamped);
                bi <= bi + 1'b1;
                bst <= (bi == 9'd187) ? B_FIN : B_RD;
            end
            B_FIN: begin
                next0 <= cs_inv_q;
                if (real_pkt) st_sent <= st_sent + 1'b1;
                bst <= B_START;
            end
            default: bst <= B_IDLE;
            endcase
        end
    end
    assign pk_free = (bst == B_FIN) && real_pkt && !rst;

    // ------------------------------------------------------------ bytes -> 7-bit symbols
    reg [14:0] acc;
    reg [3:0]  nb;
    wire       pk_take;
    wire [3:0] nb1 = pk_take ? nb - 4'd7 : nb;
    assign bs_take = go && bs_valid && (nb1 < 4'd7);
    wire       ps_valid = (nb >= 4'd7);
    wire [6:0] ps_sym = acc >> (nb - 4'd7);
    always @(posedge clk) begin
        if (rst) begin
            nb <= 4'd0; acc <= 15'd0;
        end else begin
            nb <= nb1 + (bs_take ? 4'd8 : 4'd0);
            if (bs_take) acc <= {acc[6:0], bs_byte};
        end
    end

    // ------------------------------------------------------------ RS(128,122) + interleaver + randomizer
    function [6:0] gfmul(input [6:0] a, input [6:0] b);   // GF(128), x^7 + x^3 + 1
        integer k;
        reg [6:0] r, x;
        begin
            r = 7'd0; x = a;
            for (k = 0; k < 7; k = k + 1) begin
                if (b[k]) r = r ^ x;
                x = x[6] ? ({x[5:0], 1'b0} ^ 7'h09) : {x[5:0], 1'b0};
            end
            gfmul = r;
        end
    endfunction
    localparam [6:0] G1 = 7'h3e, G2 = 7'h2e, G3 = 7'h62, G4 = 7'h46, G5 = 7'h0b, A3 = 7'h08, A6 = 7'h40;

    reg  [6:0]  il_ram [0:32767];
    reg  [14:0] il_a;
    reg         il_we;
    reg  [6:0]  il_d, il_q;
    always @(posedge clk) begin
        if (il_we) il_ram[il_a] <= il_d;
        il_q <= il_ram[il_a];
    end
    reg  [8:0]  ptr [0:127];           // branch write/read pointer
    reg  [6:0]  cw;                    // codeword symbol index 0..127
    reg  [6:0]  par0, par1, par2, par3, par4, ext;
    reg  [13:0] fk;                    // data symbol index in the frame 0..11263
    reg  [6:0]  r0, r1, r2;            // randomizer
    reg  [14:0] base;                  // branch base address
    reg  [6:0]  qd;
    reg  [6:0]  qb;
    reg  [1:0]  qs;
    reg         nvalid;
    reg  [6:0]  nsym;
    wire        n_take;
    reg  [6:0]  bb;                    // branch: cw mod I
    reg  [8:0]  blen;                  // branch length b * J
    wire [8:0]  pcur = ptr[bb];
    wire        q_go = go2 && qs == 2'd0 && (!nvalid || n_take) && (cw >= 7'd122 || ps_valid);
    assign pk_take = q_go && (cw < 7'd122);
    wire [6:0]  qdin = (cw < 7'd122) ? ps_sym : (cw < 7'd127) ? par0 : ext;
    wire [6:0]  fb = qdin ^ par0;
    wire [6:0]  bnext = (cw + 1'b1) & imask;
    always @(posedge clk) begin
        il_we <= 1'b0;
        if (n_take) nvalid <= 1'b0;
        if (rst) begin
            qs <= 2'd0; nvalid <= 1'b0; cw <= 7'd0; fk <= 14'd0;
            {par0, par1, par2, par3, par4, ext} <= 42'd0;
            {r0, r1, r2} <= {3{7'h7F}};
            base <= 15'd0; bb <= 7'd0; blen <= 9'd0;
            if (!clr_done) begin
                il_we <= 1'b1; il_a <= clr[14:0]; il_d <= 7'd0;
                ptr[clr[6:0]] <= 9'd0;
            end
        end else if (!clr_done) begin
            il_we <= 1'b1; il_a <= clr[14:0]; il_d <= 7'd0;
            ptr[clr[6:0]] <= 9'd0;
        end else begin
            case (qs)
            2'd0: if (q_go) begin
                // RS
                if (cw < 7'd122) begin
                    par0 <= par1 ^ gfmul(fb, G1);
                    par1 <= par2 ^ gfmul(fb, G2);
                    par2 <= par3 ^ gfmul(fb, G3);
                    par3 <= par4 ^ gfmul(fb, G4);
                    par4 <= gfmul(fb, G5);
                end else begin
                    par0 <= par1; par1 <= par2; par2 <= par3; par3 <= par4; par4 <= 7'd0;
                end
                ext <= (cw < 7'd127) ? (gfmul(ext, A6) ^ qdin) : 7'd0;
                cw <= cw + 1'b1;
                // interleaver: branch bb, a FIFO of bb*J symbols at base .. base + bb*J - 1
                qd <= qdin; qb <= bb;
                if (bb != 7'd0) begin
                    il_we <= 1'b1; il_a <= base + {6'd0, pcur}; il_d <= qdin;
                    ptr[bb] <= (pcur + 1'b1 == blen) ? 9'd0 : pcur + 1'b1;
                end
                base <= (bnext == 7'd0) ? 15'd0 : base + {6'd0, blen};
                bb <= bnext; blen <= bnext * il_j;
                qs <= 2'd1;
            end
            2'd1: qs <= 2'd2;              // RAM access
            2'd2: begin                    // il_q valid
                nsym <= ((qb == 7'd0) ? qd : il_q) ^ r2;
                nvalid <= 1'b1;
                if (fk == 14'd11263) begin
                    fk <= 14'd0; {r0, r1, r2} <= {3{7'h7F}};
                end else begin
                    fk <= fk + 1'b1;
                    r0 <= gfmul(r2, A3); r1 <= r0 ^ r2; r2 <= r1;
                end
                qs <= 2'd0;
            end
            default: qs <= 2'd0;
            endcase
        end
    end

    // ------------------------------------------------------------ FEC frame assembly (bit serial) + trellis
    localparam [31:0] SYNC256 = 32'h71E84DD4;
    localparam T_FILL = 0, T_TREL = 1, T_PUSH = 2;
    reg [1:0]  tst;
    reg [6:0]  sreg;
    reg [2:0]  sn;
    reg [37:0] g;
    reg [5:0]  pos;
    reg [11:0] gi;
    reg [5:0]  tcnt;                   // trailer bits used in this frame
    wire [39:0] trailer = {SYNC256, ctrl, 4'd0};
    reg        xp, yp;
    reg [3:0]  bsi, bsq;               // BCC states
    reg [39:0] tsyms;                  // 5 symbols {kq, ki}, symbol 0 in bits 7:0
    reg [2:0]  tpc;
    wire       tgroup = (gi >= 12'd2071);
    wire       spos = (pos < 6'd26) && (pos[2:1] == 2'b00);
    assign n_take = (tst == T_FILL) && (pos != 6'd38) && !(tgroup && spos) && (sn == 3'd0) && nvalid;
    // symbol FIFO
    reg [7:0]  sf_d [0:31];
    reg [4:0]  sf_wp, sf_rp;
    reg [5:0]  sf_n;
    wire       sf_push = (tst == T_PUSH);
    wire       sf_pop;
    wire [7:0] sf_head = sf_d[sf_rp];

    // trellis: 38 bits (g[0] first) -> 5 labels, exactly as Trellis::group in src/j83b.rs
    reg [7:0]  lab [0:4];
    reg        nxp, nyp;
    reg [3:0]  nbi, nbq;
    reg [3:0]  xs, ys;
    reg [4:0]  u, v;
    integer    t;
    reg        w_, z_, x_, y_, g1_, g2_;
    reg [3:0]  s_;
    reg [5:0]  bo;
    always @* begin
        nxp = xp; nyp = yp;
        for (t = 0; t < 4; t = t + 1) begin
            w_ = g[8 * t]; z_ = g[8 * t + 1];
            x_ = w_ ^ nxp ^ (z_ & (nxp ^ nyp));
            y_ = z_ ^ x_ ^ nxp ^ nyp;
            xs[t] = x_; ys[t] = y_;
            nxp = x_; nyp = y_;
        end
        // BCC, generators 25 / 37 octal: g1 = x ^ x2 ^ x4, g2 = x ^ x1 ^ x2 ^ x3 ^ x4 (s bit0 = x[n-1])
        s_ = bsi;
        for (t = 0; t < 4; t = t + 1) begin
            g1_ = xs[t] ^ s_[1] ^ s_[3];
            g2_ = xs[t] ^ s_[0] ^ s_[1] ^ s_[2] ^ s_[3];
            if (t < 3) u[t] = g2_; else begin u[3] = g1_; u[4] = g2_; end
            s_ = {s_[2:0], xs[t]};
        end
        nbi = s_;
        s_ = bsq;
        for (t = 0; t < 4; t = t + 1) begin
            g1_ = ys[t] ^ s_[1] ^ s_[3];
            g2_ = ys[t] ^ s_[0] ^ s_[1] ^ s_[2] ^ s_[3];
            if (t < 3) v[t] = g2_; else begin v[3] = g1_; v[4] = g2_; end
            s_ = {s_[2:0], ys[t]};
        end
        nbq = s_;
        for (t = 0; t < 5; t = t + 1) begin
            bo = (t < 4) ? 8 * t + 2 : 32;
            // lab = c7 c6 c5 u c3 c2 c1 v, (c5, c6, c7) = g[bo..bo+2], (c1, c2, c3) = g[bo+3..bo+5]
            lab[t] = {g[bo + 2], g[bo + 1], g[bo], u[t], g[bo + 5], g[bo + 4], g[bo + 3], v[t]};
        end
    end
    wire [7:0] kk0, kk1, kk2, kk3, kk4;
    j83b_label_inv u_li0(.lab(lab[0]), .kk(kk0));
    j83b_label_inv u_li1(.lab(lab[1]), .kk(kk1));
    j83b_label_inv u_li2(.lab(lab[2]), .kk(kk2));
    j83b_label_inv u_li3(.lab(lab[3]), .kk(kk3));
    j83b_label_inv u_li4(.lab(lab[4]), .kk(kk4));

    always @(posedge clk) begin
        if (rst) begin
            tst <= T_FILL; sn <= 3'd0; pos <= 6'd0; gi <= 12'd0;
            xp <= 1'b0; yp <= 1'b0; bsi <= 4'd0; bsq <= 4'd0;
            tcnt <= 6'd0;
        end else begin
            case (tst)
            T_FILL: if (go) begin
                if (pos == 6'd38) tst <= T_TREL;
                else if (tgroup && spos) begin
                    g[pos] <= trailer[6'd39 - tcnt]; tcnt <= tcnt + 1'b1; pos <= pos + 1'b1;
                end else if (sn != 3'd0) begin
                    g[pos] <= sreg[6]; sreg <= {sreg[5:0], 1'b0}; sn <= sn - 1'b1; pos <= pos + 1'b1;
                end else if (nvalid) begin
                    sreg <= nsym; sn <= 3'd7;
                end
            end
            T_TREL: if (sf_n <= 6'd27) begin
                xp <= nxp; yp <= nyp; bsi <= nbi; bsq <= nbq;
                tsyms <= {kk4, kk3, kk2, kk1, kk0};
                tpc <= 3'd0;
                tst <= T_PUSH;
            end
            T_PUSH: begin
                tsyms <= {8'd0, tsyms[39:8]};
                tpc <= tpc + 1'b1;
                if (tpc == 3'd4) begin
                    pos <= 6'd0;
                    if (gi == 12'd2075) begin gi <= 12'd0; tcnt <= 6'd0; end
                    else gi <= gi + 1'b1;
                    tst <= T_FILL;
                end
            end
            default: tst <= T_FILL;
            endcase
        end
    end
    always @(posedge clk) begin
        if (rst) begin
            sf_wp <= 5'd0; sf_rp <= 5'd0; sf_n <= 6'd0;
        end else begin
            if (sf_push) begin sf_d[sf_wp] <= tsyms[7:0]; sf_wp <= sf_wp + 1'b1; end
            if (sf_pop) sf_rp <= sf_rp + 1'b1;
            sf_n <= sf_n + sf_push - sf_pop;
        end
    end

    // ------------------------------------------------------------ RRC interpolator x4
    // y[4n+p] = sum_{t=0..41} h[4t+p] * a[n-t], a = 2k - 15 per axis; 14 MAC lanes x 3 cycles per output sample.
    // out = sat16((y * GAIN + 2^19) >> 20). See src/fpga_model.rs (rrc_interp) for the bit-exact model.
    reg        primed;
    reg [8:0]  starve;                 // symbol FIFO was empty when the filter needed a symbol (debug)
    reg signed [4:0] hi_ [0:41];
    reg signed [4:0] hq_ [0:41];
    reg        rbusy;
    reg [1:0]  rp, rc;
    reg [4:0]  ocount;                 // output FIFO entries + reserved
    wire       sym_start = primed && !rbusy && (ocount <= 5'd12);
    assign sf_pop = sym_start && (sf_n != 6'd0);
    wire [3:0] ki0 = sf_head[3:0];
    wire [3:0] kq0 = r_flags[0] ? ~sf_head[7:4] : sf_head[7:4];   // invert spectrum: kq -> 15 - kq
    wire signed [5:0] ai6 = $signed({1'b0, ki0, 1'b0}) - 6'sd15;
    wire signed [5:0] aq6 = $signed({1'b0, kq0, 1'b0}) - 6'sd15;
    wire signed [4:0] ai = r_flags[2] ? 5'sd15 : (sf_n == 6'd0) ? 5'sd0 : ai6[4:0];
    wire signed [4:0] aq = r_flags[2] ? 5'sd15 : (sf_n == 6'd0) ? 5'sd0 : aq6[4:0];
    integer m;
    always @(posedge clk) begin
        if (rst) begin
            primed <= 1'b0; rbusy <= 1'b0; starve <= 9'd0;
            for (m = 0; m < 42; m = m + 1) begin hi_[m] <= 5'sd0; hq_[m] <= 5'sd0; end
        end else begin
            if (go && sf_n >= 6'd16) primed <= 1'b1;
            if (sym_start) begin
                for (m = 41; m > 0; m = m - 1) begin hi_[m] <= hi_[m - 1]; hq_[m] <= hq_[m - 1]; end
                hi_[0] <= ai; hq_[0] <= aq;
                if (sf_n == 6'd0 && starve != 9'h1FF) starve <= starve + 1'b1;
                rbusy <= 1'b1; rp <= 2'd0; rc <= 2'd0;
            end else if (rbusy) begin
                if (rc == 2'd2) begin
                    rc <= 2'd0; rp <= rp + 1'b1;
                    if (rp == 2'd3) rbusy <= 1'b0;
                end else
                    rc <= rc + 1'b1;
            end
        end
    end
    // lanes
    wire issue = rbusy;
    reg  s0_v, s0_first, s0_last;
    reg  s1_v, s1_first, s1_last;
    reg  s2_last;
    reg  signed [17:0] cf [0:13];
    reg  signed [4:0]  xi [0:13];
    reg  signed [4:0]  xq [0:13];
    reg  signed [22:0] pi_ [0:13];
    reg  signed [22:0] pq_ [0:13];
    reg  signed [27:0] ai_ [0:13];
    reg  signed [27:0] aq_ [0:13];
    wire signed [17:0] cfw [0:13];
    genvar L;
    generate for (L = 0; L < 14; L = L + 1) begin : lane
        wire [7:0] ca = {rc, 6'd0} - {rc, 3'd0} + L * 4 + {6'd0, rp};                       // 4*(14c+L)+p
        j83b_rrc_coef u_c(.a(ca), .q(cfw[L]));
        always @(posedge clk) begin
            cf[L] <= cfw[L];
            xi[L] <= hi_[14 * rc + L];
            xq[L] <= hq_[14 * rc + L];
            pi_[L] <= cf[L] * xi[L];
            pq_[L] <= cf[L] * xq[L];
            if (s1_v) begin
                ai_[L] <= s1_first ? pi_[L] : ai_[L] + pi_[L];
                aq_[L] <= s1_first ? pq_[L] : aq_[L] + pq_[L];
            end
        end
    end endgenerate
    reg  s3_v, s4_v, s4b_v, s5_v, s6_v;
    reg  signed [29:0] ua_i, ub_i, ua_q, ub_q;
    reg  signed [29:0] t0i, t1i, t2i, t3i, t4i, t0q, t1q, t2q, t3q, t4q;
    reg  signed [29:0] yi, yq;
    reg  signed [46:0] mi, mq;
    function [15:0] sat16(input signed [46:0] x);
        reg signed [46:0] y;
        begin
            y = (x + 47'sd524288) >>> 20;
            if (y > 47'sd32767) sat16 = 16'h7FFF;
            else if (y < -47'sd32768) sat16 = 16'h8000;
            else sat16 = y[15:0];
        end
    endfunction
    reg  [31:0] osamp;
    always @(posedge clk) begin
        if (rst) begin
            s0_v <= 1'b0; s1_v <= 1'b0; s2_last <= 1'b0; s3_v <= 1'b0; s4_v <= 1'b0; s4b_v <= 1'b0; s5_v <= 1'b0; s6_v <= 1'b0;
        end else begin
            s0_v <= issue; s0_first <= (rc == 2'd0); s0_last <= (rc == 2'd2);
            s1_v <= s0_v; s1_first <= s0_first; s1_last <= s0_last;
            s2_last <= s1_v && s1_last;
            s3_v <= s2_last;
            t0i <= ai_[0] + ai_[1] + ai_[2]; t1i <= ai_[3] + ai_[4] + ai_[5]; t2i <= ai_[6] + ai_[7] + ai_[8];
            t3i <= ai_[9] + ai_[10] + ai_[11]; t4i <= ai_[12] + ai_[13];
            t0q <= aq_[0] + aq_[1] + aq_[2]; t1q <= aq_[3] + aq_[4] + aq_[5]; t2q <= aq_[6] + aq_[7] + aq_[8];
            t3q <= aq_[9] + aq_[10] + aq_[11]; t4q <= aq_[12] + aq_[13];
            s4_v <= s3_v;
            ua_i <= t0i + t1i + t2i; ub_i <= t3i + t4i; ua_q <= t0q + t1q + t2q; ub_q <= t3q + t4q;
            s4b_v <= s4_v;
            yi <= ua_i + ub_i; yq <= ua_q + ub_q;
            s5_v <= s4b_v;
            mi <= yi * $signed({1'b0, r_gain}); mq <= yq * $signed({1'b0, r_gain});
            s6_v <= s5_v;
            osamp <= {sat16(mq), sat16(mi)};
        end
    end
    // output FIFO (16 samples) and beat packing
    reg [31:0] of_d [0:15];
    reg [3:0]  of_wp, of_rp;
    reg [4:0]  of_n;
    wire       copy = r_flags[1];
    wire       beat_ok = copy ? (of_n >= 5'd1) : (of_n >= 5'd2);
    wire       out_fire = en && m_axis_tready && primed;
    wire       of_pop1 = out_fire && beat_ok;
    wire [1:0] npop = of_pop1 ? (copy ? 2'd1 : 2'd2) : 2'd0;
    reg [15:0] ostarve;                // zero beats sent after the first filter output (should stay 0)
    reg        oflow;
    always @(posedge clk) begin
        if (rst) begin
            of_wp <= 4'd0; of_rp <= 4'd0; of_n <= 5'd0; ocount <= 5'd0; ostarve <= 16'd0; oflow <= 1'b0;
        end else begin
            if (s6_v) begin of_d[of_wp] <= osamp; of_wp <= of_wp + 1'b1; end
            of_rp <= of_rp + npop;
            of_n <= of_n + s6_v - npop;
            ocount <= ocount + (sym_start ? 5'd4 : 5'd0) - npop;
            if (of_pop1) oflow <= 1'b1;
            if (out_fire && !beat_ok && oflow) ostarve <= ostarve + 1'b1;
        end
    end
    wire [31:0] o0 = of_d[of_rp];
    wire [31:0] o1 = of_d[of_rp + 1'b1];
    wire [63:0] ob = !(primed && beat_ok) ? 64'd0 : copy ? {o0, o0} : {o1, o0};

    // ------------------------------------------------------------ bypass
    assign m_axis_tdata  = en ? ob : s_axis_tdata;
    assign m_axis_tvalid = en ? 1'b1 : s_axis_tvalid;
    assign s_axis_tready = en ? (s_ready_int && !rst) : m_axis_tready;
endmodule
