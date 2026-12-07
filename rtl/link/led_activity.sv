// Activity indicator for the RGB LED: a pulse stretcher.
// An inference takes 0.3 ms (0.33 us on the LUT network), which is too short to see. Each state is
// therefore held for a minimum time, as a disk activity light is:
//   state 1 "working": while busy, and for THINK_TICKS ticks after busy ends
//   state 2 "ready":   for DONE_TICKS ticks once "working" is over, if a result came out
//   state 0 idle
// Inferences that follow each other closely keep the state at "working"; "ready" shows after the last.
//
// Time is counted in ticks supplied by the parent (one clock in every 2^19, about 21.8 ms at
// 24 MHz), so the two hold counters are 5 bits wide. Because busy can end anywhere between two
// ticks, a hold of N ticks lasts between N-1 and N tick periods:
//   THINK_TICKS = 20: 415..437 ms      DONE_TICKS = 15: 306..328 ms
// The top level maps the state to a colour (red, green, blue for 1, 2, 0).
module led_activity #(
  parameter int THINK_TICKS = 20,
  parameter int DONE_TICKS  = 15
) (
  input  logic       clk,
  input  logic       rst_n,
  input  logic       tick,             // one clock long, at a fixed period
  input  logic       busy,             // an engine is computing
  input  logic       done,             // one clock: a result is ready
  output logic [1:0] state             // 0 idle, 1 working, 2 ready
);
  localparam int W = $clog2(((THINK_TICKS > DONE_TICKS) ? THINK_TICKS : DONE_TICKS) + 1);
  logic [W-1:0] think_cnt, done_cnt;
  logic         pending;               // a result arrived while "working" was still showing

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      think_cnt <= '0; done_cnt <= '0; pending <= 1'b0;
    end else begin
      if (done) pending <= 1'b1;
      if (busy) begin
        think_cnt <= W'(THINK_TICKS);  // restart the hold at every busy clock
        done_cnt  <= '0;               // a new inference interrupts "ready"
      end else if (think_cnt != '0) begin
        if (tick) begin
          think_cnt <= think_cnt - 1'b1;
          if (think_cnt == W'(1) && (pending || done)) begin   // "working" ends and "ready" starts in the same clock
            pending  <= 1'b0;
            done_cnt <= W'(DONE_TICKS);
          end
        end
      end else if (pending) begin      // a result that arrived after "working" had already ended
        pending  <= 1'b0;
        done_cnt <= W'(DONE_TICKS);
      end else if (done_cnt != '0) begin
        if (tick) done_cnt <= done_cnt - 1'b1;
      end
    end
  end

  assign state = (busy || think_cnt != '0) ? 2'd1 : (done_cnt != '0) ? 2'd2 : 2'd0;
endmodule
