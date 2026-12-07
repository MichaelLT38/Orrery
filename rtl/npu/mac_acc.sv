// One processing element on one MAC16: the block's 16x16 multiplier, its pipeline register and
// its own 32-bit accumulator. The arithmetic uses no logic cells. Three flip-flops outside the
// block delay the load request and follow each product on its way to the accumulator.
//
// Operands are INT8, sign-extended to the multiplier's 16 bits.
//
//   clock k     en, a and b at the ports
//   clock k+1   operands in the MAC16's input registers
//   clock k+2   product in the MAC16's pipeline register
//   clock k+3   acc includes the product
//
//   clock k     load
//   clock k+1   start holds the start value (the parameter memory returns it one clock after the
//               engine presents its address, and the engine presents the address with load)
//   clock k+2   acc = start
//
// The MAC16 loads its accumulator in place of an addition. A product that would be added in the
// clock of the load is lost, and that is the product of operands presented one clock before load.
// The rule for an engine follows, and it is the same for mac_pair:
//
//   Operands presented two clocks before a load, or earlier, belong to the old sum.
//   Operands presented with the load, or later, belong to the new sum.
//   No operand is presented in the clock before a load.
//
// The old sum stays at acc through clock k+1.
module mac_acc (
  input  logic               clk,
  input  logic               load,     // start a new sum
  input  logic signed [31:0] start,    // its start value, valid one clock after load
  input  logic               en,       // a and b are valid
  input  logic signed [7:0]  a,
  input  logic signed [7:0]  b,
  output logic signed [31:0] acc
);
  logic load_q, pv1, pv2;
  always_ff @(posedge clk) begin
    load_q <= load;
    pv1    <= en;        // operands are in the input registers
    pv2    <= pv1;       // their product is in the pipeline register
  end

  // The accumulator register takes a new value only for a product or a load.
  wire hold = ~(pv2 | load_q);

  wire [15:0] a16 = {{8{a[7]}}, a};
  wire [15:0] b16 = {{8{b[7]}}, b};
  wire [31:0] o;

  MAC16 #(
    .A_REG("0b1"), .B_REG("0b1"), .C_REG("0b0"), .D_REG("0b0"),
    .TOP_8x8_MULT_REG("0b0"), .BOT_8x8_MULT_REG("0b0"),
    .PIPELINE_16x16_MULT_REG1("0b0"), .PIPELINE_16x16_MULT_REG2("0b1"),   // the 32-bit product is registered
    .TOPOUTPUT_SELECT("0b01"), .BOTOUTPUT_SELECT("0b01"),                 // O = accumulator register
    .TOPADDSUB_LOWERINPUT("0b10"), .BOTADDSUB_LOWERINPUT("0b10"),         // adder input = 16x16 product
    .TOPADDSUB_UPPERINPUT("0b0"), .BOTADDSUB_UPPERINPUT("0b0"),           // other adder input = accumulator
    .TOPADDSUB_CARRYSELECT("0b10"), .BOTADDSUB_CARRYSELECT("0b00"),       // the lower half carries into the upper
    .MODE_8x8("0b0"), .A_SIGNED("0b1"), .B_SIGNED("0b1"), .NEG_TRIGGER("0b0")
  ) u_mac (
    .CLK(clk), .CE(1'b1),
    .A15(a16[15]), .A14(a16[14]), .A13(a16[13]), .A12(a16[12]), .A11(a16[11]), .A10(a16[10]), .A9(a16[9]), .A8(a16[8]),
    .A7(a16[7]),   .A6(a16[6]),   .A5(a16[5]),   .A4(a16[4]),   .A3(a16[3]),   .A2(a16[2]),   .A1(a16[1]), .A0(a16[0]),
    .B15(b16[15]), .B14(b16[14]), .B13(b16[13]), .B12(b16[12]), .B11(b16[11]), .B10(b16[10]), .B9(b16[9]), .B8(b16[8]),
    .B7(b16[7]),   .B6(b16[6]),   .B5(b16[5]),   .B4(b16[4]),   .B3(b16[3]),   .B2(b16[2]),   .B1(b16[1]), .B0(b16[0]),
    // C loads the upper half of the accumulator and D the lower half
    .C15(start[31]), .C14(start[30]), .C13(start[29]), .C12(start[28]), .C11(start[27]), .C10(start[26]), .C9(start[25]), .C8(start[24]),
    .C7(start[23]),  .C6(start[22]),  .C5(start[21]),  .C4(start[20]),  .C3(start[19]),  .C2(start[18]),  .C1(start[17]), .C0(start[16]),
    .D15(start[15]), .D14(start[14]), .D13(start[13]), .D12(start[12]), .D11(start[11]), .D10(start[10]), .D9(start[9]), .D8(start[8]),
    .D7(start[7]),   .D6(start[6]),   .D5(start[5]),   .D4(start[4]),   .D3(start[3]),   .D2(start[2]),   .D1(start[1]), .D0(start[0]),
    .AHOLD(1'b0), .BHOLD(1'b0), .CHOLD(1'b0), .DHOLD(1'b0),
    .IRSTTOP(1'b0), .IRSTBOT(1'b0), .ORSTTOP(1'b0), .ORSTBOT(1'b0),
    .OLOADTOP(load_q), .OLOADBOT(load_q), .ADDSUBTOP(1'b0), .ADDSUBBOT(1'b0),
    .OHOLDTOP(hold), .OHOLDBOT(hold), .CI(1'b0), .ACCUMCI(1'b0), .SIGNEXTIN(1'b0),
    .O31(o[31]), .O30(o[30]), .O29(o[29]), .O28(o[28]), .O27(o[27]), .O26(o[26]), .O25(o[25]), .O24(o[24]),
    .O23(o[23]), .O22(o[22]), .O21(o[21]), .O20(o[20]), .O19(o[19]), .O18(o[18]), .O17(o[17]), .O16(o[16]),
    .O15(o[15]), .O14(o[14]), .O13(o[13]), .O12(o[12]), .O11(o[11]), .O10(o[10]), .O9(o[9]),   .O8(o[8]),
    .O7(o[7]),   .O6(o[6]),   .O5(o[5]),   .O4(o[4]),   .O3(o[3]),   .O2(o[2]),   .O1(o[1]),   .O0(o[0]),
    .CO(), .ACCUMCO(), .SIGNEXTOUT()
  );

  assign acc = $signed(o);
endmodule
