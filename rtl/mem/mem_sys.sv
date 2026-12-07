// The memories of the NPU, with two ports each: the host port (the link, or the boot loader
// before it hands over) and the engine port.
//
// Host side: one byte per request, addressed by region and offset (docs/spec/reference.md):
//
//   WEIGHTS  128 KB in the four SPRAMs: row = offset / 8, lane = offset % 8
//   ACT_A    activation buffer A, 2,048 bytes
//   ACT_B    activation buffer B, 2,048 bytes
//   STAGE    input staging, two banks of 1,024 bytes (HAS_STAGE). Write-only for the host. It has
//            its own write port, so the host can fill one bank while a program reads the other.
//   PARAMS   512 words of 32 bits: start values, thresholds
//   TRACE    256 words of 32 bits, written by the engines; read-only for the host
//   PROGRAM  32 instructions of 16 bytes, read by the sequencer
//   BITS     bit buffers, 2 x 16 rows of 64 bits (HAS_BITS). The host writes whole rows, bytes 0
//            to 7 in order: bytes 0 to 6 are held back and the row is stored with byte 7.
//   REGS     the registers. Their read data comes in from regs_unit and is passed through here.
//
// A host read returns its byte two clocks after host_req.
//
// Engine side: used while eng_active. A read returns its data one clock after the address, and a
// write happens at the clock edge. An activation buffer has one address per clock; a write uses
// it, and the buffer's read data keeps its value in that clock (ram_sp). The link refuses host
// accesses to these memories while a program runs, and host_wr is gated with eng_active as well.
module mem_sys
  import orrery_pkg::*;
#(
  parameter bit HAS_BITS  = 1'b1,      // bit buffers exist only with the BNN engine (8 EBR)
  parameter bit HAS_STAGE = 1'b0       // input staging (4 EBR)
) (
  input  logic        clk,
  input  logic        rst_n,
  // host
  input  logic        host_req,
  input  logic        host_we,
  input  logic [3:0]  host_region,
  input  logic [16:0] host_addr,
  input  logic [7:0]  host_wdata,
  output logic [7:0]  host_rdata,
  input  logic [7:0]  regs_rdata,      // from regs_unit, already timed like a memory read
  // engines
  input  logic        eng_active,
  input  logic [13:0] eng_w_row,
  input  logic        eng_w_re,
  output logic [63:0] eng_w_rdata,
  input  logic [1:0]  eng_a_id,        // source buffer: 1 = A, 2 = B, 3 = input staging
  input  logic        eng_stage_bank,  // the staging bank that buffer id 3 reads
  input  logic [10:0] eng_a_addr,
  output logic [7:0]  eng_a_rdata,
  output logic [7:0]  eng_a2_rdata,    // buffer B at the same address (second image in dual mode)
  input  logic        eng_d_we,        // write to buffer A or B
  input  logic [1:0]  eng_d_id,
  input  logic [10:0] eng_d_addr,
  input  logic [7:0]  eng_d_wdata,
  input  logic [8:0]  eng_p_addr,      // parameter index
  output logic [31:0] eng_p_rdata,
  input  logic        eng_t_we,        // trace write
  input  logic [7:0]  eng_t_addr,
  input  logic [31:0] eng_t_wdata,
  input  logic        eng_xr_sel,      // bit buffers
  input  logic [3:0]  eng_xr_addr,
  output logic [63:0] eng_xr_rdata,
  input  logic        eng_xw_we,
  input  logic        eng_xw_sel,
  input  logic [3:0]  eng_xw_addr,
  input  logic [63:0] eng_xw_wdata,
  // sequencer: program bytes
  input  logic        seq_active,
  input  logic [8:0]  seq_addr,
  output logic [7:0]  seq_rdata
);
  wire host_wr = !eng_active && host_req && host_we;
  function automatic logic at(input region_e r); return host_region == r; endfunction

  // ---------------- weights ----------------
  logic [7:0]  be;
  logic [63:0] w_rdata;
  wire         w_sel = host_req && at(REGION_WEIGHTS);
  always_comb begin
    be = '0;
    if (!eng_active && w_sel && host_we) be[host_addr[2:0]] = 1'b1;
  end
  wmem u_wmem (
    .clk,
    .row   (eng_active ? eng_w_row : host_addr[16:3]),
    .re    (eng_active ? eng_w_re  : (w_sel && !host_we)),
    .be,
    .wdata ({8{host_wdata}}),
    .rdata (w_rdata)
  );
  assign eng_w_rdata = w_rdata;

  // ---------------- activation buffers ----------------
  logic [7:0] a_rdata, b_rdata;
  wire eng_wr_a = eng_d_we && (eng_d_id == 2'd1);
  wire eng_wr_b = eng_d_we && (eng_d_id == 2'd2);

  ram_sp #(.W(8), .DEPTH(2048)) u_act_a (
    .clk,
    .we    ((host_wr && at(REGION_ACT_A)) || (eng_active && eng_wr_a)),
    .addr  (eng_active ? (eng_wr_a ? eng_d_addr : eng_a_addr) : host_addr[10:0]),
    .wdata (eng_active ? eng_d_wdata : host_wdata),
    .rdata (a_rdata));

  ram_sp #(.W(8), .DEPTH(2048)) u_act_b (
    .clk,
    .we    ((host_wr && at(REGION_ACT_B)) || (eng_active && eng_wr_b)),
    .addr  (eng_active ? (eng_wr_b ? eng_d_addr : eng_a_addr) : host_addr[10:0]),
    .wdata (eng_active ? eng_d_wdata : host_wdata),
    .rdata (b_rdata));

  // Input staging: the only memory the host may write while a program runs. It has two banks of
  // 1,024 bytes. A program reads the bank named in its RUN command, and the host writes the next
  // image into the other one, in the same clocks.
  //
  // Each bank has its own block RAMs. In shared block RAMs a write to one bank and a read of the
  // other could meet in one row, and that read would have no defined value (ram_dp, rule 1).
  // A host that writes into the bank in use can still cause this, and then the program reads
  // wrong input bytes.
  logic [7:0] s_rdata;
  if (HAS_STAGE) begin : g_stage
    logic [7:0] s_q [2];
    for (genvar b = 0; b < 2; b++) begin : g_bank
      ram_dp #(.W(8), .DEPTH(1024)) u_stage (
        .clk,
        .we    (host_req && host_we && at(REGION_STAGE) && host_addr[10] == 1'(b)),
        .waddr (host_addr[9:0]),
        .wdata (host_wdata),
        .re    (eng_active && eng_a_id == 2'd3 && eng_stage_bank == 1'(b)),
        .raddr (eng_a_addr[9:0]),
        .rdata (s_q[b]));
    end
    assign s_rdata = s_q[eng_stage_bank];
  end else begin : g_no_stage
    assign s_rdata = '0;
  end

  logic [1:0] eng_sel;
  always_ff @(posedge clk) eng_sel <= eng_a_id;
  assign eng_a_rdata  = (eng_sel == 2'd2) ? b_rdata : (HAS_STAGE && eng_sel == 2'd3) ? s_rdata : a_rdata;
  assign eng_a2_rdata = b_rdata;       // both buffers see eng_a_addr while an engine reads

  // ---------------- parameters (512 words of 32 bits; the host writes single bytes, so 4 byte lanes: 4 EBR) ----------------
  logic [31:0] p_rdata;
  for (genvar k = 0; k < 4; k++) begin : g_params
    ram_sp #(.W(8), .DEPTH(512)) u_lane (
      .clk,
      .we    (host_wr && at(REGION_PARAMS) && host_addr[1:0] == 2'(k)),
      .addr  (eng_active ? eng_p_addr : host_addr[10:2]),
      .wdata (host_wdata),
      .rdata (p_rdata[8*k +: 8]));
  end
  assign eng_p_rdata = p_rdata;

  // ---------------- trace (256 words of 32 bits, written whole: 2 EBR) ----------------
  logic [31:0] t_rdata;
  ram_sp #(.W(32), .DEPTH(256)) u_trace (
    .clk,
    .we    (eng_active && eng_t_we),
    .addr  (eng_t_we ? eng_t_addr : host_addr[9:2]),
    .wdata (eng_t_wdata),
    .rdata (t_rdata));

  // ---------------- program ----------------
  logic [7:0] prog_rdata;
  ram_sp #(.W(8), .DEPTH(512)) u_prog (
    .clk,
    .we    (!seq_active && host_req && host_we && at(REGION_PROGRAM)),
    .addr  (seq_active ? seq_addr : host_addr[8:0]),
    .wdata (host_wdata),
    .rdata (prog_rdata));
  assign seq_rdata = prog_rdata;

  // ---------------- bit buffers (2 x 16 rows of 64 bits) ----------------
  logic [63:0] x_rd [2];
  logic [55:0] xstage;                                  // host bytes 0 to 6 of the row being written
  wire  host_x  = host_wr && at(REGION_BITS);
  wire  host_xc = host_x && host_addr[2:0] == 3'd7;     // the row is stored with byte 7
  always_ff @(posedge clk) if (host_x && host_addr[2:0] != 3'd7) xstage[8*host_addr[2:0] +: 8] <= host_wdata;
  wire [63:0] xrow_host = {host_wdata, xstage};

  for (genvar k = 0; k < 2; k++) begin : g_x
    if (HAS_BITS) begin : g_mem
      wire eng_w = eng_xw_we && eng_xw_sel == 1'(k);
      ram_sp #(.W(64), .DEPTH(16)) u_x (
        .clk,
        .we    (eng_w || (host_xc && host_addr[7] == 1'(k))),
        .addr  (eng_w ? eng_xw_addr : (eng_active ? eng_xr_addr : host_addr[6:3])),
        .wdata (eng_w ? eng_xw_wdata : xrow_host),
        .rdata (x_rd[k]));
    end else begin : g_none
      assign x_rd[k] = '0;
    end
  end
  logic xr_sel_q;
  always_ff @(posedge clk) xr_sel_q <= eng_xr_sel;
  assign eng_xr_rdata = xr_sel_q ? x_rd[1] : x_rd[0];

  // ---------------- host read data ----------------
  // The region and the byte position inside a word are kept from the last read request.
  //
  // Only a read moves this multiplexer, and it starts at the registers. host_rdata therefore
  // never shows the output of a memory that has not been read yet. That output is undefined
  // (the SPRAM model gives X until its first read). The link uses host_rdata only after a read,
  // but in a simulation of the routed netlist an X on an unused input can still spread through
  // the gates behind it, and this keeps it out.
  logic [3:0] sel_region;
  logic [2:0] sel_lane;
  logic       sel_xb;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      sel_region <= REGION_REGS;
      sel_lane   <= '0;
      sel_xb     <= 1'b0;
    end else if (host_req && !host_we) begin
      sel_region <= host_region;
      sel_lane   <= host_addr[2:0];
      sel_xb     <= host_addr[7];
    end
  end

  always_comb begin
    unique case (sel_region)
      REGION_WEIGHTS: host_rdata = w_rdata[8*sel_lane +: 8];
      REGION_ACT_A:   host_rdata = a_rdata;
      REGION_ACT_B:   host_rdata = b_rdata;
      REGION_PARAMS:  host_rdata = p_rdata[8*sel_lane[1:0] +: 8];
      REGION_TRACE:   host_rdata = t_rdata[8*sel_lane[1:0] +: 8];
      REGION_PROGRAM: host_rdata = prog_rdata;
      REGION_BITS:    host_rdata = sel_xb ? x_rd[1][8*sel_lane +: 8] : x_rd[0][8*sel_lane +: 8];
      default:        host_rdata = regs_rdata;
    endcase
  end
endmodule
