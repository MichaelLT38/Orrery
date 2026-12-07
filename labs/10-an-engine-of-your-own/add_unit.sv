// Lab 10: the ADD engine. Write the body of this module. The handout states what it computes,
// and rtl/npu/eng_pkg.sv states the rules of its port.
//
// The struct of the operands, op_add_t, is generated from add_spec.lua. Lay it over the operand
// bytes as the other engines do:
//
//   op_add_t op;
//   assign op = op_add_t'(req.prm);
module add_unit
  import orrery_pkg::*;
  import eng_pkg::*;
(
  input  logic     clk,
  input  logic     rst_n,
  input  logic     start,
  input  eng_req_t req,
  output eng_rsp_t rsp,
  output eng_rsp_t drives           // constant: the fields this engine drives
);
  // your code

  assign rsp    = '0;
  assign drives = '0;
endmodule
