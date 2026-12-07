// TOP2 engine: the index of the largest signed 8-bit value in an activation buffer, and the
// margin by which it leads.
//
//   result[7:0]    index of the largest value. The lowest index wins a tie.
//   result[15:8]   the largest value minus the largest of the other values, 0 to 255.
//
// Operands: those of ARGMAX (op_argmax_t). src is 1 (buffer A) or 2 (buffer B), and length is
// 2 to 256.
//
// Timing. One address is issued per clock, beginning in the clock of start. The value comes back
// one clock later and is compared then. done is reported in the clock after the last
// comparison, so n values take n + 2 clocks. Illegal operands are refused in the clock after
// start (eng_pkg, rule 5).
module top2_unit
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
  wire [1:0] buf_id = op.src[1:0];
  wire [8:0] len    = op.length[8:0];            // 2..256
  wire illegal = (op.length < 16'd2) || (op.length > 16'd256) || (op.src == 8'd0) || (op.src > 8'd2);
  // The operand bytes are valid one clock before start (eng_pkg, rule 1), so the verdict is
  // registered.
  logic illegal_q;
  always_ff @(posedge clk) illegal_q <= illegal;

  logic              running, refused;
  logic [8:0]        issue;        // next address to read
  logic [7:0]        idx_d;        // index of the value arriving now
  logic              v;            // a value is arriving now
  logic              first;        // the value arriving now is the first of this run
  logic signed [7:0] best, second;
  logic [7:0]        best_idx;

  wire active = (start & ~illegal_q) | running;
  wire finish = active && (issue == len) && !v;     // everything issued has been compared
  wire signed [7:0] x = $signed(req.a_rdata);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      running <= 1'b0; refused <= 1'b0; issue <= '0; idx_d <= '0; v <= 1'b0; first <= 1'b1;
      best <= '0; second <= '0; best_idx <= '0;
    end else begin
      refused <= start & illegal_q;
      if (active) begin
        v     <= (issue < len);
        idx_d <= issue[7:0];
        if (issue < len) issue <= issue + 1'b1;
        if (v) begin
          first <= 1'b0;
          if (first) begin                    // the first value leads, and nothing follows it yet
            best <= x; best_idx <= idx_d; second <= -8'sd128;
          end else if (x > best) begin        // strictly greater: the lowest index wins a tie
            second <= best;
            best <= x; best_idx <= idx_d;
          end else if (x > second) begin      // also a value equal to the largest
            second <= x;
          end
        end
        if (finish) begin                     // ready for the next start
          running <= 1'b0; issue <= '0; v <= 1'b0; first <= 1'b1;
        end else begin
          running <= 1'b1;
        end
      end
    end
  end

  // best >= second, so the difference is 0 to 255 and its low eight bits are exact
  wire [7:0] margin = best - second;

  always_comb begin
    rsp = '0;
    if (active) begin
      rsp.busy     = 1'b1;
      rsp.a_id     = buf_id;
      rsp.a_addr   = {3'd0, issue[7:0]};
      rsp.done     = finish;
      rsp.result_v = finish;
      rsp.result   = {margin, best_idx};
    end
    if (refused) begin
      rsp.done  = 1'b1;
      rsp.error = 1'b1;
    end
  end

  // The fields this engine drives (eng_pkg, rule 3)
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
