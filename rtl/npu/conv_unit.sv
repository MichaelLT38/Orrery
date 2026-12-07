// Convolution engine: a 3x3 convolution with eight output channels on the eight processing
// elements, followed by requantization, ReLU and 2x2 max-pooling.
//
//   sum[y][x][c]      = param[param_base + c] + sum over the 9 taps t of W[c][t] * img[(y+dy_t)*IW + x+dx_t]
//   out[y][x][c]      = saturate(sum >>> shift), max(.., 0) if relu       (the requantizer)
//   pooled[py][px][c] = largest of the 2x2 block  ->  dst[(py*PW + px)*8 + c]   (raster order, channel last)
//
// The dataflow is weight-stationary and systolic. (matvec_unit reads a new weight row from the
// weight memory in every clock.)
//  * LOAD: 9 weight rows (row t, lane c = W[c][t]) are read once and written into a nine-entry
//    weight memory beside each PE (entry t holds W[c][t]). They stay there for the whole layer:
//    each weight is reused OH*OW times.
//  * STREAM: an address walker moves the 3x3 window over the image (no im2col copy): one tap
//    per clock, 9 taps + 1 bubble = 10 clocks per output pixel. Tap steps are +1, or +OW
//    (= IW-2) at a window-row change; the next pixel starts at +1, or +3 at the end of a row.
//    The pixel value and its tag (valid, start-of-pixel, tap number) shift PE-to-PE: PE L sees
//    the stream L clocks after PE 0. Each weight memory is read with the tap number of the tag
//    one stage upstream, so a weight arrives at its PE in the same clock as its pixel.
//  * Each PE accumulates its own output channel. When the next pixel's first tap reaches PE L,
//    the sum of the previous pixel is handed to the requantizer and the PE starts a new sum, both
//    in that clock. The bubble is the clock without an operand that rule 6 of eng_pkg asks for
//    before a load. Because of the systolic skew the 8 sums are handed over on 8 consecutive
//    clocks, so one requantizer serves all PEs, and one parameter read per clock is enough.
//  * Max-pool: a row buffer (16 x 8 int8 in one EBR, read-modify-write) combines 2x2 blocks.
//    Pooled values come out in raster order, so the destination address is just a counter.
//  * Without the pool flag every requantized value is written as it arrives, in the same order.
// The output must fit the destination buffer: (in_h-2) * (in_w-2) * 8 bytes, a quarter of that
// with pooling, at most 2,048. And an input from a staging bank must fit its 1,024 bytes. These two
// conditions are products of operands, which the engine does not form. The assembler checks them
// (spec/orrery.lua); in a program that was not assembled, the addresses wrap inside the buffer.
module conv_unit
  import orrery_pkg::*;
  import eng_pkg::*;
#(
  parameter bit HAS_STAGE = 1'b0      // buffer id 3 (input staging) exists
) (
  input  logic     clk,
  input  logic     rst_n,
  input  logic     start,
  input  eng_req_t req,
  output eng_rsp_t rsp,
  output eng_rsp_t drives           // constant: the fields this engine drives
);
  // ---------------- operands ----------------
  op_conv_t op;
  assign op = op_conv_t'(req.prm);
  wire        relu       = op.relu;
  wire        pool       = op.pool;
  wire [1:0]  dst_id     = op.dst[1:0];
  wire [1:0]  src_id     = op.src[1:0];
  wire [4:0]  shift      = op.shift[4:0];
  wire [5:0]  in_w       = op.in_w[5:0];
  wire [5:0]  in_h       = op.in_h[5:0];
  wire [13:0] w_base     = op.w_row[13:0];
  wire [8:0]  param_base = op.param_base[8:0];
  // Refused (eng_pkg, rule 5). The pool row buffer holds 16 pooled columns, hence in_w <= 32 + 2;
  // the limit is 32 with or without pooling to keep the rule simple.
  wire illegal = (op.in_w < 8'd3) || (op.in_w > 8'd32) || (op.in_h < 8'd3) || (op.in_h > 8'd63)
              || (op.pool && (op.in_w[0] || op.in_h[0])) || (op.shift > 8'd31) || (op.param_base > 16'd504)
              || (op.w_row > 16'd16375)                         // nine rows, the last at 16,383 or below
              || (op.src == 8'd0) || (op.src > 8'd3) || (op.src == 8'd3 && !HAS_STAGE)
              || (op.dst == 8'd0) || (op.dst > 8'd2) || (op.src == op.dst);
  // The operand bytes are valid one clock before start (eng_pkg, rule 1), so the verdict is
  // registered. Its comparisons and additions are then outside the path that starts the engine.
  logic illegal_q;
  always_ff @(posedge clk) illegal_q <= illegal;

  // ---------------- signals of the engine port (packed into rsp at the end of the module) ----------------
  logic        busy, done, error;
  logic        issue;                  // a tap is issued in this clock
  logic [13:0] eng_w_row;
  logic        eng_w_re;
  wire  [63:0] eng_w_rdata = req.w_rdata;
  logic [1:0]  eng_a_id;
  logic [10:0] eng_a_addr;
  wire  [7:0]  eng_a_rdata = req.a_rdata;
  logic        eng_d_we;
  logic [1:0]  eng_d_id;
  logic [10:0] eng_d_addr;
  logic [7:0]  eng_d_wdata;
  logic [8:0]  eng_b_addr;
  logic [7:0]  pe_load, pe_en;
  logic [63:0] pe_a, pe_b;             // per PE: activation (delayed L clocks for PE L) and its weight
  logic        rq_v;
  logic [2:0]  rq_lane;
  logic [4:0]  rq_shift;
  logic        rq_relu;
  wire         rq_out_v    = req.rq_out_v;
  wire  [2:0]  rq_out_lane = req.rq_out_lane[2:0];
  wire signed [7:0] rq_y   = req.rq_y;
  typedef enum logic [2:0] { C_IDLE, C_LOAD, C_RUN, C_FLUSH, C_DRAIN } cstate_e;
  cstate_e st;

  // layer parameters
  logic        relu_q, pool_q;
  logic [4:0]  shift_q;
  logic [5:0]  ow_q, oh_q;             // output width / height (= in - 2)
  logic [8:0]  pbase_q;
  logic [13:0] w_base_q;

  // ---------------- weight load ----------------
  logic [3:0]  ld_cnt;
  logic        ld_v;                   // eng_w_rdata holds a weight row this clock
  logic [3:0]  ld_t;                   // the tap that row belongs to
  assign eng_w_row = w_base_q + 14'(ld_cnt);
  assign eng_w_re  = (st == C_LOAD) && (ld_cnt < 4'd9);

  // ---------------- stream: address walker ----------------
  logic [3:0]  t;                      // 0..8 taps, 9 = bubble
  logic [5:0]  x, y;
  logic [10:0] pb, ap;                 // pixel base (top-left tap), current tap address
  logic        first_pix;
  logic [4:0]  drain;
  assign eng_a_addr = ap;
  assign issue      = (st == C_RUN) && (t < 4'd9);
  wire [10:0] pbn = pb + ((x == ow_q - 1'b1) ? 11'd3 : 11'd1);   // next pixel base (+3 wraps a row)

  // valid tap, start of pixel, a pixel came before, tap number (0 to 8)
  typedef struct packed { logic v; logic s; logic p; logic [3:0] t; } tag_t;
  tag_t tag0, tag1;
  always_comb begin
    tag0 = '0;
    if (st == C_RUN)   begin tag0.v = (t < 4'd9); tag0.s = (t == 4'd0); tag0.p = !first_pix; tag0.t = t; end
    if (st == C_FLUSH) begin tag0.v = 1'b0;       tag0.s = (t == 4'd0); tag0.p = 1'b1;       end
  end

  // ---------------- systolic chain ----------------
  logic signed [7:0] sx  [8];
  tag_t              stg [8];
  // The tags are control: they become the PEs' clear and enable, so they have a reset. Without
  // one they are undefined until the first convolution has run.
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      tag1 <= '0;
      for (int L = 0; L < 8; L++) stg[L] <= '0;
    end else begin
      tag1   <= tag0;                  // aligned with eng_a_rdata (1-clock EBR read)
      stg[0] <= tag1;
      for (int L = 1; L < 8; L++) stg[L] <= stg[L-1];
    end
  end
  // pixels are data and need no reset
  always_ff @(posedge clk) begin
    sx[0]  <= $signed(eng_a_rdata);
    for (int L = 1; L < 8; L++) sx[L] <= sx[L-1];
  end

  // ---------------- weight memories ----------------
  // Nine weights per PE in a small block RAM. LOAD writes all eight memories at once, one tap
  // per clock. STREAM only reads them: the memory of PE L is addressed by the tap number of the
  // tag that reaches PE L in the next clock, and a block RAM takes one clock to read, so the
  // weight and the pixel in sx[L] arrive together.
  //
  // No clock both reads and writes a weight memory, which a block RAM would not define (see
  // ram_dp): tags are valid only in C_RUN, and the last row is written two clocks before the
  // first valid tag reaches tag1.
  logic [7:0] wq [8];
  for (genvar L = 0; L < 8; L++) begin : g_pe
    wire tag_t up = (L == 0) ? tag1 : stg[(L == 0) ? 0 : L - 1];     // the tag one stage upstream
    ram_dp #(.W(8), .DEPTH(16)) u_w (
      .clk,
      .we    (ld_v),
      .waddr (ld_t),
      .wdata (eng_w_rdata[8*L +: 8]),
      .re    (up.v),
      .raddr (up.t),
      .rdata (wq[L])
    );
    assign pe_en[L]       = stg[L].v;
    assign pe_load[L]     = stg[L].s;
    assign pe_a[8*L +: 8] = sx[L];
    assign pe_b[8*L +: 8] = wq[L];
  end

  // ---------------- hand-off and new sum: one lane per clock (systolic skew) ----------------
  // At most one PE sees a start-of-pixel tag in a clock: the tags are 10 clocks apart and the
  // chain is 8 long. That PE starts a new sum. If a pixel came before, its sum is handed over.
  always_comb begin
    rq_v = 1'b0; rq_lane = '0;
    for (int L = 0; L < 8; L++)
      if (stg[L].s) begin rq_lane = 3'(L); rq_v = stg[L].p; end
  end
  assign eng_b_addr = pbase_q + 9'(rq_lane);        // the start value of that lane's sum
  assign rq_shift   = shift_q;
  assign rq_relu    = relu_q;

  // ---------------- 2x2 max-pool row buffer ----------------
  // Requantized values arrive in raster order, channel 0..7 per pixel; px_x / px_y track them.
  // A value is read from the row buffer in the clock it arrives and written back one clock later.
  // The eight channels of a pixel arrive in eight consecutive clocks and pixels are ten clocks
  // apart, so the write of one channel coincides at most with the read of the next channel, at
  // another address.
  wire               pv = rq_out_v && busy;
  logic [5:0]        px_x, px_y;
  logic              q4_v, q4_first, q4_out;
  logic [2:0]        q4_c;
  logic [3:0]        q4_px;
  logic signed [7:0] q4_y, pr_rdata, pool_m;
  assign pool_m = q4_first ? q4_y : ((q4_y > pr_rdata) ? q4_y : pr_rdata);
  ram_dp #(.W(8), .DEPTH(128)) u_prow (
    .clk,
    .we    (q4_v),
    .waddr ({q4_px, q4_c}),
    .wdata (pool_m),
    .re    (pv),
    .raddr ({px_x[4:1], rq_out_lane}),
    .rdata (pr_rdata)
  );
  logic [10:0] wp;

  // ---------------- control ----------------
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      st <= C_IDLE; busy <= 1'b0; done <= 1'b0; error <= 1'b0;
      relu_q <= 1'b0; pool_q <= 1'b1; shift_q <= '0; ow_q <= '0; oh_q <= '0; pbase_q <= '0; w_base_q <= '0;
      eng_a_id <= 2'd1; eng_d_id <= 2'd2;
      ld_cnt <= '0; ld_v <= 1'b0; ld_t <= '0;
      t <= '0; x <= '0; y <= '0; pb <= '0; ap <= '0; first_pix <= 1'b1; drain <= '0;
      px_x <= '0; px_y <= '0;
      q4_v <= 1'b0; q4_first <= 1'b0; q4_out <= 1'b0; q4_c <= '0; q4_px <= '0; q4_y <= '0;
      wp <= '0; eng_d_we <= 1'b0; eng_d_addr <= '0; eng_d_wdata <= '0;
    end else begin
      done     <= 1'b0;
      error    <= 1'b0;
      eng_d_we <= 1'b0;
      ld_v <= eng_w_re;
      ld_t <= ld_cnt;

      unique case (st)
        C_IDLE: if (start && illegal_q) begin
          done  <= 1'b1;
          error <= 1'b1;
        end else if (start) begin
          busy <= 1'b1;
          relu_q <= relu; pool_q <= pool; shift_q <= shift; pbase_q <= param_base; w_base_q <= w_base;
          ow_q <= in_w - 6'd2; oh_q <= in_h - 6'd2;
          eng_a_id <= src_id; eng_d_id <= dst_id;
          ld_cnt <= '0; t <= '0; x <= '0; y <= '0; pb <= '0; ap <= '0; first_pix <= 1'b1;
          px_x <= '0; px_y <= '0; wp <= '0;
          st <= C_LOAD;
        end

        C_LOAD: begin                        // rows issued at ld_cnt 0..8, written one clock later
          ld_cnt <= ld_cnt + 1'b1;
          if (ld_cnt == 4'd9) st <= C_RUN;     // row 8 is written in this clock
        end

        C_RUN: begin
          if (t == 4'd9) begin               // bubble: move the window to the next pixel
            t <= '0; first_pix <= 1'b0;
            pb <= pbn; ap <= pbn;
            if (x == ow_q - 1'b1) begin
              x <= '0;
              if (y == oh_q - 1'b1) st <= C_FLUSH; else y <= y + 1'b1;
            end else x <= x + 1'b1;
          end else begin                     // next tap: +1 within a window row, +OW to the next row
            t  <= t + 1'b1;
            ap <= ap + ((t == 4'd2 || t == 4'd5) ? 11'(ow_q) : 11'd1);
          end
        end

        C_FLUSH: begin                       // one more "start" so the last pixel is handed off
          t <= t + 1'b1;
          if (t == 4'd9) begin t <= '0; drain <= '0; st <= C_DRAIN; end
        end

        C_DRAIN: begin                       // let the requant / pool pipeline empty
          drain <= drain + 1'b1;
          if (drain == 5'd16) begin busy <= 1'b0; done <= 1'b1; st <= C_IDLE; end
        end

        default: st <= C_IDLE;
      endcase

      // ---- pool: this clock reads the row buffer, q4 combines and writes ----
      q4_v <= pv; q4_c <= rq_out_lane; q4_y <= rq_y; q4_px <= px_x[4:1];
      q4_first <= !px_x[0] && !px_y[0];      // top-left of a 2x2 block
      q4_out   <=  px_x[0] &&  px_y[0];      // bottom-right: block complete
      if (pv && rq_out_lane == 3'd7) begin   // last channel of the pixel: advance raster position
        if (px_x == ow_q - 1'b1) begin px_x <= '0; px_y <= px_y + 1'b1; end
        else px_x <= px_x + 1'b1;
      end
      if (pool_q ? (q4_v && q4_out) : q4_v) begin   // pooled: when a 2x2 block is complete
        eng_d_we    <= 1'b1;
        eng_d_addr  <= wp;
        eng_d_wdata <= pool_q ? pool_m : q4_y;
        wp          <= wp + 1'b1;
      end
    end
  end

  // ---------------- engine port ----------------
  eng_rsp_t r;
  always_comb begin
    r          = '0;
    r.busy     = busy;
    r.done     = done;
    r.error    = error;
    r.issue    = issue;
    r.w_re     = eng_w_re;
    r.w_row    = eng_w_row;
    r.a_id     = eng_a_id;
    r.a_addr   = eng_a_addr;
    r.d_we     = eng_d_we;
    r.d_id     = eng_d_id;
    r.d_addr   = eng_d_addr;
    r.d_wdata  = eng_d_wdata;
    r.p_addr   = eng_b_addr;
    r.pe_load  = pe_load;
    r.pe_en    = pe_en;
    r.pe_a     = pe_a;
    r.pe_b     = pe_b;
    r.rq_v     = rq_v;
    r.rq_lane  = {1'b0, rq_lane};
    r.rq_shift = rq_shift;
    r.rq_relu  = rq_relu;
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
    drives.pe_load   = '1;
    drives.pe_en     = '1;
    drives.pe_a      = '1;
    drives.pe_b      = '1;
    drives.rq_v      = '1;
    drives.rq_lane   = '1;
    drives.rq_shift  = '1;
    drives.rq_relu   = '1;
  end
endmodule
