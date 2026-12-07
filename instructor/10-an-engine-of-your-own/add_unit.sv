// Lab 10, a solution. ADD engine: the sum of the two activation buffers, value by value.
//
//   dst[i] = saturate to -128..127 (A[i] + B[i]),   then max(., 0) if relu is set,   i = 0 .. length - 1
//
// Schedule. An activation buffer has one address per clock, and a write uses it. A value
// therefore takes two clocks, one in which both buffers are read at address i and one in which
// the destination is written.
//
//   clock 2i       a_addr = i: both buffers are read
//   clock 2i + 1   A[i] is at a_rdata, B[i] at a2_rdata. Their sum is stored in y_q.
//                  The sum of value i - 1, stored two clocks earlier, is written to dst[i - 1].
//   clock 2n       the last sum is written, and done is reported
//
// n values take 2n + 1 clocks.
//
// The register y_q is there for the timing of the design. Without it the sum goes from the read
// data of one block RAM through the adder and the saturation to the write data of another in
// one clock, and that path was the slowest of the whole design `npu` when it was built that way
// (NOTES.md has the numbers). The register costs eight flip-flops and one clock per instruction.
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
  // ---------------- operands ----------------
  op_add_t op;
  assign op = op_add_t'(req.prm);
  // Refused (eng_pkg, rule 5). The operand bytes are valid one clock before start (rule 1), so
  // the verdict is registered.
  wire illegal = (op.length == 16'd0) || (op.length > 16'd2048) || (op.dst == 8'd0) || (op.dst > 8'd2);
  logic illegal_q;
  always_ff @(posedge clk) illegal_q <= illegal;

  logic              running, refused;
  logic              arriving;      // the values read in the clock before are at a_rdata and a2_rdata
  logic              flush;         // the clock after the last value: its sum is written
  logic [10:0]       i;             // the value that is read or arriving
  logic signed [7:0] y_q;           // the sum of the value that arrived last

  wire active = (start & ~illegal_q) | running;
  wire last   = ({1'b0, i} == op.length[11:0] - 12'd1);

  // ---------------- the sum ----------------
  wire signed [8:0] sum = $signed(req.a_rdata) + $signed(req.a2_rdata);     // -256..254: nine bits hold it
  logic signed [7:0] y;
  always_comb begin
    if      (sum > 9'sd127)  y = 8'sd127;
    else if (sum < -9'sd128) y = -8'sd128;
    else                     y = sum[7:0];
    if (op.relu && y < 0) y = 8'sd0;
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      running <= 1'b0; refused <= 1'b0; arriving <= 1'b0; flush <= 1'b0; i <= '0; y_q <= '0;
    end else begin
      refused <= start & illegal_q;
      if (active) begin
        running <= 1'b1;
        if (flush) begin                      // the last sum has been written: ready for the next start
          running <= 1'b0; flush <= 1'b0; arriving <= 1'b0; i <= '0;
        end else begin
          arriving <= ~arriving;
          if (arriving) begin
            y_q <= y;
            if (last) flush <= 1'b1;
            else      i <= i + 1'b1;
          end
        end
      end
    end
  end

  always_comb begin
    rsp = '0;
    if (active) begin
      rsp.busy    = 1'b1;
      rsp.a_id    = 2'd1;            // buffer A at a_rdata; buffer B comes at a2_rdata from the same address
      rsp.a_addr  = i;
      // In a clock with arriving values the sum of the value before them is written, if there
      // is one. In the flush clock the sum of the last value is written.
      rsp.d_we    = flush | (arriving & (i != 11'd0));
      rsp.d_id    = op.dst[1:0];
      rsp.d_addr  = flush ? i : i - 11'd1;
      rsp.d_wdata = y_q;
      rsp.done    = flush;
    end
    if (refused) begin
      rsp.done  = 1'b1;
      rsp.error = 1'b1;
    end
  end

  // The fields this engine drives (eng_pkg, rule 3)
  always_comb begin
    drives = '0;
    drives.busy    = '1;
    drives.done    = '1;
    drives.error   = '1;
    drives.a_id    = '1;
    drives.a_addr  = '1;
    drives.d_we    = '1;
    drives.d_id    = '1;
    drives.d_addr  = '1;
    drives.d_wdata = '1;
  end
endmodule
