// Binarized layer engine (XNOR-popcount). One 64-bit weight row per clock = 64 binary
// synapses per clock, all in LUTs (no DSPs).
//
// For neuron n (0..n_out-1), rows r = 0..n_rows-1:
//   pc[n] = sum_r popcount( ~(W[w_base + n*n_rows + r] ^ X[src][r]) )
// hidden mode (mode = 0):  bit n of X[dst] = (pc[n] >= thr[thr_base + n])   (rows of 64 bits;
//                          unused bits of a partial last row are written as 1)
// output mode (mode = 1):  score[n] = 2*pc[n] + thr[thr_base + n]  -> acc dump[n]; result = argmax
//                          (strict >, so the lowest index wins ties)
//
// Pipeline, continuous across neurons (first/last flags travel with the data):
//   E0 issue w_row / x_raddr (+ thr address on a neuron's last row)
//   E1 memories return data -> XNOR register
//   E2 four 16-bit popcounts
//   E3 row popcount
//   E4 accumulate (the total of a neuron's last row is registered for E5)
//   E5 on a neuron's last row: threshold / score, argmax, output bit
// (E4 and E5 were one stage until 2026-11-26: accumulate + score + compare in one clock was a
// 39-level path that missed 24 MHz once the placement moved. Splitting it costs one clock per layer.)
module xnor_unit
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
  op_bnn_t op;
  assign op = op_bnn_t'(req.prm);
  wire        mode     = op.out_layer;     // 0 = hidden (threshold -> bits), 1 = output (scores + argmax)
  wire        src_sel  = op.src[0];        // source bit buffer
  wire        dst_sel  = op.dst[0];        // destination bit buffer (hidden layer)
  wire [5:0]  n_rows   = op.rows[5:0];     // 64-bit rows per neuron, 1..16
  wire [13:0] w_base   = op.w_row[13:0];
  wire [9:0]  n_last   = 10'(op.n_out - 16'd1);   // neurons minus one: 1..1024 neurons
  wire [8:0]  thr_base = op.param_base[8:0];
  // Refused (eng_pkg, rule 5). A bit buffer holds 16 rows, the parameter memory 512 thresholds
  // and the trace memory 256 scores.
  wire [16:0] param_end = {1'b0, op.param_base} + {1'b0, op.n_out};                  // one past the last threshold
  wire illegal = (op.rows == 8'd0) || (op.rows > 8'd16) || (op.n_out == 16'd0) || (param_end > 17'd512)
              || (op.src > 8'd1) || (op.dst > 8'd1) || (op.w_row > 16'd16383)
              || (!op.out_layer && op.src == op.dst)
              || ( op.out_layer && op.n_out > 16'd256);
  // The operand bytes are valid one clock before start (eng_pkg, rule 1), so the verdict is
  // registered. Its comparisons and additions are then outside the path that starts the engine.
  logic illegal_q;
  always_ff @(posedge clk) illegal_q <= illegal;

  // ---------------- signals of the engine port (packed into rsp at the end of the module) ----------------
  logic        busy, done, error;
  logic [31:0] result;                     // output layer: argmax index
  logic [13:0] w_row;
  logic        w_re;
  wire  [63:0] w_rdata = req.w_rdata;
  logic        x_rsel;
  logic [3:0]  x_raddr;
  wire  [63:0] x_rdata = req.x_rdata;
  logic        x_we, x_wsel;
  logic [3:0]  x_waddr;
  logic [63:0] x_wdata;
  logic [8:0]  t_addr;                     // threshold / bias index (parameter memory)
  wire  [31:0] t_rdata = req.p_rdata;
  logic        s_we;                       // score write (trace memory)
  logic [7:0]  s_addr;
  logic [31:0] s_wdata;
  // ---------------- parameters ----------------
  logic        mode_q, dst_q;
  logic [5:0]  rows_q;
  logic [9:0]  nlast_q;                    // index of the last neuron
  logic [8:0]  tbase_q;

  // ---------------- E0: issue ----------------
  logic        issuing;
  logic [9:0]  in_n;           // neuron being issued
  logic [5:0]  in_r;           // row being issued
  assign w_re    = issuing;
  assign x_raddr = in_r[3:0];
  assign t_addr  = tbase_q + 9'(in_n);
  wire e0_first = (in_r == 6'd0);
  wire e0_last  = (in_r == rows_q - 1'b1);

  // ---------------- pipeline registers ----------------
  logic        v1, f1, l1;  logic [9:0] n1;
  // A threshold or bias travels with its neuron as a signed 16-bit value: a popcount is at most
  // 1,024, so nothing larger can matter, and 16-bit sums and comparisons are half as slow as
  // 32-bit ones. The upper half of the parameter word is not used.
  logic        v2, f2, l2;  logic [9:0] n2;  logic [63:0] xn2;
  logic        v3, f3, l3;  logic [9:0] n3;  logic [4:0] p3 [4];
  logic        v4, f4, l4;  logic [9:0] n4;  logic [6:0] pc4;
  logic        v5;          logic [9:0] n5;  logic [15:0] tot5;                           // a neuron's final total
  // The threshold's four stages are a plain delay line. Left alone, Synplify moves such a line
  // into a block RAM that reads and writes one address in the same clock, which the device does
  // not define (see rtl/mem/ram_dp.sv). The attribute keeps it in flip-flops.
  (* syn_srlstyle = "registers" *) logic signed [15:0] t2, t3, t4, t5;

  // E4 state
  logic [15:0]        acc;
  logic [63:0]        obits;
  logic [9:0]         finished;
  logic signed [15:0] best;
  logic [9:0]         best_idx;

  // 4-level adder tree (a serial chain would be 16 adders deep)
  function automatic logic [4:0] popcount16(input logic [15:0] v);
    logic [1:0] a [8];
    logic [2:0] b [4];
    logic [3:0] c [2];
    for (int i = 0; i < 8; i++) a[i] = 2'(v[2*i]) + 2'(v[2*i+1]);
    for (int i = 0; i < 4; i++) b[i] = 3'(a[2*i]) + 3'(a[2*i+1]);
    for (int i = 0; i < 2; i++) c[i] = 4'(b[2*i]) + 4'(b[2*i+1]);
    return 5'(c[0]) + 5'(c[1]);
  endfunction

  wire [15:0]         total    = f4 ? 16'(pc4) : acc + 16'(pc4);
  wire signed [15:0]  score    = $signed({tot5[14:0], 1'b0}) + t5;       // E5, from registered values
  wire                hbit     = ($signed(tot5) >= t5);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      busy <= 1'b0; done <= 1'b0; error <= 1'b0; result <= '0;
      mode_q <= 1'b0; dst_q <= 1'b1; rows_q <= 6'd1; nlast_q <= '0; tbase_q <= '0;
      issuing <= 1'b0; in_n <= '0; in_r <= '0; w_row <= '0; x_rsel <= 1'b0;
      v1 <= 0; f1 <= 0; l1 <= 0; n1 <= '0;
      v2 <= 0; f2 <= 0; l2 <= 0; n2 <= '0; xn2 <= '0; t2 <= '0;
      v3 <= 0; f3 <= 0; l3 <= 0; n3 <= '0; t3 <= '0; for (int k = 0; k < 4; k++) p3[k] <= '0;
      v4 <= 0; f4 <= 0; l4 <= 0; n4 <= '0; pc4 <= '0; t4 <= '0;
      v5 <= 0; n5 <= '0; tot5 <= '0; t5 <= '0;
      acc <= '0; obits <= '1; finished <= '0; best <= '0; best_idx <= '0;
      x_we <= 1'b0; x_wsel <= 1'b1; x_waddr <= '0; x_wdata <= '0;
      s_we <= 1'b0; s_addr <= '0; s_wdata <= '0;
    end else begin
      done  <= 1'b0;
      error <= 1'b0;
      x_we  <= 1'b0;
      s_we  <= 1'b0;

      // ---- start ----
      if (start && !busy && illegal_q) begin
        done  <= 1'b1;
        error <= 1'b1;
      end else if (start && !busy) begin
        busy     <= 1'b1;
        result   <= '0;
        mode_q   <= mode;
        dst_q    <= dst_sel;
        x_rsel   <= src_sel;
        rows_q   <= n_rows;
        nlast_q  <= n_last;
        tbase_q  <= thr_base;
        w_row    <= w_base;
        in_n     <= '0;
        in_r     <= '0;
        issuing  <= 1'b1;
        finished <= '0;
        obits    <= '1;
        best     <= '0;
        best_idx <= '0;
      end

      // ---- E0: advance the issue counters ----
      if (issuing) begin
        w_row <= w_row + 1'b1;
        if (e0_last) begin
          in_r <= '0;
          in_n <= in_n + 1'b1;
          if (in_n == nlast_q) issuing <= 1'b0;
        end else begin
          in_r <= in_r + 1'b1;
        end
      end
      v1 <= issuing; f1 <= e0_first; l1 <= e0_last; n1 <= in_n;

      // ---- E1: data valid -> XNOR ----
      v2 <= v1; f2 <= f1; l2 <= l1; n2 <= n1;
      xn2 <= ~(w_rdata ^ x_rdata);
      t2  <= $signed(t_rdata[15:0]);

      // ---- E2: 4 x popcount16 ----
      v3 <= v2; f3 <= f2; l3 <= l2; n3 <= n2; t3 <= t2;
      for (int k = 0; k < 4; k++) p3[k] <= popcount16(xn2[16*k +: 16]);

      // ---- E3: row popcount ----
      v4 <= v3; f4 <= f3; l4 <= l3; n4 <= n3; t4 <= t3;
      pc4 <= 7'(p3[0]) + 7'(p3[1]) + 7'(p3[2]) + 7'(p3[3]);

      // ---- E4: accumulate; a neuron's last total goes to E5 ----
      if (v4) acc <= total;
      v5 <= v4 && l4; n5 <= n4; tot5 <= total; t5 <= t4;

      // ---- E5: finalize a neuron ----
      if (v5) begin
        begin
          finished <= finished + 1'b1;
          if (!mode_q) begin
            logic [63:0] ob;
            ob = obits;
            ob[n5[5:0]] = hbit;
            if (n5[5:0] == 6'd63 || n5 == nlast_q) begin
              x_we    <= 1'b1;
              x_wsel  <= dst_q;
              x_waddr <= n5[9:6];
              x_wdata <= ob;
              obits   <= '1;
            end else begin
              obits <= ob;
            end
          end else begin
            s_we    <= 1'b1;
            s_addr  <= n5[7:0];
            s_wdata <= 32'(score);
            if (n5 == 10'd0 || score > best) begin best <= score; best_idx <= n5; end
          end
          if (finished == nlast_q) begin
            busy   <= 1'b0;
            done   <= 1'b1;
            result <= {22'd0, (mode_q && (n5 == 10'd0 || score > best)) ? n5 : best_idx};
          end
        end
      end
    end
  end

  // ---------------- engine port ----------------
  // An output layer reports its argmax as the result.
  eng_rsp_t r;
  always_comb begin
    r          = '0;
    r.busy     = busy;
    r.done     = done;
    r.error    = error;
    r.result_v = done & mode_q;
    r.result   = result[15:0];
    r.w_re     = w_re;
    r.w_row    = w_row;
    r.xr_sel   = x_rsel;
    r.xr_addr  = x_raddr;
    r.xw_we    = x_we;
    r.xw_sel   = x_wsel;
    r.xw_addr  = x_waddr;
    r.xw_wdata = x_wdata;
    r.p_addr   = t_addr;
    r.t_we     = s_we;
    r.t_addr   = s_addr;
    r.t_wdata  = s_wdata;
  end
  assign rsp = r;

  // The fields this engine drives. The platform masks an idle engine only on fields that
  // another engine of the same bitstream drives as well (eng_pkg, rule 3).
  always_comb begin
    drives = '0;
    drives.busy      = '1;
    drives.done      = '1;
    drives.error     = '1;
    drives.result_v  = '1;
    drives.result    = '1;
    drives.w_re      = '1;
    drives.w_row     = '1;
    drives.xr_sel    = '1;
    drives.xr_addr   = '1;
    drives.xw_we     = '1;
    drives.xw_sel    = '1;
    drives.xw_addr   = '1;
    drives.xw_wdata  = '1;
    drives.p_addr    = '1;
    drives.t_we      = '1;
    drives.t_addr    = '1;
    drives.t_wdata   = '1;
  end
endmodule
