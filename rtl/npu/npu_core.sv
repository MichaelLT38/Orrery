// NPU core: the platform (host link, boot loader, sequencer, memories, registers, processing
// elements, requantizer) and the engines a bitstream contains.
//
// Every engine has the same port (eng_pkg). The platform sends one request struct to all of
// them and ORs their response structs. Before the OR it masks an idle engine on the fields that
// another engine of the same bitstream also drives. A slot without an engine contributes
// zeros, and the sequencer refuses its opcode.
//
// Parameters select what is built:
//   HAS_MATVEC  INT8 matrix-vector engine           HAS_CONV   3x3 convolution engine
//   HAS_BNN     XNOR-popcount engine                HAS_DUAL   PEs are MAC16s in dual 8x8 mode
//   HAS_STAGE   input staging buffer (streaming)    HAS_BOOT   model loaded from flash at power-up
//   ACC_W       with HAS_DUAL: width of the 16 accumulators, which are built from logic cells.
//               Without HAS_DUAL each PE uses the 32-bit accumulator inside its MAC16.
//
// The interface to the PC (link, address map, registers, instructions) is contract version 2:
// docs/spec/reference.md, generated from spec/orrery.lua like the package orrery_pkg.
module npu_core
  import orrery_pkg::*;
  import eng_pkg::*;
#(
  parameter bit          HAS_BOOT   = 1'b0,
  parameter bit          HAS_MATVEC = 1'b1,
  parameter bit          HAS_BNN    = 1'b1,
  parameter bit          HAS_CONV   = 1'b0,
  parameter bit          HAS_DUAL   = 1'b0,     // not together with HAS_CONV
  parameter bit          HAS_STAGE  = 1'b0,
  parameter bit          STREAM     = 1'b0,     // the link is a byte stream (Fomu) in place of SPI
  parameter int          ACC_W      = 24,
  parameter logic [23:0] FLASH_BASE = orrery_pkg::FLASH_BASE,
  parameter int          BOOT_WAIT  = 24_000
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
  output logic [2:0]  led_color,       // idle colour, from the CONTROL register
  output logic        reboot,          // CONTROL.reboot: the PC asks for the board's boot loader
  output logic [15:0] frame_cnt,
  output logic [15:0] err_cnt,
  // boot SPI master (shares pins with the link: sck = pin 15, mosi = pin 14, miso = pin 17)
  output logic        boot_spi_active,
  output logic        boot_spi_sck,
  output logic        boot_spi_mosi,
  output logic        boot_spi_cs_n,
  input  logic        boot_spi_miso,
  output logic        boot_done,
  output logic [1:0]  boot_status,
  output logic [11:0] boot_pass,
  output logic [11:0] boot_total,
  output logic [1:0]  led_state        // status light: 0 idle, 1 working, 2 ready (led_activity)
);
  localparam int N_ACC = HAS_DUAL ? 2 * N_PE : N_PE;      // accumulators: {image 2, image 1} with HAS_DUAL
  localparam int PE_W  = HAS_DUAL ? ACC_W : 32;           // their width

  // what this bitstream contains: engine slots and regions of the address map
  localparam logic [N_ENG-1:0] ENGINES =
      (N_ENG'(HAS_MATVEC) << ENG_MATVEC) | (N_ENG'(HAS_CONV) << ENG_CONV) | (N_ENG'(HAS_BNN) << ENG_BNN) | (N_ENG'(1) << ENG_ARGMAX);
  localparam logic [15:0] REGIONS = REGIONS_DEFINED
      & ~(HAS_STAGE ? 16'd0 : (16'd1 << REGION_STAGE))
      & ~(HAS_BNN   ? 16'd0 : (16'd1 << REGION_BITS));

  // ---------------- host link ----------------
  logic        mem_req, mem_we;
  logic [20:0] mem_addr;
  logic [7:0]  mem_wdata, mem_rdata;
  logic        run_start, run_bank, outstanding, queued;
  logic [4:0]  run_pc;
  err_e        last_error;
  logic        rx_strobe, tx_strobe;

  logic        seq_busy, seq_done;
  logic [31:0] seq_result, seq_cycles;

  link_core #(.REGIONS(REGIONS), .STREAM(STREAM)) u_link (
    .clk, .rst_n (rst_n & boot_done), .sck, .mosi, .miso, .miso_oe,
    .s_rx_data, .s_rx_valid, .s_rx_ready, .s_tx_data, .s_tx_valid, .s_tx_ready,
    .mem_req, .mem_we, .mem_addr, .mem_wdata, .mem_rdata,
    .run_start, .run_pc, .run_bank,
    .run_done  (seq_done),
    .run_reply ({seq_cycles, seq_result}),
    .outstanding, .queued,
    .frame_cnt, .err_cnt, .last_error, .rx_strobe, .tx_strobe
  );

  // ---------------- boot loader and self test ----------------
  logic        bt_req, bt_we, bt_run_start;
  logic [3:0]  bt_region;
  logic [16:0] bt_addr;
  logic [7:0]  bt_wdata;

  if (HAS_BOOT) begin : g_boot
    boot_unit #(.FLASH_BASE(FLASH_BASE), .WAIT_CYCLES(BOOT_WAIT), .ACC_BITS(PE_W)) u_boot (
      .clk, .rst_n,
      .spi_active (boot_spi_active), .spi_sck (boot_spi_sck), .spi_mosi (boot_spi_mosi),
      .spi_cs_n (boot_spi_cs_n), .spi_miso (boot_spi_miso),
      .m_req (bt_req), .m_we (bt_we), .m_region (bt_region), .m_addr (bt_addr), .m_wdata (bt_wdata),
      .run_start (bt_run_start), .run_done (seq_done), .run_result (seq_result),
      .done (boot_done), .status (boot_status), .n_pass (boot_pass), .n_total (boot_total)
    );
  end else begin : g_no_boot
    assign boot_spi_active = 1'b0;
    assign boot_spi_sck    = 1'b0;
    assign boot_spi_mosi   = 1'b0;
    assign boot_spi_cs_n   = 1'b1;
    assign bt_req = 1'b0; assign bt_we = 1'b0; assign bt_region = '0; assign bt_addr = '0; assign bt_wdata = '0;
    assign bt_run_start = 1'b0;
    assign boot_done   = 1'b1;
    assign boot_status = 2'd3;                 // no boot loader
    assign boot_pass   = '0;
    assign boot_total  = '0;
  end

  // the memories' host port belongs to the boot loader until boot is done, then to the link
  wire        h_req    = boot_done ? mem_req         : bt_req;
  wire        h_we     = boot_done ? mem_we          : bt_we;
  wire [3:0]  h_region = boot_done ? mem_addr[20:17] : bt_region;
  wire [16:0] h_addr   = boot_done ? mem_addr[16:0]  : bt_addr;
  wire [7:0]  h_wdata  = boot_done ? mem_wdata       : bt_wdata;

  // ---------------- sequencer ----------------
  logic [N_ENG-1:0]        eng_start;
  logic [OPERAND_BITS-1:0] seq_prm;
  logic [8:0]              seq_p_addr;
  logic [7:0]              seq_p_rdata;

  eng_req_t req;                        // one request, sent to every engine
  eng_rsp_t rsp [N_ENG];                // one response per engine slot
  eng_rsp_t drv [N_ENG];                // constant per slot: the fields that engine drives
  eng_rsp_t eng;                        // the responses ORed together

  seq_unit #(.ENGINES(ENGINES)) u_seq (
    .clk, .rst_n,
    .start        (run_start | bt_run_start),
    .start_pc     (boot_done ? run_pc : 5'd0),
    .busy         (seq_busy),
    .done         (seq_done),
    .result       (seq_result),
    .cycles       (seq_cycles),
    .p_addr       (seq_p_addr),
    .p_rdata      (seq_p_rdata),
    .eng_start,
    .prm          (seq_prm),
    .eng_done     (eng.done),
    .eng_error    (eng.error),
    .eng_result_v (eng.result_v),
    .eng_result   (eng.result)
  );

  // ---------------- engines ----------------
  logic [63:0] eng_w_rdata, eng_xr_rdata;
  logic [7:0]  eng_a_rdata, eng_a2_rdata;
  logic [31:0] eng_p_rdata;
  logic        rq_out_v;
  logic [3:0]  rq_out_lane;
  logic signed [7:0]  rq_y;
  logic signed [31:0] rq_acc;

  always_comb begin
    req             = '0;
    req.prm         = seq_prm;
    req.w_rdata     = eng_w_rdata;
    req.a_rdata     = eng_a_rdata;
    req.a2_rdata    = eng_a2_rdata;
    req.p_rdata     = eng_p_rdata;
    req.x_rdata     = eng_xr_rdata;
    req.rq_out_v    = rq_out_v;
    req.rq_out_lane = rq_out_lane;
    req.rq_y        = rq_y;
    req.rq_acc      = rq_acc;
  end

  if (HAS_MATVEC) begin : g_mv
    matvec_unit #(.HAS_DUAL(HAS_DUAL), .HAS_STAGE(HAS_STAGE)) u_mv (
      .clk, .rst_n, .start (eng_start[ENG_MATVEC]), .req, .rsp (rsp[ENG_MATVEC]), .drives (drv[ENG_MATVEC]));
  end else begin : g_no_mv
    assign rsp[ENG_MATVEC] = '0;
    assign drv[ENG_MATVEC] = '0;
  end

  if (HAS_CONV) begin : g_cv
    conv_unit #(.HAS_STAGE(HAS_STAGE)) u_conv (
      .clk, .rst_n, .start (eng_start[ENG_CONV]), .req, .rsp (rsp[ENG_CONV]), .drives (drv[ENG_CONV]));
  end else begin : g_no_cv
    assign rsp[ENG_CONV] = '0;
    assign drv[ENG_CONV] = '0;
  end

  if (HAS_BNN) begin : g_bnn
    xnor_unit u_xnor (.clk, .rst_n, .start (eng_start[ENG_BNN]), .req, .rsp (rsp[ENG_BNN]), .drives (drv[ENG_BNN]));
  end else begin : g_no_bnn
    assign rsp[ENG_BNN] = '0;
    assign drv[ENG_BNN] = '0;
  end

  argmax_unit u_argmax (.clk, .rst_n, .start (eng_start[ENG_ARGMAX]), .req, .rsp (rsp[ENG_ARGMAX]), .drives (drv[ENG_ARGMAX]));

  // Combine the responses. `shared` is a constant: the fields of slot e that some other engine of
  // this bitstream drives too. Only those fields are masked while engine e is idle.
  eng_rsp_t gated [N_ENG];
  for (genvar e = 0; e < N_ENG; e++) begin : g_gate
    eng_rsp_t shared;
    always_comb begin
      shared = '0;
      for (int o = 0; o < N_ENG; o++) if (o != e) shared = shared | drv[o];
    end
    assign gated[e] = (rsp[e].busy | rsp[e].done) ? rsp[e] : (rsp[e] & ~shared);
  end
  always_comb begin
    eng = '0;
    for (int e = 0; e < N_ENG; e++) eng = eng | gated[e];
  end

  // ---------------- processing elements: the eight MAC16 blocks ----------------
  // Without HAS_DUAL a PE is a MAC16 that multiplies and accumulates by itself (mac_acc). The
  // parameter memory's output goes to all eight as the start value, and a PE takes it when it is
  // loaded.
  // With HAS_DUAL each MAC16 works as two 8x8 multipliers (mac_pair): lane L of image 1 on the
  // bottom half, lane L of image 2 on the top half, the same weight on both. The 16 accumulators
  // are logic cells, and the requantizer adds the start value.
  logic [PE_W*N_ACC-1:0] pe_acc;
  for (genvar L = 0; L < N_PE; L++) begin : g_pe
    if (HAS_DUAL) begin : g_pair
      mac_pair #(.ACC_W(ACC_W)) u_pair (
        .clk,
        .load   (eng.pe_load[L]),
        .en     (eng.pe_en[L]),
        .a_lo   (eng.pe_a[8*L +: 8]),
        .a_hi   (eng.pe_a2),
        .b      (eng.pe_b[8*L +: 8]),
        .acc_lo (pe_acc[PE_W*L +: PE_W]),
        .acc_hi (pe_acc[PE_W*(N_PE + L) +: PE_W])
      );
    end else begin : g_acc
      mac_acc u_acc (
        .clk,
        .load  (eng.pe_load[L]),
        .start (eng_p_rdata),
        .en    (eng.pe_en[L]),
        .a     (eng.pe_a[8*L +: 8]),
        .b     (eng.pe_b[8*L +: 8]),
        .acc   (pe_acc[PE_W*L +: PE_W])
      );
    end
  end

  // ---------------- requantizer: one output pipeline behind the PEs ----------------
  requant_unit #(.N(N_ACC), .ACC_W(PE_W), .ADD(HAS_DUAL)) u_rq (
    .clk, .rst_n,
    .in_v     (eng.rq_v),
    .in_lane  (eng.rq_lane),
    .pe_acc,
    .param    (eng_p_rdata),
    .shift    (eng.rq_shift),
    .relu     (eng.rq_relu),
    .wrap16   (eng.rq_wrap16),
    .out_v    (rq_out_v),
    .out_lane (rq_out_lane),
    .y        (rq_y),
    .acc      (rq_acc)
  );

  // ---------------- status light: held long enough to see ----------------
  // (only after boot: the power-up self test does not count)
  logic led_tick;                       // one clock in every 2^19, from the uptime counter below
  led_activity u_led (
    .clk, .rst_n,
    .tick  (led_tick),
    .busy  (boot_done & seq_busy),
    .done  (boot_done & seq_done),
    .state (led_state)
  );

  // ---------------- registers ----------------
  logic [31:0] c_uptime, c_rx, c_tx, c_runs, c_seq, c_issue, c_eng;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      c_uptime <= '0; c_rx <= '0; c_tx <= '0; c_runs <= '0; c_seq <= '0; c_issue <= '0; c_eng <= '0;
    end else begin
      c_uptime <= c_uptime + 1'b1;
      if (rx_strobe) c_rx    <= c_rx + 1'b1;
      if (tx_strobe) c_tx    <= c_tx + 1'b1;
      if (seq_done)  c_runs  <= c_runs + 1'b1;
      if (seq_busy)  c_seq   <= c_seq + 1'b1;
      if (eng.issue) c_issue <= c_issue + 1'b1;
      if (eng.busy)  c_eng   <= c_eng + 1'b1;
    end
  end
  assign led_tick = &c_uptime[18:0];

  reg_caps_t     r_caps;
  reg_status_t   r_status;
  reg_selftest_t r_selftest;
  always_comb begin
    r_caps          = '0;
    r_caps.matvec   = HAS_MATVEC;
    r_caps.conv     = HAS_CONV;
    r_caps.bnn      = HAS_BNN;
    r_caps.dual     = HAS_DUAL;
    r_caps.stage    = HAS_STAGE;
    r_caps.boot     = HAS_BOOT;
    r_caps.pes      = 4'(N_PE);
    r_caps.acc_bits = 6'(PE_W - 1);
    r_status         = '0;
    r_status.boot    = boot_status;
    r_status.led     = led_state;
    r_status.running = seq_busy;
    r_status.queued  = queued;
    r_status.error   = 8'(last_error);
    r_selftest        = '0;
    r_selftest.passed = 16'(boot_pass);
    r_selftest.total  = 16'(boot_total);
  end

  logic [31:0] reg_word [16];
  always_comb begin
    for (int k = 0; k < 16; k++) reg_word[k] = '0;
    reg_word[REG_ID]          = REG_ID_VALUE;
    reg_word[REG_VERSION]     = {16'd0, VERSION_MAJOR, VERSION_MINOR};
    reg_word[REG_CAPS]        = r_caps;
    reg_word[REG_STATUS]      = r_status;
    reg_word[REG_SELFTEST]    = r_selftest;
    reg_word[REG_RESULT]      = seq_result;
    reg_word[REG_CYCLES]      = seq_cycles;
    reg_word[REG_UPTIME]      = c_uptime;
    reg_word[REG_RUNS]        = c_runs;
    reg_word[REG_SEQ_BUSY]    = c_seq;
    reg_word[REG_ENG_BUSY]    = c_eng;
    reg_word[REG_ENG_ISSUE]   = c_issue;
    reg_word[REG_LINK_RX]     = c_rx;
    reg_word[REG_LINK_TX]     = c_tx;
    reg_word[REG_LINK_FRAMES] = {err_cnt, frame_cnt};
  end

  logic [7:0]   regs_rdata;
  reg_control_t control;
  regs_unit u_regs (
    .clk, .rst_n,
    .word   (reg_word),
    .req    (h_req && h_region == REGION_REGS),
    .we     (h_we),
    .offset (h_addr[6:0]),
    .wdata  (h_wdata),
    .rdata  (regs_rdata),
    .control
  );
  assign led_color = control.led_rgb;
  assign reboot    = control.reboot;

  // ---------------- memories ----------------
  // the staging bank a program reads: the flag of its RUN, taken when it starts
  logic stage_bank;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) stage_bank <= 1'b0;
    else if (run_start) stage_bank <= run_bank;

  mem_sys #(.HAS_BITS(HAS_BNN), .HAS_STAGE(HAS_STAGE)) u_mem (
    .clk, .rst_n,
    .host_req    (h_req),
    .host_we     (h_we),
    .host_region (h_region),
    .host_addr   (h_addr),
    .host_wdata  (h_wdata),
    .host_rdata  (mem_rdata),
    .regs_rdata,
    .eng_active     (eng.busy | seq_busy),
    .eng_w_row      (eng.w_row),
    .eng_w_re       (eng.w_re),
    .eng_w_rdata,
    .eng_a_id       (eng.a_id),
    .eng_stage_bank (stage_bank),
    .eng_a_addr     (eng.a_addr),
    .eng_a_rdata,
    .eng_a2_rdata,
    .eng_d_we       (eng.d_we),
    .eng_d_id       (eng.d_id),
    .eng_d_addr     (eng.d_addr),
    .eng_d_wdata    (eng.d_wdata),
    .eng_p_addr     (eng.p_addr),
    .eng_p_rdata,
    .eng_t_we       (eng.t_we),
    .eng_t_addr     (eng.t_addr),
    .eng_t_wdata    (eng.t_wdata),
    .eng_xr_sel     (eng.xr_sel),
    .eng_xr_addr    (eng.xr_addr),
    .eng_xr_rdata,
    .eng_xw_we      (eng.xw_we),
    .eng_xw_sel     (eng.xw_sel),
    .eng_xw_addr    (eng.xw_addr),
    .eng_xw_wdata   (eng.xw_wdata),
    .seq_active     (seq_busy),
    .seq_addr       (seq_p_addr),
    .seq_rdata      (seq_p_rdata)
  );
endmodule
