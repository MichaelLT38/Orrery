// Assertions for the engine port (rtl/npu/eng_pkg.sv), bound to every engine, to the processing
// elements and to the core.
// The bind statements are in two modules at the end of this file, loaded as extra top levels
// (tools/regress.lua loads them as extra top-level modules): eng_checks binds the four engines and the PEs, core_checks binds
// the core. A unit test of one engine loads eng_checks; a simulation of npu_core loads both.
// (A bind outside any module is applied only if its compilation unit is loaded.)
// Not part of any bitstream.
module eng_port_checker
  import eng_pkg::*;
(
  input logic     clk,
  input logic     rst_n,
  input logic     start,
  input eng_req_t req,
  input eng_rsp_t rsp,
  input eng_rsp_t drives
);
  logic busy_q;                          // the engine was busy in the previous clock
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) busy_q <= 1'b0;
    else        busy_q <= rsp.busy;

  // rule 3: an idle engine asserts no strobe, and no engine drives a field it has not declared
  wire strobes = rsp.w_re | rsp.d_we | rsp.t_we | rsp.xw_we | (|rsp.pe_load) | (|rsp.pe_en) | rsp.rq_v | rsp.issue | rsp.result_v;
  a_idle_no_strobe: assert property (@(posedge clk) disable iff (!rst_n)
    !(rsp.busy || rsp.done) |-> !strobes)
    else $error("%m: engine asserts a strobe while idle");
  a_declared_fields: assert property (@(posedge clk) disable iff (!rst_n)
    (rsp & ~drives) == '0)
    else $error("%m: engine drives a field that is missing from its drives declaration");

  // rule 1: the operands were already there in the clock before start
  a_operands_before_start: assert property (@(posedge clk) disable iff (!rst_n)
    start |-> $stable(req.prm))
    else $error("%m: the operand bytes changed in the clock of start");

  // rule 4: the platform does not start an engine that is still running
  a_start_when_idle: assert property (@(posedge clk) disable iff (!rst_n)
    start |-> !busy_q)
    else $error("%m: engine started while busy");

  // rule 5: done lasts one clock, and a result is reported only together with done
  a_done_one_clock: assert property (@(posedge clk) disable iff (!rst_n)
    rsp.done |=> !rsp.done)
    else $error("%m: done held for more than one clock");
  a_result_with_done: assert property (@(posedge clk) disable iff (!rst_n)
    rsp.result_v |-> rsp.done)
    else $error("%m: result reported without done");
endmodule

// rule 6: no operand is given to a PE in the clock before a load. Its product would arrive at the
// accumulator in the clock of the load and be dropped. `lost` is high in that clock.
module pe_checker (
  input logic clk,
  input logic lost
);
  a_no_lost_product: assert property (@(posedge clk) lost !== 1'b1)
    else $error("%m: a product was dropped by a load (an operand was given one clock before pe_load)");
endmodule

module npu_core_checker
  import eng_pkg::*;
(
  input logic     clk,
  input logic     rst_n,
  input eng_rsp_t rsp [N_ENG]
);
  logic [N_ENG-1:0] busy;
  always_comb for (int e = 0; e < N_ENG; e++) busy[e] = rsp[e].busy;

  // rule 4 again, seen from the platform: the ORed response is only meaningful with one engine running
  a_one_engine: assert property (@(posedge clk) disable iff (!rst_n)
    $onehot0(busy))
    else $error("%m: more than one engine busy (%b)", busy);
endmodule

module eng_checks;
  bind matvec_unit eng_port_checker u_port_chk (.clk, .rst_n, .start, .req, .rsp, .drives);
  bind conv_unit   eng_port_checker u_port_chk (.clk, .rst_n, .start, .req, .rsp, .drives);
  bind xnor_unit   eng_port_checker u_port_chk (.clk, .rst_n, .start, .req, .rsp, .drives);
  bind argmax_unit eng_port_checker u_port_chk (.clk, .rst_n, .start, .req, .rsp, .drives);
  bind mac_acc     pe_checker       u_pe_chk   (.clk, .lost (load_q && pv2));
  bind mac_pair    pe_checker       u_pe_chk   (.clk, .lost (load && pv));
endmodule

module core_checks;
  bind npu_core    npu_core_checker u_core_chk (.clk, .rst_n, .rsp);
endmodule
