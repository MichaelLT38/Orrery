// Matrix-vector engine: an INT8 fully connected layer on the eight processing elements.
//
// The layer is computed in groups of eight outputs. For group g and lane L (output 8g + L):
//
//   sum = param[param_base + 8g + L] + sum over i < n_in of W(row w_base + g*n_in + i, lane L) * src[i]
//   y   = saturate(sum >>> shift),  max(y, 0) if relu          (the requantizer)
//   dst[8g + L] = y,   trace[8g + L] = sum   (the trace memory has 256 words: the first 32 groups)
//
// A weight row is 64 bits, lane L in bits [8L+7:8L]. The rows of consecutive groups follow each
// other, so the row counter only increments. Every clock of the ISSUE state reads one row and
// one activation, and the activation is broadcast to all eight PEs: this is the output-stationary
// dataflow, in which each PE keeps one output's sum while the inputs stream past.
//
// One group takes n_in + 19 clocks:
//
//   LOAD    8 clocks   PE k starts a new sum (eng_pkg, rule 6)
//   ISSUE   n_in       address of one weight row and one activation per clock
//   DRAIN   3          the last operands travel: memory, operand registers, PE
//   SCAN    8          lane k is handed to the requantizer (16 clocks in dual mode)
//
// The requantized values come back four clocks after each hand-off, in the same order, and are
// written as they arrive. The next group's LOAD covers that tail, so its reads cannot meet a
// write in the same buffer.
//
// Dual mode (flag `dual`, in a build whose PEs are mac_pair): two images per pass. Image 1 is in
// buffer A and image 2 in buffer B, at the same addresses, and both buffers are read in the same
// clock. flip = 0 reads offset 0 and writes offset 1024 of both buffers; flip = 1 is the other
// way round, so two layers alternate inside each buffer (src and dst are ignored, n_in <= 1024).
// SCAN hands over 16 sums per group: the 8 lanes of image 1, then those of image 2. Only image 1
// goes to the trace memory.
//
// acc16: the requantizer takes each sum modulo 2^16 (see requant_unit).
module matvec_unit
  import orrery_pkg::*;
  import eng_pkg::*;
#(
  parameter bit HAS_DUAL  = 1'b0,     // the PEs are mac_pair: dual mode is available
  parameter bit HAS_STAGE = 1'b0      // buffer id 3 (input staging) exists
) (
  input  logic        clk,
  input  logic        rst_n,
  input  logic        start,
  input  eng_req_t    req,
  output eng_rsp_t    rsp,
  output eng_rsp_t    drives       // constant: the fields this engine drives
);
  // ---------------- operands ----------------
  op_matvec_t op;
  assign op = op_matvec_t'(req.prm);
  wire        relu       = op.relu;
  wire        dual       = op.dual;
  wire        acc16      = op.acc16;
  wire        flip       = op.flip;
  wire [1:0]  dst_id     = op.dst[1:0];
  wire [1:0]  src_id     = op.src[1:0];
  wire [4:0]  shift      = op.shift[4:0];
  wire [15:0] n_in       = op.n_in;
  wire [13:0] w_base     = op.w_row[13:0];
  wire [7:0]  n_groups   = op.n_groups;
  wire [8:0]  param_base = op.param_base[8:0];
  // Refused (eng_pkg, rule 5). In dual mode src and dst are not used and not checked.
  // The inputs must fit the memory they are read from: 2,048 bytes of an activation buffer, or
  // 1,024 of a staging bank or of half a buffer in dual mode. With at most 64 groups (the limit
  // of the parameter memory) the outputs always fit.
  wire [16:0] param_end = {1'b0, op.param_base} + {6'd0, op.n_groups, 3'd0};     // one past the last start value
  wire        short_src = op.dual || (op.src == 8'd3);
  wire illegal = (op.n_groups == 8'd0) || (op.shift > 8'd31) || (op.dual && !HAS_DUAL) || (param_end > 17'd512)
              || (op.n_in > (short_src ? 16'd1024 : 16'd2048)) || (op.w_row > 16'd16383)
              || (!op.dual && (op.src == 8'd0 || op.src > 8'd3 || (op.src == 8'd3 && !HAS_STAGE)
                               || op.dst == 8'd0 || op.dst > 8'd2 || op.src == op.dst));
  // The operand bytes are valid one clock before start (eng_pkg, rule 1), so the verdict is
  // registered. Its comparisons and additions are then outside the path that starts the engine.
  logic illegal_q;
  always_ff @(posedge clk) illegal_q <= illegal;

  typedef enum logic [2:0] { M_IDLE, M_LOAD, M_ISSUE, M_DRAIN, M_SCAN, M_FLUSH } mstate_e;
  mstate_e st;

  logic        busy, done, error;
  logic        relu_q, dual_q, acc16_q, flip_q;
  logic [1:0]  src_id_q, dst_id_q;
  logic [4:0]  shift_q;
  logic [15:0] n_in_q;
  logic [7:0]  n_groups_q;
  logic [8:0]  param_base_q;

  logic [7:0]  g;                    // group being computed
  logic [3:0]  k;                    // LOAD: PE.  SCAN: {image, lane}
  logic [15:0] left;                 // rows still to issue in this group
  logic [13:0] row;
  logic [10:0] aaddr;
  logic [7:0]  go;                   // group of the value the requantizer returns next

  // operand pipeline: address in clock i, memory data in i+1, operand registers (and pe_en) in i+2
  logic        v1, v2;
  logic [63:0] wq;
  logic signed [7:0] aq, aq2;

  wire       issuing  = (st == M_ISSUE);
  wire [3:0] k_last   = dual_q ? 4'd15 : 4'd7;
  wire       last_grp = (g == n_groups_q - 1'b1);

  // a requantized value arrives
  wire       wr       = req.rq_out_v && busy;
  wire [3:0] wr_lane  = req.rq_out_lane;
  wire       wr_last  = wr && (wr_lane == k_last);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      st <= M_IDLE; busy <= 1'b0; done <= 1'b0; error <= 1'b0;
      relu_q <= 1'b0; dual_q <= 1'b0; acc16_q <= 1'b0; flip_q <= 1'b0;
      src_id_q <= 2'd1; dst_id_q <= 2'd2;
      shift_q <= '0; n_in_q <= '0; n_groups_q <= '0; param_base_q <= '0;
      g <= '0; k <= '0; left <= '0; row <= '0; aaddr <= '0; go <= '0;
      v1 <= 1'b0; v2 <= 1'b0; wq <= '0; aq <= '0; aq2 <= '0;
    end else begin
      done  <= 1'b0;
      error <= 1'b0;

      v1 <= issuing;
      v2 <= v1;
      if (v1) begin
        wq  <= req.w_rdata;
        aq  <= req.a_rdata;
        aq2 <= dual_q ? req.a2_rdata : 8'd0;
      end

      if (wr_last) go <= go + 1'b1;

      unique case (st)
        M_IDLE: if (start && illegal_q) begin
          done  <= 1'b1;
          error <= 1'b1;
        end else if (start) begin
          relu_q       <= relu;
          dual_q       <= HAS_DUAL && dual;
          acc16_q      <= acc16;
          flip_q       <= HAS_DUAL && dual && flip;
          src_id_q     <= (HAS_DUAL && dual) ? 2'd1 : src_id;
          dst_id_q     <= dst_id;
          shift_q      <= shift;
          n_in_q       <= n_in;
          n_groups_q   <= n_groups;
          param_base_q <= param_base;
          row          <= w_base;
          g            <= '0;
          k            <= '0;
          go           <= '0;
          busy         <= 1'b1;
          st           <= M_LOAD;
        end

        M_LOAD: begin
          k     <= k + 1'b1;
          aaddr <= '0;
          left  <= n_in_q;
          if (k == 4'd7) st <= (n_in_q == 16'd0) ? M_DRAIN : M_ISSUE;
        end

        M_ISSUE: begin
          row          <= row + 1'b1;
          aaddr        <= aaddr + 1'b1;
          left         <= left - 1'b1;
          if (left == 16'd1) st <= M_DRAIN;
        end

        // The last operands are given to the PEs in the clock in which v2 is set. The first
        // hand-off follows two clocks later, as rule 6 requires.
        M_DRAIN: begin
          k <= '0;
          if (!v1 && !v2) st <= M_SCAN;
        end

        M_SCAN: begin
          k <= k + 1'b1;
          if (k == k_last) begin
            k <= '0;
            if (last_grp) st <= M_FLUSH;
            else begin g <= g + 1'b1; st <= M_LOAD; end
          end
        end

        M_FLUSH: if (wr_last) begin      // the last value has been written
          busy <= 1'b0;
          done <= 1'b1;
          st   <= M_IDLE;
        end

        default: st <= M_IDLE;
      endcase
    end
  end

  // ---------------- engine port ----------------
  eng_rsp_t r;
  always_comb begin
    r           = '0;
    r.busy      = busy;
    r.done      = done;
    r.error     = error;
    r.issue     = issuing;
    // weights and activations
    r.w_re      = issuing;
    r.w_row     = row;
    r.a_id      = src_id_q;
    r.a_addr    = dual_q ? {flip_q, aaddr[9:0]} : aaddr;
    // the same activation, load and enable for all eight PEs
    r.pe_load   = (st == M_LOAD) ? (N_PE'(1) << k[2:0]) : '0;
    r.pe_en     = {N_PE{v2}};
    r.pe_a      = {N_PE{aq}};
    r.pe_a2     = aq2;
    r.pe_b      = wq;
    // the parameter index goes with a load and with a hand-off
    r.p_addr    = param_base_q + {g[5:0], k[2:0]};
    r.rq_v      = (st == M_SCAN);
    r.rq_lane   = k;
    r.rq_shift  = shift_q;
    r.rq_relu   = relu_q;
    r.rq_wrap16 = acc16_q;
    // results, as the requantizer returns them
    r.d_we      = wr;
    r.d_id      = dual_q ? (wr_lane[3] ? 2'd2 : 2'd1) : dst_id_q;
    r.d_addr    = dual_q ? {~flip_q, go[6:0], wr_lane[2:0]} : {go, wr_lane[2:0]};
    r.d_wdata   = req.rq_y;
    r.t_we      = wr && !wr_lane[3] && (go[7:5] == 3'd0);       // image 1, outputs 0 to 255
    r.t_addr    = {go[4:0], wr_lane[2:0]};
    r.t_wdata   = req.rq_acc;
  end
  assign rsp = r;

  // The fields this engine drives. The platform masks an idle engine only on fields that
  // another engine of the same bitstream drives as well (eng_pkg, rule 3).
  always_comb begin
    drives = '0;
    drives.busy      = '1;
    drives.done      = '1;
    drives.error     = '1;
    drives.issue     = '1;
    drives.w_re      = '1;
    drives.w_row     = '1;
    drives.a_id      = '1;
    drives.a_addr    = '1;
    drives.d_we      = '1;
    drives.d_id      = '1;
    drives.d_addr    = '1;
    drives.d_wdata   = '1;
    drives.p_addr    = '1;
    drives.t_we      = '1;
    drives.t_addr    = '1;
    drives.t_wdata   = '1;
    drives.pe_load   = '1;
    drives.pe_en     = '1;
    drives.pe_a      = '1;
    drives.pe_a2     = '1;
    drives.pe_b      = '1;
    drives.rq_v      = '1;
    drives.rq_lane   = '1;
    drives.rq_shift  = '1;
    drives.rq_relu   = '1;
    drives.rq_wrap16 = '1;
  end
endmodule
