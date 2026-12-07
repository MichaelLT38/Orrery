// Testbench of lab 6: the requantizer against its function, with any fixed latency of 1 to 6
// clocks. The latency is measured on the first sum and required of every later one.
//
// The inputs carry values only in a clock in which in_v is high. In every other clock they are
// X, so a module that reads an input later than in the clock of in_v shows X at its output.
`timescale 1ns/1ps
module tb_rq;
  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  logic               in_v = 1'b0;
  logic [3:0]         in_lane = 'x;
  logic [16*32-1:0]   pe_acc = 'x;
  logic [31:0]        param = 'x;
  logic [4:0]         shift = 'x;
  logic               relu = 1'bx, wrap16 = 1'bx;
  logic               out_v;
  logic [3:0]         out_lane;
  logic signed [7:0]  y;
  rq dut (.*);

  localparam int MAX_LATENCY = 6;

  function automatic int expected(logic signed [31:0] a, logic signed [31:0] p, int sh, bit r, bit w16);
    logic signed [31:0] t = a + p;                       // 32 bits, as the hardware adds
    longint s;
    if (w16) t = 32'($signed(t[15:0]));
    s = longint'(t) >>> sh;
    if (s > 127) s = 127; else if (s < -128) s = -128;
    if (r && s < 0) s = 0;
    return int'(s);
  endfunction

  typedef struct { int clock; int lane; int y; } owed_t;
  owed_t owed [$];
  int clock_no = 0, latency = 0, errors = 0, asked = 0, answered = 0;

  // the middle of every clock: what is requested now is taken at the coming edge
  always @(negedge clk) if (rst_n) begin
    clock_no++;
    if (out_v === 1'b1) begin
      answered++;
      if (owed.size() == 0) begin
        errors++; if (errors <= 8) $display("  clock %0d: out_v without a request", clock_no);
      end else begin
        automatic owed_t o = owed.pop_front();
        if (latency == 0) latency = clock_no - o.clock;
        if (clock_no - o.clock != latency) begin
          errors++; if (errors <= 8) $display("  clock %0d: an answer after %0d clocks, and the first one came after %0d", clock_no, clock_no - o.clock, latency);
        end else if (out_lane !== 4'(o.lane) || $signed(y) !== o.y) begin
          errors++; if (errors <= 8) $display("  clock %0d: lane %0d, y = %0d, expected lane %0d, y = %0d", clock_no, out_lane, $signed(y), o.lane, o.y);
        end
      end
    end else if (out_v !== 1'b0) begin
      errors++; if (errors <= 8) $display("  clock %0d: out_v is %b", clock_no, out_v);
    end else if (owed.size() != 0 && clock_no - owed[0].clock > MAX_LATENCY) begin
      automatic owed_t o = owed.pop_front();
      errors++; if (errors <= 8) $display("  clock %0d: no answer within %0d clocks for the request of clock %0d", clock_no, MAX_LATENCY, o.clock);
    end
    if (in_v) begin
      owed.push_back('{clock_no, int'(in_lane), expected($signed(pe_acc[32*in_lane +: 32]), $signed(param), int'(shift), relu, wrap16)});
      asked++;
    end
  end

  // one request, or one clock without a request
  task automatic clock_with(bit request, int magnitude);
    @(posedge clk); #1;
    if (request) begin
      in_v = 1'b1; in_lane = 4'($urandom);
      for (int i = 0; i < 16; i++) pe_acc[32*i +: 32] = 32'($signed($urandom()) >>> magnitude);
      param  = 32'($signed($urandom()) >>> (magnitude + $urandom_range(0, 4)));
      shift  = 5'($urandom_range(0, (magnitude > 20) ? 6 : 31));
      relu   = 1'($urandom);
      wrap16 = ($urandom_range(0, 7) == 0);
    end else begin
      in_v = 1'b0; in_lane = 'x; pe_acc = 'x; param = 'x; shift = 'x; relu = 1'bx; wrap16 = 1'bx;
    end
  endtask

  // a sum with chosen values
  task automatic one(logic signed [31:0] a, logic signed [31:0] p, int sh, bit r, bit w16);
    @(posedge clk); #1;
    in_v = 1'b1; in_lane = 4'd5; pe_acc = 'x; pe_acc[32*5 +: 32] = a; param = p; shift = 5'(sh); relu = r; wrap16 = w16;
  endtask

  initial begin
    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    clock_with(0, 0);

    // corner cases, one after another without a free clock
    one(32'sd0, 32'sd0, 0, 0, 0);
    one(32'sd127, 32'sd0, 0, 0, 0);
    one(32'sd128, 32'sd0, 0, 0, 0);                 // saturates
    one(-32'sd128, 32'sd0, 0, 0, 0);
    one(-32'sd129, 32'sd0, 0, 0, 0);                // saturates
    one(-32'sd5, 32'sd0, 0, 1, 0);                  // ReLU
    one(32'sh7FFF_FFFF, 32'sd0, 31, 0, 0);          // the largest shift
    one(32'sh8000_0000, 32'sd0, 31, 0, 0);
    one(32'sh7FFF_FFFF, 32'sd1, 0, 0, 0);           // the sum wraps in 32 bits
    one(32'sh0001_8000, 32'sd0, 8, 0, 1);           // wrap16: the low 16 bits are negative
    one(32'sh0001_7F00, 32'sd0, 8, 0, 1);
    one(32'sd1000, -32'sd2000, 3, 0, 0);
    clock_with(0, 0);

    // bursts of sixteen, as a layer with two images produces them, and single requests
    for (int k = 0; k < 400; k++) begin
      automatic int magnitude = $urandom_range(0, 26);
      repeat (16) clock_with(1, magnitude);
      repeat ($urandom_range(0, 3)) clock_with(0, 0);
    end
    for (int k = 0; k < 3000; k++) clock_with($urandom_range(0, 2) != 0, $urandom_range(0, 26));
    repeat (MAX_LATENCY + 4) clock_with(0, 0);

    if (answered != asked && errors == 0) begin errors++; $display("  %0d answers for %0d requests", answered, asked); end
    if (errors == 0) $display("LAB PASS %0d sums, each after %0d clock(s)", asked, latency);
    else             $display("LAB FAIL %0d errors in %0d sums", errors, asked);
    $finish;
  end
endmodule
