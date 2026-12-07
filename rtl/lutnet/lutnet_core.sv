// LUT network core: the host link, a 784-bit input register and the generated network
// (lutnet_gen.sv, written by sw/lua/train_lutnet.lua). The trained truth tables are the circuit;
// there are no weights, no program and no engines.
//
// The link and the address map are those of the NPU bitstreams (docs/spec/reference.md), with
// the regions that apply here:
//   BITS   the input, write-only: the rectangle of the image that the network reads
//          (lutnet_in_pkg, written by tools/lutnet_input.lua; 24 x 24 pixels = 72 bytes for the
//          present model), row by row. Bit j of the rectangle is bit j % 8 of byte j / 8, and 1
//          means pixel >= 128. The register is a shift register: write all its bytes in order
//          in one WRITE. The offset is not used.
//   TRACE  the ten class scores of the last RUN, one 32-bit word each
//   REGS   ID, VERSION, CAPS, STATUS, RESULT, CYCLES, UPTIME, RUNS, LINK_FRAMES and CONTROL.
//          The other registers read as zero: their counters would cost cells and wires that
//          this design needs for the network.
// RUN waits for the network's pipeline (LATENCY clocks). RESULT is the digit. The start pc and
// the flags of the RUN are not used. The network takes a new input every clock; the link is the
// limit.
module lutnet_core
  import orrery_pkg::*;
  import lutnet_in_pkg::*;
#(
  parameter bit STREAM = 1'b0,  // the link is a byte stream (Fomu) in place of SPI
  parameter int LATENCY = 8     // x -> h1 -> h2 -> scores (3) -> argmax tree (4) (+1 for the input write)
) (
  input  logic        clk,
  input  logic        rst_n,
  input  logic        sck,
  input  logic        mosi,
  output logic        miso,
  output logic        miso_oe,
  input  logic [7:0]  s_rx_data,       // the byte stream, with STREAM
  input  logic        s_rx_valid,
  output logic        s_rx_ready,
  output logic [7:0]  s_tx_data,
  output logic        s_tx_valid,
  input  logic        s_tx_ready,
  output logic [2:0]  led_color,
  output logic        reboot,          // CONTROL.reboot: the PC asks for the board's boot loader
  output logic [15:0] frame_cnt,
  output logic [15:0] err_cnt,
  output logic [1:0]  led_state        // activity LED: 0 idle, 1 thinking, 2 decided (led_activity)
);
  localparam logic [15:0] REGIONS  = (16'd1 << REGION_BITS) | (16'd1 << REGION_TRACE) | (16'd1 << REGION_REGS);
  localparam logic [15:0] READABLE = (16'd1 << REGION_TRACE) | (16'd1 << REGION_REGS);   // the input cannot be read back

  logic        mem_req, mem_we;
  logic [20:0] mem_addr;
  logic [7:0]  mem_wdata, mem_rdata;
  wire  [3:0]  region = mem_addr[20:17];
  logic        run_start, run_done, run_bank, outstanding, queued;
  logic [4:0]  run_pc;
  logic [3:0]  result;                  // RESULT: the digit of the last RUN
  err_e        last_error;
  logic        rx_strobe, tx_strobe;

  link_core #(.REGIONS(REGIONS), .READABLE(READABLE), .STREAM(STREAM)) u_link (
    .clk, .rst_n, .sck, .mosi, .miso, .miso_oe,
    .s_rx_data, .s_rx_valid, .s_rx_ready, .s_tx_data, .s_tx_valid, .s_tx_ready,
    .mem_req, .mem_we, .mem_addr, .mem_wdata, .mem_rdata,
    .run_start, .run_pc, .run_bank, .run_done,
    .run_reply ({32'(LATENCY), 28'd0, result}),
    .outstanding, .queued,
    .frame_cnt, .err_cnt, .last_error, .rx_strobe, .tx_strobe
  );

  // ---------------- input register: a byte-wide shift register ----------------
  // It holds only the rectangle of the image that the network reads. A flip-flop for a pixel
  // that no neuron reads would cost a logic cell for nothing, and the border of an MNIST image
  // is such pixels: 208 of 784 for the present model.
  // Every write shifts the register down by 8 bits and puts the new byte on top, so after the
  // host has written all bytes in order, byte 0 is in xin[7:0]. Each flip-flop only talks to its
  // neighbour. (Writes addressed by byte would send mem_wdata to every byte group through a wide
  // decoder; with the network filling the chip, the router could not complete those nets.)
  logic [IN_BITS-1:0] xin;
  always_ff @(posedge clk)
    if (mem_req && mem_we && region == REGION_BITS)
      xin <= {mem_wdata, xin[IN_BITS-1:8]};

  // the generated network takes the whole image as its port: the pixels outside the rectangle
  // are constants that nothing reads
  logic [783:0] x_image;
  always_comb begin
    x_image = '0;
    for (int r = 0; r < IN_ROWS; r++)
      for (int c = 0; c < IN_COLS; c++)
        x_image[(IN_ROW0 + r) * 28 + IN_COL0 + c] = xin[r * IN_COLS + c];
  end

  // ---------------- the network ----------------
  logic [3:0] gen_digit;              // the generator's single-cycle argmax: unused (9-deep chain,
  logic [6:0] scores [10];            // 14 MHz); synthesis prunes it
  lutnet_gen u_net (.clk, .x(x_image), .digit(gen_digit), .scores);

  // ---------------- pipelined tournament argmax (lowest index wins ties) ----------------
  // Each match keeps the LEFT (lower-index) candidate unless the right one is strictly greater.
  typedef struct packed { logic [6:0] v; logic [3:0] i; } cand_t;
  function automatic cand_t win(cand_t a, cand_t b);
    return (b.v > a.v) ? b : a;
  endfunction
  cand_t r1 [5], r2 [3], r3 [2];
  logic [3:0] digit;
  cand_t final_w;                         // NB: Synplify can't select a field of a function result
  assign final_w = win(r3[0], r3[1]);
  always_ff @(posedge clk) begin
    for (int k = 0; k < 5; k++) r1[k] <= win({scores[2*k], 4'(2*k)}, {scores[2*k+1], 4'(2*k+1)});   // packed {v, i} (Synplify rejects '{...} here)
    r2[0] <= win(r1[0], r1[1]);
    r2[1] <= win(r1[2], r1[3]);
    r2[2] <= r1[4];
    r3[0] <= win(r2[0], r2[1]);
    r3[1] <= r2[2];
    digit <= final_w.i;
  end

  // ---------------- RUN ----------------
  logic [3:0]  wait_cnt;
  logic        running;
  logic [31:0] runs, uptime;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      running <= 1'b0; wait_cnt <= '0; run_done <= 1'b0; result <= '0; runs <= '0; uptime <= '0;
    end else begin
      uptime   <= uptime + 1'b1;
      run_done <= 1'b0;
      if (run_start) begin
        running  <= 1'b1;
        wait_cnt <= '0;
      end else if (running) begin
        wait_cnt <= wait_cnt + 1'b1;
        if (wait_cnt == 4'(LATENCY - 1)) begin
          running  <= 1'b0;
          run_done <= 1'b1;
          result   <= digit;
          runs     <= runs + 1'b1;
        end
      end
    end
  end

  // status light: the 8-clock RUN is shown as "working" for 0.4 s and "ready" for 0.3 s
  led_activity u_led (.clk, .rst_n, .tick (&uptime[18:0]), .busy (running), .done (run_done), .state (led_state));

  // ---------------- registers ----------------
  reg_caps_t   r_caps;
  reg_status_t r_status;
  always_comb begin
    r_caps           = '0;
    r_caps.lutnet    = 1'b1;
    r_status         = '0;
    r_status.boot    = 2'd3;            // no boot loader
    r_status.led     = led_state;
    r_status.running = running;
    r_status.queued  = queued;
    r_status.error   = 8'(last_error);
  end
  logic [31:0] reg_word [16];
  always_comb begin
    for (int k = 0; k < 16; k++) reg_word[k] = '0;
    reg_word[REG_ID]          = REG_ID_VALUE;
    reg_word[REG_VERSION]     = {16'd0, VERSION_MAJOR, VERSION_MINOR};
    reg_word[REG_CAPS]        = r_caps;
    reg_word[REG_STATUS]      = r_status;
    reg_word[REG_RESULT]      = {28'd0, result};
    reg_word[REG_CYCLES]      = 32'(LATENCY);
    reg_word[REG_UPTIME]      = uptime;
    reg_word[REG_RUNS]        = runs;
    reg_word[REG_LINK_FRAMES] = {err_cnt, frame_cnt};
  end
  logic [7:0]   regs_rdata;
  reg_control_t control;
  regs_unit u_regs (
    .clk, .rst_n,
    .word   (reg_word),
    .req    (mem_req && region == REGION_REGS),
    .we     (mem_we),
    .offset (mem_addr[6:0]),
    .wdata  (mem_wdata),
    .rdata  (regs_rdata),
    .control
  );
  assign led_color = control.led_rgb;
  assign reboot    = control.reboot;

  // ---------------- host reads: the byte is valid from the clock after the request ----------------
  // TRACE holds score k as the 32-bit word k. (The 784-bit input cannot be read back: a 98-to-1
  // byte multiplexer would cost about 250 LUT4s and their wiring.)
  logic       sel_regs;
  logic [7:0] trace_byte;
  always_ff @(posedge clk) if (mem_req) begin
    sel_regs   <= (region == REGION_REGS);
    trace_byte <= (mem_addr[1:0] == 2'd0 && mem_addr[9:2] < 8'd10) ? {1'b0, scores[mem_addr[5:2]]} : 8'h00;
  end
  assign mem_rdata = sel_regs ? regs_rdata : trace_byte;
endmodule
