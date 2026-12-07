// The two RAM modules on Lattice's model of the block RAM: every shape of EBR (256 x 16, 512 x 8,
// 1,024 x 4, 2,048 x 2), words wider than one EBR, and words that fill the last EBR only partly.
// Each case fills its RAM, then runs random reads and writes against an array.
//
// Also checked: the read data is X in every clock that does not follow a read (rule 2 of
// ram_dp.sv). Rule 1 (no read and write of one row in a clock) is obeyed by the stimulus;
// breaking it is an error by design, so that case is not part of a passing run.
`timescale 1ns/1ps

module ram_dp_case #(
  parameter int W     = 8,
  parameter int DEPTH = 128,
  parameter int OPS   = 6000
) (
  input  logic clk,
  output int   errors,
  output logic done
);
  localparam int AW = $clog2(DEPTH);
  localparam int RB = (AW < 8) ? AW : 8;         // the address bits that select the row of the EBR
  logic          we = 1'b0, re = 1'b0;
  logic [AW-1:0] waddr = '0, raddr = '0;
  logic [W-1:0]  wdata = '0, rdata;
  ram_dp #(.W(W), .DEPTH(DEPTH)) dut (.*);

  logic [W-1:0] model [DEPTH];
  logic         exp_v = 1'b0;
  logic [W-1:0] exp_d;

  function automatic logic [W-1:0] word();
    return W'({$urandom(), $urandom()});
  endfunction

  initial begin
    done = 1'b0;
    for (int n = 0; n < DEPTH + OPS; n++) begin
      @(negedge clk);
      we = 1'b0; re = 1'b0;
      if (n < DEPTH) begin                       // every address once, so that no read meets an unwritten word
        we = 1'b1; waddr = AW'(n); wdata = word();
      end else begin
        we = 1'($urandom_range(0, 1)); re = 1'($urandom_range(0, 2) != 0);
        waddr = AW'($urandom_range(0, DEPTH - 1)); raddr = AW'($urandom_range(0, DEPTH - 1)); wdata = word();
        if (we && re && waddr[RB-1:0] == raddr[RB-1:0]) raddr[0] = !raddr[0];        // rule 1: another row
      end
    end
    @(negedge clk); we = 1'b0; re = 1'b0;
    @(negedge clk); done = 1'b1;
  end

  always @(posedge clk) begin
    if (we) model[waddr] <= wdata;
    exp_v <= re;
    if (re) exp_d <= model[raddr];
  end

  initial errors = 0;
  always @(negedge clk) begin
    if (exp_v) begin
      if (rdata !== exp_d) begin errors++; if (errors < 5) $error("%m (%0d x %0d): read %h, expected %h", DEPTH, W, rdata, exp_d); end
    end else if (rdata !== {W{1'bx}}) begin
      errors++; if (errors < 5) $error("%m (%0d x %0d): read data %h in a clock that does not follow a read", DEPTH, W, rdata);
    end
  end
endmodule

module ram_sp_case #(
  parameter int W     = 8,
  parameter int DEPTH = 512,
  parameter int OPS   = 6000
) (
  input  logic clk,
  output int   errors,
  output logic done
);
  localparam int AW = $clog2(DEPTH);
  logic          we = 1'b0;
  logic [AW-1:0] addr = '0;
  logic [W-1:0]  wdata = '0, rdata;
  ram_sp #(.W(W), .DEPTH(DEPTH)) dut (.*);

  logic [W-1:0] model [DEPTH];
  logic         exp_v = 1'b0;
  logic [W-1:0] exp_d;

  initial begin
    done = 1'b0;
    for (int n = 0; n < DEPTH + OPS; n++) begin
      @(negedge clk);
      if (n < DEPTH) begin we = 1'b1; addr = AW'(n); end
      else begin we = 1'($urandom_range(0, 3) == 0); addr = AW'($urandom_range(0, DEPTH - 1)); end
      wdata = W'({$urandom(), $urandom()});
    end
    @(negedge clk); we = 1'b0;
    @(negedge clk); done = 1'b1;
  end

  always @(posedge clk) begin
    if (we) model[addr] <= wdata;
    exp_v <= !we;
    if (!we) exp_d <= model[addr];
  end

  initial errors = 0;
  always @(negedge clk) begin
    if (exp_v) begin
      if (rdata !== exp_d) begin errors++; if (errors < 5) $error("%m (%0d x %0d): read %h, expected %h", DEPTH, W, rdata, exp_d); end
    end else if (rdata !== {W{1'bx}}) begin
      errors++; if (errors < 5) $error("%m (%0d x %0d): read data %h in the clock after a write", DEPTH, W, rdata);
    end
  end
endmodule

module tb_ram;
  logic clk = 1'b0;
  always #5 clk = ~clk;

  localparam int NC = 13;
  int   e [NC];
  logic d [NC];

  // the shapes this project uses
  ram_dp_case #(.W(8),  .DEPTH(16))   c0  (.clk, .errors(e[0]),  .done(d[0]));    // conv weights
  ram_dp_case #(.W(8),  .DEPTH(128))  c1  (.clk, .errors(e[1]),  .done(d[1]));    // pool row buffer
  ram_dp_case #(.W(8),  .DEPTH(512))  c2  (.clk, .errors(e[2]),  .done(d[2]));    // FIFO
  ram_dp_case #(.W(8),  .DEPTH(2048)) c3  (.clk, .errors(e[3]),  .done(d[3]));    // staging: 4 EBRs of 2,048 x 2
  ram_sp_case #(.W(8),  .DEPTH(2048)) c4  (.clk, .errors(e[4]),  .done(d[4]));    // activation buffer
  ram_sp_case #(.W(8),  .DEPTH(512))  c5  (.clk, .errors(e[5]),  .done(d[5]));    // parameter lane, program
  ram_sp_case #(.W(8),  .DEPTH(256))  c6  (.clk, .errors(e[6]),  .done(d[6]));    // trace lane
  ram_sp_case #(.W(64), .DEPTH(16))   c7  (.clk, .errors(e[7]),  .done(d[7]));    // bit buffer: 4 EBRs of 256 x 16
  // the remaining shape, and words that end inside an EBR
  ram_dp_case #(.W(8),  .DEPTH(1024)) c8  (.clk, .errors(e[8]),  .done(d[8]));    // 2 EBRs of 1,024 x 4
  ram_dp_case #(.W(5),  .DEPTH(300))  c9  (.clk, .errors(e[9]),  .done(d[9]));
  ram_dp_case #(.W(20), .DEPTH(256))  c10 (.clk, .errors(e[10]), .done(d[10]));
  ram_dp_case #(.W(7),  .DEPTH(2000)) c11 (.clk, .errors(e[11]), .done(d[11]));
  ram_dp_case #(.W(1),  .DEPTH(2))    c12 (.clk, .errors(e[12]), .done(d[12]));

  initial begin
    automatic int total = 0;
    for (int i = 0; i < NC; i++) wait (d[i] === 1'b1);
    for (int i = 0; i < NC; i++) total += e[i];
    $display("  %0d RAMs, each filled and then given 6,000 random reads and writes", NC);
    if (total == 0) $display("TB_RAM PASS");
    else            $display("TB_RAM FAIL (%0d errors)", total);
    $finish;
  end

  initial begin
    #10ms;
    $display("TB_RAM FAIL (timeout)");
    $finish;
  end
endmodule
