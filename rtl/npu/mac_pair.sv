// Two processing elements on one MAC16 in its dual 8x8 mode.
//
// With MODE_8x8 set, the MAC16's 16x16 multiplier works as two independent signed 8x8 multipliers:
//   top    = A[15:8] * B[15:8]  -> O[31:16]
//   bottom = A[7:0]  * B[7:0]   -> O[15:0]
// (Radiant's simulation model, MPY16X16.v: MPY_F and MPY_G.) The same weight goes to both halves
// and each half gets the activation of a different image, so one pass over the weights serves
// two images.
//
// The MAC16 also splits its accumulator in two, and 16 bits per half are too few for a layer's
// sum. The two accumulators are therefore built from logic cells, ACC_W bits each, and the MAC16
// supplies only the products (inputs registered inside it, products straight out).
//
// ACC_W is a build decision. The model compiler proves a bound on every sum of a model
// (tools/acc_bound.lua) and the host refuses a model that needs more bits than the chip has.
// Arithmetic is modulo 2^ACC_W, so a sum that fits at the end is correct even if a partial sum
// did not fit on the way.
//
// A logic-cell accumulator can be cleared for free (the flip-flops have a reset input) but not
// loaded: a load would need one more multiplexer per bit. So `load` clears, and the requantizer
// adds the start value when it takes the sum (requant_unit, ADD = 1).
//
//   clock k     en, a_lo, a_hi and b at the ports
//   clock k+1   operands in the MAC16's input registers, products at its outputs
//   clock k+2   the accumulators include the products
//
//   clock k     load
//   clock k+1   both accumulators are zero
//
// A clear takes the place of an addition, so the rule of mac_acc holds here too: operands
// presented one clock before a load are lost, and operands presented with it belong to the new sum.
module mac_pair #(
  parameter int ACC_W = 24
) (
  input  logic               clk,
  input  logic               load,     // start a new sum in both halves
  input  logic               en,       // the operands are valid
  input  logic signed [7:0]  a_lo,     // activation of image 1 (bottom half)
  input  logic signed [7:0]  a_hi,     // activation of image 2 (top half)
  input  logic signed [7:0]  b,        // the weight, shared
  output logic signed [ACC_W-1:0] acc_lo,
  output logic signed [ACC_W-1:0] acc_hi
);
  logic [31:0] o;
  logic        pv;                     // the products at the outputs of the MAC16 are valid

  MAC16 #(
    .A_REG("0b1"), .B_REG("0b1"), .C_REG("0b0"), .D_REG("0b0"),
    .TOP_8x8_MULT_REG("0b0"), .BOT_8x8_MULT_REG("0b0"),
    .PIPELINE_16x16_MULT_REG1("0b0"), .PIPELINE_16x16_MULT_REG2("0b0"),
    .TOPOUTPUT_SELECT("0b10"), .BOTOUTPUT_SELECT("0b10"),          // O = the two 8x8 products
    .TOPADDSUB_LOWERINPUT("0b00"), .TOPADDSUB_UPPERINPUT("0b0"), .TOPADDSUB_CARRYSELECT("0b00"),
    .BOTADDSUB_LOWERINPUT("0b00"), .BOTADDSUB_UPPERINPUT("0b0"), .BOTADDSUB_CARRYSELECT("0b00"),
    .MODE_8x8("0b1"), .A_SIGNED("0b1"), .B_SIGNED("0b1"), .NEG_TRIGGER("0b0")
  ) u_mac (
    .CLK(clk), .CE(1'b1),
    .A15(a_hi[7]), .A14(a_hi[6]), .A13(a_hi[5]), .A12(a_hi[4]), .A11(a_hi[3]), .A10(a_hi[2]), .A9(a_hi[1]), .A8(a_hi[0]),
    .A7(a_lo[7]),  .A6(a_lo[6]),  .A5(a_lo[5]),  .A4(a_lo[4]),  .A3(a_lo[3]),  .A2(a_lo[2]),  .A1(a_lo[1]), .A0(a_lo[0]),
    .B15(b[7]), .B14(b[6]), .B13(b[5]), .B12(b[4]), .B11(b[3]), .B10(b[2]), .B9(b[1]), .B8(b[0]),
    .B7(b[7]),  .B6(b[6]),  .B5(b[5]),  .B4(b[4]),  .B3(b[3]),  .B2(b[2]),  .B1(b[1]), .B0(b[0]),
    .C15(1'b0), .C14(1'b0), .C13(1'b0), .C12(1'b0), .C11(1'b0), .C10(1'b0), .C9(1'b0), .C8(1'b0),
    .C7(1'b0),  .C6(1'b0),  .C5(1'b0),  .C4(1'b0),  .C3(1'b0),  .C2(1'b0),  .C1(1'b0), .C0(1'b0),
    .D15(1'b0), .D14(1'b0), .D13(1'b0), .D12(1'b0), .D11(1'b0), .D10(1'b0), .D9(1'b0), .D8(1'b0),
    .D7(1'b0),  .D6(1'b0),  .D5(1'b0),  .D4(1'b0),  .D3(1'b0),  .D2(1'b0),  .D1(1'b0), .D0(1'b0),
    .AHOLD(1'b0), .BHOLD(1'b0), .CHOLD(1'b0), .DHOLD(1'b0),
    .IRSTTOP(1'b0), .IRSTBOT(1'b0), .ORSTTOP(1'b0), .ORSTBOT(1'b0),
    .OLOADTOP(1'b0), .OLOADBOT(1'b0), .ADDSUBTOP(1'b0), .ADDSUBBOT(1'b0),
    .OHOLDTOP(1'b0), .OHOLDBOT(1'b0), .CI(1'b0), .ACCUMCI(1'b0), .SIGNEXTIN(1'b0),
    .O31(o[31]), .O30(o[30]), .O29(o[29]), .O28(o[28]), .O27(o[27]), .O26(o[26]), .O25(o[25]), .O24(o[24]),
    .O23(o[23]), .O22(o[22]), .O21(o[21]), .O20(o[20]), .O19(o[19]), .O18(o[18]), .O17(o[17]), .O16(o[16]),
    .O15(o[15]), .O14(o[14]), .O13(o[13]), .O12(o[12]), .O11(o[11]), .O10(o[10]), .O9(o[9]),   .O8(o[8]),
    .O7(o[7]),   .O6(o[6]),   .O5(o[5]),   .O4(o[4]),   .O3(o[3]),   .O2(o[2]),   .O1(o[1]),   .O0(o[0]),
    .CO(), .ACCUMCO(), .SIGNEXTOUT()
  );

  wire signed [15:0] p_lo = o[15:0];
  wire signed [15:0] p_hi = o[31:16];

  always_ff @(posedge clk) begin
    pv <= en;
    if (load)    acc_lo <= '0;
    else if (pv) acc_lo <= acc_lo + ACC_W'(p_lo);
    if (load)    acc_hi <= '0;
    else if (pv) acc_hi <= acc_hi + ACC_W'(p_hi);
  end
endmodule
