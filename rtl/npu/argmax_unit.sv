// ARGMAX engine: the index of the largest signed 8-bit value in an activation buffer. The lowest
// index wins a tie.
//
// Timing. This engine works in the clock in which start is high, and reports done in the clock
// of its last comparison, so it adds no clocks to the sequencer's instruction. One address is
// issued per clock. The value comes back one clock later and is compared then. n values take
// n + 2 clocks.
module argmax_unit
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
  op_argmax_t op;
  assign op = op_argmax_t'(req.prm);
  wire [1:0]  buf_id = op.src[1:0];
  wire [11:0] len    = op.length[11:0];          // 1..2048
  // Refused (eng_pkg, rule 5)
  wire illegal = (op.length == 16'd0) || (op.length > 16'd2048) || (op.src == 8'd0) || (op.src > 8'd2);
  // The operand bytes are valid one clock before start (eng_pkg, rule 1), so the verdict is
  // registered. Its comparisons and additions are then outside the path that starts the engine.
  logic illegal_q;
  always_ff @(posedge clk) illegal_q <= illegal;

  logic              running, refused;
  logic [11:0]       issue;        // next address to read
  logic [10:0]       idx_d;        // index of the value arriving now
  logic              v;            // a value is arriving now
  logic              first;
  logic signed [7:0] best;
  logic [10:0]       best_idx;

  wire active = (start & ~illegal_q) | running;
  wire finish = active && (issue == len) && !v;     // everything issued has been compared

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      running <= 1'b0; refused <= 1'b0; issue <= '0; idx_d <= '0; v <= 1'b0; first <= 1'b1; best <= '0; best_idx <= '0;
    end else begin
      refused <= start & illegal_q;
      if (active) begin
        v     <= (issue < len);
        idx_d <= issue[10:0];
        if (issue < len) issue <= issue + 1'b1;
        if (v) begin
          first <= 1'b0;
          if (first || $signed(req.a_rdata) > best) begin   // strictly greater: the lowest index wins
            best     <= $signed(req.a_rdata);
            best_idx <= idx_d;
          end
        end
        if (finish) begin            // ready for the next start
          running <= 1'b0; issue <= '0; v <= 1'b0; first <= 1'b1;
        end else begin
          running <= 1'b1;
        end
      end
    end
  end

  always_comb begin
    rsp = '0;
    if (active) begin
      rsp.busy     = 1'b1;
      rsp.a_id     = buf_id;
      rsp.a_addr   = issue[10:0];
      rsp.done     = finish;
      rsp.result_v = finish;
      rsp.result   = {5'd0, best_idx};
    end
    if (refused) begin
      rsp.done  = 1'b1;
      rsp.error = 1'b1;
    end
  end

  // The fields this engine drives. The platform masks an idle engine only on fields that
  // another engine of the same bitstream drives as well (eng_pkg, rule 3).
  always_comb begin
    drives = '0;
    drives.busy      = '1;
    drives.done      = '1;
    drives.error     = '1;
    drives.result_v  = '1;
    drives.result    = '1;
    drives.a_id      = '1;
    drives.a_addr    = '1;
  end
endmodule
