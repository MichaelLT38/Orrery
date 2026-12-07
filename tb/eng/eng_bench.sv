// Engine bench: one engine with the memories, the eight processing elements and the requantizer.
// There is no link and no sequencer. A testbench instantiates this module, writes the memories
// directly (b.W, b.A, b.B, b.S, b.P, b.X), starts the engine with its operand struct (b.run) and
// reads the results back from the same arrays.
//
// The memories behave like the ones in rtl/mem/mem_sys.sv: every read returns its data one clock
// after the address, the weight memory holds its output when it is not read, and each activation
// buffer and bit buffer has one address per clock (a write uses it).
`timescale 1ns/1ps
module eng_bench
  import orrery_pkg::*;
  import eng_pkg::*;
#(
  parameter int ENGINE   = ENG_MATVEC,
  parameter bit HAS_DUAL = 1'b0,     // the PEs are mac_pair (two accumulators each, built from logic cells)
  parameter int ACC_W    = 24        // their width
);
  logic clk = 1'b0, rst_n = 1'b0;
  always #20.833 clk = ~clk;
  initial begin repeat (4) @(negedge clk); rst_n = 1'b1; end

  // ---------------- memories ----------------
  logic [63:0]        W [16384];       // weight rows
  logic signed [7:0]  A [2048];        // activation buffer A (id 1)
  logic signed [7:0]  B [2048];        // activation buffer B (id 2)
  logic signed [7:0]  S [1024];        // input staging, one bank (id 3)
  logic signed [31:0] P [512];         // parameters
  logic signed [31:0] T [256];         // trace
  logic [63:0]        X [2][16];       // bit buffers

  logic        start = 1'b0;
  logic [OPERAND_BITS-1:0] prm = '0;
  eng_req_t    req;
  eng_rsp_t    rsp, drives;

  logic [63:0]        w_q, x0_q, x1_q;
  logic signed [7:0]  a_q, b_q, s_q;
  logic [1:0]         a_id_q;
  logic signed [31:0] p_q;
  logic               xr_sel_q;
  wire wr_a  = rsp.d_we  && rsp.d_id == 2'd1;
  wire wr_b  = rsp.d_we  && rsp.d_id == 2'd2;
  wire wr_x0 = rsp.xw_we && !rsp.xw_sel;
  wire wr_x1 = rsp.xw_we &&  rsp.xw_sel;
  always @(posedge clk) begin           // not always_ff: the testbench also writes these arrays
    if (rsp.w_re) w_q <= W[rsp.w_row];
    if (wr_a) A[rsp.d_addr] <= rsp.d_wdata;
    a_q    <= A[wr_a ? rsp.d_addr : rsp.a_addr];
    if (wr_b) B[rsp.d_addr] <= rsp.d_wdata;
    b_q    <= B[wr_b ? rsp.d_addr : rsp.a_addr];
    s_q    <= S[rsp.a_addr[9:0]];
    a_id_q <= rsp.a_id;
    p_q    <= P[rsp.p_addr];
    if (rsp.t_we) T[rsp.t_addr] <= rsp.t_wdata;
    if (wr_x0) X[0][rsp.xw_addr] <= rsp.xw_wdata;
    if (wr_x1) X[1][rsp.xw_addr] <= rsp.xw_wdata;
    x0_q     <= X[0][wr_x0 ? rsp.xw_addr : rsp.xr_addr];
    x1_q     <= X[1][wr_x1 ? rsp.xw_addr : rsp.xr_addr];
    xr_sel_q <= rsp.xr_sel;
  end

  // ---------------- processing elements and requantizer (the real modules) ----------------
  // HAS_DUAL = 0: mac_acc, loaded with the start value.  HAS_DUAL = 1: mac_pair, cleared, and the
  // requantizer adds the start value. An engine must give the same results on both (eng_pkg, rule 6).
  localparam int N_ACC = HAS_DUAL ? 2 * N_PE : N_PE;
  localparam int PE_W  = HAS_DUAL ? ACC_W : 32;
  logic [PE_W*N_ACC-1:0] pe_acc;
  for (genvar L = 0; L < N_PE; L++) begin : g_pe
    if (HAS_DUAL) begin : g_pair
      mac_pair #(.ACC_W(ACC_W)) u_pair (.clk, .load (rsp.pe_load[L]), .en (rsp.pe_en[L]), .a_lo (rsp.pe_a[8*L +: 8]), .a_hi (rsp.pe_a2),
                                        .b (rsp.pe_b[8*L +: 8]), .acc_lo (pe_acc[PE_W*L +: PE_W]), .acc_hi (pe_acc[PE_W*(N_PE + L) +: PE_W]));
    end else begin : g_acc
      mac_acc u_acc (.clk, .load (rsp.pe_load[L]), .start (p_q), .en (rsp.pe_en[L]), .a (rsp.pe_a[8*L +: 8]), .b (rsp.pe_b[8*L +: 8]),
                     .acc (pe_acc[PE_W*L +: PE_W]));
    end
  end

  logic               rq_out_v;
  logic [3:0]         rq_out_lane;
  logic signed [7:0]  rq_y;
  logic signed [31:0] rq_acc;
  requant_unit #(.N(N_ACC), .ACC_W(PE_W), .ADD(HAS_DUAL)) u_rq (
    .clk, .rst_n,
    .in_v (rsp.rq_v), .in_lane (rsp.rq_lane), .pe_acc, .param (p_q),
    .shift (rsp.rq_shift), .relu (rsp.rq_relu), .wrap16 (rsp.rq_wrap16),
    .out_v (rq_out_v), .out_lane (rq_out_lane), .y (rq_y), .acc (rq_acc)
  );

  always_comb begin
    req             = '0;
    req.prm         = prm;
    req.w_rdata     = w_q;
    req.a_rdata     = (a_id_q == 2'd2) ? b_q : (a_id_q == 2'd3) ? s_q : a_q;
    req.a2_rdata    = b_q;
    req.p_rdata     = p_q;
    req.x_rdata     = xr_sel_q ? x1_q : x0_q;
    req.rq_out_v    = rq_out_v;
    req.rq_out_lane = rq_out_lane;
    req.rq_y        = rq_y;
    req.rq_acc      = rq_acc;
  end

  // ---------------- the engine under test ----------------
  if (ENGINE == ENG_MATVEC) begin : g_mv
    matvec_unit #(.HAS_DUAL(HAS_DUAL), .HAS_STAGE(1'b1)) dut (.clk, .rst_n, .start, .req, .rsp, .drives);
  end else if (ENGINE == ENG_CONV) begin : g_cv
    conv_unit #(.HAS_STAGE(1'b1)) dut (.clk, .rst_n, .start, .req, .rsp, .drives);
  end else if (ENGINE == ENG_BNN) begin : g_bnn
    xnor_unit dut (.clk, .rst_n, .start, .req, .rsp, .drives);
  end else begin : g_am
    argmax_unit dut (.clk, .rst_n, .start, .req, .rsp, .drives);
  end

  // Starts the engine and waits for done. n_clocks counts from the start clock to the done clock,
  // both included. The operand bytes stay valid until done (eng_pkg, rule 1). `refused` is set if
  // the engine reported an illegal operand.
  bit refused;
  task automatic run(input logic [OPERAND_BITS-1:0] operands, output int n_clocks, output bit has_result, output logic [15:0] result);
    bit seen = 1'b0;
    wait (rst_n);
    // The operands are valid one clock before start. start changes just after a clock edge, as a
    // registered signal does, and is high for one clock.
    @(posedge clk); #1; prm = operands;
    @(posedge clk); #1; start = 1'b1; n_clocks = 0; has_result = 1'b0; result = '0; refused = 1'b0;
    while (!seen) begin
      @(negedge clk); n_clocks++;                    // the middle of the clock: everything has settled
      if (rsp.done) begin seen = 1'b1; has_result = rsp.result_v; result = rsp.result; refused = rsp.error; end
      if (n_clocks > 4_000_000) begin $error("the engine did not finish"); seen = 1'b1; end
      @(posedge clk); #1; start = 1'b0;
    end
    @(negedge clk);
  endtask

  // The arithmetic every INT8 layer shares. `sum` is the start value plus the products.
  //   y = saturate(sum >>> shift), max(y, 0) if relu
  function automatic int requant(longint sum, int shift, bit relu);
    longint y = sum >>> shift;
    if (y > 127) y = 127; else if (y < -128) y = -128;
    if (relu && y < 0) y = 0;
    return int'(y);
  endfunction

  // An illegal operand: the engine must refuse it in the clock after start and write nothing.
  // A testbench fills the memories with a known pattern first and checks them afterwards with
  // untouched().
  int refusals = 0;
  task automatic expect_refusal(string what, input logic [OPERAND_BITS-1:0] operands, ref int errors);
    int clocks; bit has_result; logic [15:0] result;
    fill_pattern();
    run(operands, clocks, has_result, result);
    refusals++;
    if (!refused || clocks != 2) begin errors++; $error("%s: not refused (done after %0d clocks, error = %0b)", what, clocks, refused); end
    else if (!untouched()) begin errors++; $error("%s: refused, but a memory was written", what); end
  endtask
  task automatic fill_pattern();
    foreach (A[i]) A[i] = 8'sh3C;
    foreach (B[i]) B[i] = 8'sh3C;
    foreach (T[i]) T[i] = 32'sh1357_9BDF;
    foreach (X[i, j]) X[i][j] = 64'h0123_4567_89AB_CDEF;
  endtask
  function automatic bit untouched();
    foreach (A[i]) if (A[i] !== 8'sh3C) return 0;
    foreach (B[i]) if (B[i] !== 8'sh3C) return 0;
    foreach (T[i]) if (T[i] !== 32'sh1357_9BDF) return 0;
    foreach (X[i, j]) if (X[i][j] !== 64'h0123_4567_89AB_CDEF) return 0;
    return 1;
  endfunction

  // What the chip's accumulator holds for an exact sum: the low PE_W bits, sign-extended, or the
  // low 16 bits with the acc16 flag.
  function automatic longint wrap(longint sum, bit acc16);
    int w = acc16 ? 16 : PE_W;
    longint m = sum & ((longint'(1) << w) - 1);
    return m[w-1] ? m - (longint'(1) << w) : m;
  endfunction
endmodule
