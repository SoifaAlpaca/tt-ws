/*
 * Copyright (c) 2026 Sofia Inácio
 * SPDX-License-Identifier: Apache-2.0
 *
 * All-digital PLL / frequency synthesizer demonstrator.
 *
 *   REF (internal clk/2^REF_BITS, or external pin)
 *     -> phase detector (reference phase  R += N per REF edge,
 *                        NCO phase        C + acc/2^W,
 *                        error e = R - phase, saturating = acts as a PFD)
 *     -> digital PI loop filter (Kp, Ki selectable on DIP switches)
 *     -> NCO (phase accumulator clocked by clk) = the "DCO"
 *     -> FOUT = N x f_REF
 *
 * The loop is a type-II, second-order PLL updated once per REF period.
 * Normalised per-update gains (DCO gain folded in):
 *     kp = 2^-(KP_SEL+1)        = 1/2, 1/4, 1/8, 1/16
 *     ki = 2^-(2*KI_SEL+4)      = 1/16, 1/64, 1/256, 1/1024
 *     zeta ~ kp / (2*sqrt(ki)),  wn ~ sqrt(ki) rad per REF period
 * so the DIP switches move the loop from overdamped to strongly peaking.
 */

`default_nettype none

module tt_um_sofiainacio_adpll #(
    parameter REF_BITS = 13      // internal REF = clk / 2^REF_BITS (8.192 MHz -> 1 kHz)
) (
    input  wire [7:0] ui_in,     // N[3:0], KP_SEL[1:0], KI_SEL[1:0]
    output wire [7:0] uo_out,    // FOUT, FB, REF, LOCK, SLIP, UP, DAC_F, DAC_E
    input  wire [7:0] uio_in,    // REF_EXT, REF_SEL, KICK, KDCO_X2
    output wire [7:0] uio_out,
    output wire [7:0] uio_oe,
    input  wire       ena,
    input  wire       clk,
    input  wire       rst_n
);

  // ---------------------------------------------------------------- sizes
  localparam W     = REF_BITS + 11;   // NCO accumulator: DCO gain = 2^-11 cycle/LSB/update
  localparam F     = 8;               // fractional phase bits used by the detector
  localparam DW    = 8;               // integer phase-difference counter (+-128 cycles)
  localparam EW    = DW + F + 1;      // phase error width (signed)
  localparam IFRAC = 7;               // extra fractional bits in the integrator
  localparam FW    = W - 3;           // FCW width: FOUT <= clk/8
  localparam IW    = FW + IFRAC;      // integrator width (unsigned, clamped >= 0)
  localparam SW    = ((FW > EW + 2) ? FW : EW + 2) + 2;  // FCW sum width (no overflow)
  localparam SH    = W - REF_BITS - 3;                 // DAC_F scale: N=16 -> code 128

  // ------------------------------------------------------- input registers
  reg [7:0] cfg;                       // DIP switches, registered
  reg       ref_sel, kdco2;            // jumpers on uio
  reg [2:0] ref_s;                     // REF_EXT synchroniser + edge detect
  reg [2:0] kick_s;                    // KICK synchroniser + edge detect
  reg       kick_pend;                 // KICK edge seen, applied at the next REF update

  always @(posedge clk) begin
    if (!rst_n) begin
      cfg <= 8'd0; ref_sel <= 1'b0; kdco2 <= 1'b0;
      ref_s <= 3'd0; kick_s <= 3'd0;
    end else begin
      cfg     <= ui_in;
      ref_sel <= uio_in[1];
      kdco2   <= uio_in[3];
      ref_s   <= {ref_s[1:0], uio_in[0]};
      kick_s  <= {kick_s[1:0], uio_in[2]};
    end
  end

  wire [4:0] n_val  = (cfg[3:0] == 4'd0) ? 5'd16 : {1'b0, cfg[3:0]};
  wire [1:0] kp_sel = cfg[5:4];
  wire [1:0] ki_sel = cfg[7:6];

  // ------------------------------------------------------------ reference
  reg [REF_BITS-1:0] refcnt;
  always @(posedge clk) begin
    if (!rst_n) refcnt <= 0;
    else        refcnt <= refcnt + 1'b1;
  end

  wire int_tick = (refcnt == {1'b0, {(REF_BITS-1){1'b1}}});  // just before MSB rises
  wire ext_tick = ref_s[1] & ~ref_s[2];
  wire tick     = ref_sel ? ext_tick : int_tick;
  wire ref_out  = ref_sel ? ref_s[1] : refcnt[REF_BITS-1];

  // --------------------------------------------------- loop filter output
  reg  signed [EW-1:0] e;              // phase error, F fractional bits (cycles)
  reg         [IW-1:0] integ;          // integrator, IFRAC fractional bits (FCW units)

  // proportional path: P = 8*kp*e  (FCW LSBs)
  reg  signed [EW+1:0] p_term;
  always @(*) begin
    case (kp_sel)
      2'd0:    p_term = {e, 2'b00};                    // kp = 1/2
      2'd1:    p_term = {e[EW-1], e, 1'b0};            // kp = 1/4
      2'd2:    p_term = {{2{e[EW-1]}}, e};             // kp = 1/8
      default: p_term = {{3{e[EW-1]}}, e[EW-1:1]};     // kp = 1/16
    endcase
  end

  // FCW = integrator + P, clamped to 0 .. 2^FW-1
  // (operands are signed: Verilog sign-extends them to the result width)
  /* verilator lint_off WIDTHEXPAND */
  wire signed [SW-1:0] f_sum = $signed({2'b00, integ[IW-1:IFRAC]}) + p_term;
  /* verilator lint_on WIDTHEXPAND */
  wire [FW-1:0] fcw = f_sum[SW-1] ? {FW{1'b0}} :              // negative -> 0
                      (|f_sum[SW-2:FW]) ? {FW{1'b1}} : f_sum[FW-1:0];  // too big -> max

  // ------------------------------------------------------------------ NCO
  reg  [W-1:0] acc;
  wire         kick_now = tick & kick_pend;
  wire [W-1:0] nco_step = kdco2 ? {2'b00, fcw, 1'b0} : {3'b000, fcw};
  wire [W:0]   acc_sum  = {1'b0, acc} + {1'b0, nco_step};
  // KICK: +1/2 cycle phase jump of the NCO (flip the MSB, count the extra carry)
  wire [W-1:0] acc_next = {acc_sum[W-1] ^ kick_now, acc_sum[W-2:0]};
  wire [1:0]   wraps    = {1'b0, acc_sum[W]} + {1'b0, kick_now & acc_sum[W-1]};
  wire         wrap     = |wraps;               // a FOUT cycle completed

  // ------------------------------------------- phase detector (R - C - frac)
  reg  signed [DW-1:0] dint;                    // integer cycles: REF phase - NCO phase
  wire signed [DW+1:0] d_sum = {{2{dint[DW-1]}}, dint}
                             + (tick ? $signed({5'd0, n_val}) : $signed(10'sd0))
                             - $signed({8'd0, wraps});
  wire d_hi = (d_sum >  $signed(10'sd127));
  wire d_lo = (d_sum < -$signed(10'sd128));
  wire signed [DW-1:0] dint_next = d_hi ? 8'sd127 : d_lo ? -8'sd128 : d_sum[DW-1:0];

  wire signed [EW-1:0] e_new = {dint_next[DW-1], dint_next, {F{1'b0}}} - $signed({{(EW-F){1'b0}}, acc_next[W-1:W-F]});
  wire small_err = (&e_new[EW-1:6]) | ~(|e_new[EW-1:6]);  // |e| < 1/4 cycle

  // integrator increment: 8*ki*e expressed with IFRAC fractional bits
  reg signed [EW+5:0] i_inc;
  always @(*) begin
    case (ki_sel)
      2'd0:    i_inc = {e, 6'd0};                      // ki = 1/16
      2'd1:    i_inc = {{2{e[EW-1]}}, e, 4'd0};        // ki = 1/64
      2'd2:    i_inc = {{4{e[EW-1]}}, e, 2'd0};        // ki = 1/256
      default: i_inc = {{6{e[EW-1]}}, e};              // ki = 1/1024
    endcase
  end
  /* verilator lint_off WIDTHEXPAND */
  wire signed [IW+1:0] i_sum = $signed({2'b00, integ}) + i_inc;
  /* verilator lint_on WIDTHEXPAND */

  // ----------------------------------------------------- state registers
  reg       tick_d;
  reg       fb_r;                      // registered FB (glitch-free scope output)
  wire      fb;
  reg [3:0] lockcnt;
  reg [4:0] fbcnt;
  wire      locked = &lockcnt;

  always @(posedge clk) begin
    if (!rst_n) begin
      acc <= 0; dint <= 0; e <= 0; integ <= 0;
      tick_d <= 1'b0; kick_pend <= 1'b0; lockcnt <= 4'd0; fbcnt <= 5'd0;
      fb_r <= 1'b0;
    end else begin
      acc    <= acc_next;
      dint   <= dint_next;
      tick_d <= tick;
      fb_r   <= fb;

      // a KICK rising edge (even a short pulse) is held until the next REF update
      if (kick_s[1] & ~kick_s[2]) kick_pend <= 1'b1;
      else if (tick)              kick_pend <= 1'b0;

      if (tick) begin
        e         <= e_new;
        lockcnt   <= small_err ? (locked ? lockcnt : lockcnt + 1'b1) : 4'd0;
      end

      // integrator, one clock after the new error (anti-windup clamp)
      if (tick_d)
        integ <= i_sum[IW+1] ? {IW{1'b0}} : i_sum[IW] ? {IW{1'b1}} : i_sum[IW-1:0];

      // feedback divider FOUT / N, re-aligned to REF while locked
      if (tick && locked)
        fbcnt <= (dint_next != 0) ? n_val - 1'b1 : 5'd0;
      else if (wrap)
        fbcnt <= (fbcnt >= n_val - 1'b1) ? 5'd0 : fbcnt + 1'b1;
    end
  end

  // ---------------------------------------------- outputs and debug DACs
  wire fout = ~acc[W-1];                                  // rises when a cycle completes
  assign fb = (n_val == 5'd1) ? fout : (fbcnt < ((n_val + 1'b1) >> 1));
  wire up   = ~e[EW-1] & (|e);                            // NCO lags: speeding up
  wire slip = (dint == 8'sd127) | (dint == -8'sd128);     // detector saturated

  // DAC_F: frequency word, 8 codes per x1 of N (N=16 -> 128 -> ~1.65 V)
  wire [FW+8:0] fcw_pad = {9'd0, fcw};
  wire [7:0] dac_f_val = (|fcw_pad[FW+8:SH+8]) ? 8'hFF : fcw_pad[SH+7:SH];
  wire _unused_fcw = &{fcw_pad[SH-1:0], 1'b0};
  // DAC_E: phase error, 32 codes per cycle, 128 = zero
  wire signed [EW-4:0] e_sc = e[EW-1:3];               // e / 8
  wire [7:0] dac_e_val = (e_sc >  $signed(14'sd127)) ? 8'hFF :
                         (e_sc < -$signed(14'sd128)) ? 8'h00 : {~e_sc[7], e_sc[6:0]};

  // first-order sigma-delta modulators (filter with RC on the board)
  reg [8:0] sd_f, sd_e;
  always @(posedge clk) begin
    if (!rst_n) begin
      sd_f <= 9'd0; sd_e <= 9'd0;
    end else begin
      sd_f <= {1'b0, sd_f[7:0]} + {1'b0, dac_f_val};
      sd_e <= {1'b0, sd_e[7:0]} + {1'b0, dac_e_val};
    end
  end

  assign uo_out  = {sd_e[8], sd_f[8], up, slip, locked, ref_out, fb_r, fout};
  assign uio_out = {2'b00, tick_d, ~fout, 4'b0000};
  assign uio_oe  = 8'b0011_0000;

  wire _unused = &{ena, uio_in[7:4], 1'b0};

endmodule
