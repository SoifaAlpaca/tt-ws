`default_nettype none
`timescale 1ns / 1ps
`ifndef TB_REF_BITS
`define TB_REF_BITS 8
`endif

/* Testbench wrapper: instantiates the design and exposes the pins to cocotb (test.py). */
module tb ();

  initial begin
    $dumpfile("tb.fst");
    $dumpvars(0, tb);
    #1;
  end

  reg clk;
  reg rst_n;
  reg ena;
  reg [7:0] ui_in;
  reg ref_ext;      // uio[0] REF_EXT
  reg ref_sel;      // uio[1] REF_SEL
  reg kick;         // uio[2] KICK
  reg kdco2;        // uio[3] KDCO_X2
  wire [7:0] uio_in = {4'b0000, kdco2, kick, ref_sel, ref_ext};
  wire [7:0] uo_out;
  wire [7:0] uio_out;
  wire [7:0] uio_oe;
`ifdef GL_TEST
  wire VPWR = 1'b1;
  wire VGND = 1'b0;
`endif

  tt_um_sofiainacio_adpll
`ifndef GL_TEST
  // Internal reference = clk/256 instead of clk/8192 so RTL simulation is fast.
  // The NCO scales with REF_BITS, so small-signal loop dynamics (per REF period) are identical;
  // only the FCW ceiling (clk/8) is lower. Always also run `make TB_REF_BITS=13` before submitting.
  // `make TB_REF_BITS=13` simulates the real chip size (slow).
  #(.REF_BITS(`TB_REF_BITS))
`endif
  user_project (
`ifdef GL_TEST
      .VPWR(VPWR),
      .VGND(VGND),
`endif
      .ui_in  (ui_in),
      .uo_out (uo_out),
      .uio_in (uio_in),
      .uio_out(uio_out),
      .uio_oe (uio_oe),
      .ena    (ena),
      .clk    (clk),
      .rst_n  (rst_n)
  );

endmodule
