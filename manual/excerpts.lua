-- The code excerpts of the manual. tools/excerpt.lua pulls each one out of its source file and
-- writes manual/generated/x-<name>.tex; a chapter includes it with \excerpt{<name>}.
--
--   name   how the chapters refer to the excerpt
--   file   the source file, relative to the repository
--   from   text of the first line
--   to     text of the last line (the first line at or after `from` that contains it)
--   after  optional: this many more lines after the `to` line
--
-- An excerpt is found by its text. If a source file changes so that an excerpt's first or last
-- line is gone, the manual's build stops and names the excerpt.
return {
  -- anatomy
  { name = 'eng-req', file = 'rtl/npu/eng_pkg.sv', from = '// ---------------- platform to engine ----------------', to = '} eng_req_t;' },
  { name = 'eng-rsp', file = 'rtl/npu/eng_pkg.sv', from = '// ---------------- engine to platform ----------------', to = '} eng_rsp_t;' },
  { name = 'core-combine', file = 'rtl/npu/npu_core.sv', from = 'eng_rsp_t gated [N_ENG];', to = 'eng = eng | gated[e];', after = 1 },
  { name = 'spec-argmax', file = 'spec/orrery.lua', from = "{ name = 'ARGMAX', opcode = 0x02", to = '} },' },
  { name = 'pkg-op-matvec', file = 'rtl/pkg/orrery_pkg.sv', from = 'typedef struct packed {   // MATVEC operands', to = '} op_matvec_t;' },
  { name = 'matvec-operands', file = 'rtl/npu/matvec_unit.sv', from = 'op_matvec_t op;', to = "wire [8:0]  param_base = op.param_base[8:0];" },
  { name = 'mlp-layers', file = 'sw/lua/quantize_mlp.lua', from = 'local A, B, STAGE = 1, 2, 3', to = 'local function argmax(buf)' },
  -- patterns
  { name = 'pat-caps', file = 'rtl/npu/npu_core.sv', from = 'reg_caps_t     r_caps;', to = "r_caps.acc_bits = 6'(PE_W - 1);" },
  { name = 'pat-pipeline', file = 'rtl/npu/xnor_unit.sv', from = '// ---- E1: data valid -> XNOR ----', to = "pc4 <= 7'(p3[0])" },
  { name = 'pat-readsel', file = 'rtl/mem/mem_sys.sv', from = 'logic [1:0] eng_sel;', to = 'assign eng_a2_rdata' },
  { name = 'pat-strobe', file = 'rtl/npu/seq_unit.sv', from = "done      <= 1'b0;", to = 'st       <= Q_FETCH;', after = 1 },
  { name = 'pat-generate', file = 'rtl/npu/npu_core.sv', from = 'if (HAS_CONV) begin : g_cv', to = "assign drv[ENG_CONV] = '0;", after = 1 },
  { name = 'pat-primitive', file = 'rtl/mem/wmem.sv', from = 'for (genvar k = 0; k < 4; k++) begin : g_blk', to = '.DO       (rdata[16*k +: 16])', after = 2 },
  { name = 'pat-simcheck', file = 'rtl/mem/ram_dp.sv', from = '// synthesis translate_off', to = '// synthesis translate_on' },
  { name = 'pat-xread', file = 'rtl/mem/ram_dp.sv', from = 'assign rdata = q[W-1:0]', to = 'assign rdata = q[W-1:0]', after = 4 },
  { name = 'pat-reset', file = 'rtl/npu/conv_unit.sv', from = '// The tags are control: they become', to = 'for (int L = 1; L < 8; L++) sx[L] <= sx[L-1];', after = 1 },
  { name = 'pat-attribute', file = 'rtl/npu/xnor_unit.sv', from = "// The threshold's four stages are a plain delay line.", to = '(* syn_srlstyle = "registers" *)' },
  { name = 'pat-early', file = 'rtl/npu/matvec_unit.sv', from = '// Refused (eng_pkg, rule 5). In dual mode', to = 'always_ff @(posedge clk) illegal_q <= illegal;' },
  { name = 'pat-function', file = 'rtl/npu/xnor_unit.sv', from = 'function automatic logic [4:0] popcount16', to = 'endfunction' },
  { name = 'pat-synplify', file = 'rtl/lutnet/lutnet_core.sv', from = 'typedef struct packed { logic [6:0] v; logic [3:0] i; } cand_t;', to = 'digit <= final_w.i;', after = 1 },
  { name = 'pat-tristate', file = 'rtl/npu/npu_top.sv', from = "assign sck  = b_active ? b_sck  : 1'bz;", to = "assign miso = (!b_active && miso_oe) ? miso_d : 1'bz;" },
  { name = 'pat-por', file = 'rtl/npu/npu_top.sv', from = "logic [3:0] por_cnt = 4'd0;", to = 'wire rst_n = por_cnt[3];' },
  -- link
  { name = 'link-sync', file = 'rtl/link/spi_phy.sv', from = '// 2-FF synchronisers', to = 'wire mosi_b   = mosi_s[1];' },
  { name = 'link-hunt', file = 'rtl/link/spi_phy.sv', from = 'wire [15:0] hist_n   = {hist[14:0], mosi_b};', to = "wire        boundary = match || (bitcnt == 3'd7);" },
  { name = 'link-crc', file = 'rtl/pkg/orrery_pkg.sv', from = 'function automatic logic [7:0] crc8_next', to = 'endfunction' },
  { name = 'link-beyond', file = 'rtl/pkg/orrery_pkg.sv', from = 'function automatic logic region_beyond', to = 'endfunction' },
  { name = 'link-access', file = 'rtl/link/link_framer.sv', from = 'access_err = ERR_NONE;', to = 'access_err = ERR_BUSY;' },
  { name = 'link-host-frame', file = 'host/orrery/link.lua', from = '-- One frame followed by `filler` zero bytes.', to = 'return SYNC .. body', after = 1 },
  -- memories
  { name = 'mem-shape', file = 'rtl/mem/ram_dp.sv', from = 'localparam int DW    =', to = 'localparam int RB    =' },
  { name = 'mem-fifo', file = 'rtl/link/fifo_sync.sv', from = 'wire do_push = push && !full;', to = '.rdata (q[b])', after = 2 },
  { name = 'mem-stage', file = 'rtl/mem/mem_sys.sv', from = 'logic [7:0] s_q [2];', to = 'assign s_rdata = s_q[eng_stage_bank];' },
  { name = 'mem-act', file = 'rtl/mem/mem_sys.sv', from = 'ram_sp #(.W(8), .DEPTH(2048)) u_act_a (', to = '.rdata (a_rdata));' },
  { name = 'mem-regs', file = 'rtl/link/regs_unit.sv', from = 'end else if (req) begin', to = 'assign rdata = copy[8*lane +: 8];' },
  { name = 'mem-sp', file = 'rtl/mem/ram_sp.sv', from = 'ram_dp #(.W(W), .DEPTH(DEPTH)) u_ram (', to = ');' },
  -- sequencer and boot loader
  { name = 'seq-decode', file = 'rtl/npu/seq_unit.sv', from = 'Q_DECODE: begin', to = 'default: st <= Q_IDLE;' },
  { name = 'boot-usable', file = 'rtl/npu/boot_unit.sv', from = '// header fields: byte k of the header', to = 'wire        usable  =' },
  { name = 'boot-run', file = 'rtl/npu/boot_unit.sv', from = 'B_RUN: if (run_done) begin', to = "st     <= (t_left == 12'd1) ? B_END : B_IMG;", after = 1 },
  { name = 'core-hostmux', file = 'rtl/npu/npu_core.sv', from = 'host port belongs to the boot loader until boot is done', to = 'wire [7:0]  h_wdata  = boot_done ? mem_wdata       : bt_wdata;' },
  -- processing elements and requantizer
  { name = 'pe-acc', file = 'rtl/npu/mac_acc.sv', from = 'logic load_q, pv1, pv2;', to = 'wire hold = ~(pv2 | load_q);' },
  { name = 'pe-pair', file = 'rtl/npu/mac_pair.sv', from = 'wire signed [15:0] p_lo = o[15:0];', to = "else if (pv) acc_hi <= acc_hi + ACC_W'(p_hi);", after = 1 },
  { name = 'pe-rule', file = 'rtl/npu/eng_pkg.sv', from = '//   6. A PE computes one sum at a time', to = '//      requantizer adds the start value afterwards (mac_pair). The engine sees no difference.' },
  { name = 'rq-sum', file = 'rtl/npu/requant_unit.sv', from = '// the sum with its start value, ready in clock k+1', to = 'assign t = pe_acc[ACC_W*sel +: ACC_W];', after = 1 },
  { name = 'rq-sat', file = 'rtl/npu/requant_unit.sv', from = 'if      (sh_q > Y_MAX) yc = 8\'sd127;', to = "if (relu_r && yc < 0) yc = 8'sd0;" },
  { name = 'rq-pipe', file = 'rtl/npu/requant_unit.sv', from = 'shift_r <= shift; relu_r <= relu; wrap_r <= wrap16;', to = 't_out <= t_d;' },
  -- the engines
  { name = 'mv-pipe', file = 'rtl/npu/matvec_unit.sv', from = 'v1 <= issuing;', to = "aq2 <= dual_q ? req.a2_rdata : 8'd0;", after = 1 },
  { name = 'mv-states', file = 'rtl/npu/matvec_unit.sv', from = 'M_LOAD: begin', to = 'M_FLUSH: if (wr_last) begin', after = 4 },
  { name = 'mv-port', file = 'rtl/npu/matvec_unit.sv', from = '// weights and activations', to = 'r.t_wdata   = req.rq_acc;' },
  { name = 'cv-walker', file = 'rtl/npu/conv_unit.sv', from = 'C_RUN: begin', to = "ap <= ap + ((t == 4'd2 || t == 4'd5) ? 11'(ow_q) : 11'd1);", after = 2 },
  { name = 'cv-chain', file = 'rtl/npu/conv_unit.sv', from = 'for (genvar L = 0; L < 8; L++) begin : g_pe', to = 'assign pe_b[8*L +: 8] = wq[L];', after = 1 },
  { name = 'cv-handoff', file = 'rtl/npu/conv_unit.sv', from = 'rq_v = 1\'b0; rq_lane = \'0;', to = 'if (stg[L].s) begin rq_lane = 3\'(L); rq_v = stg[L].p; end' },
  { name = 'cv-pool', file = 'rtl/npu/conv_unit.sv', from = 'assign pool_m = q4_first ? q4_y', to = '.rdata (pr_rdata)', after = 1 },
  { name = 'xn-score', file = 'rtl/npu/xnor_unit.sv', from = 'wire [15:0]         total    =', to = 'wire                hbit     =' },
  { name = 'xn-final', file = 'rtl/npu/xnor_unit.sv', from = '// ---- E4: accumulate;', to = 'if (n5 == 10\'d0 || score > best) begin best <= score; best_idx <= n5; end' },
  { name = 'ln-shift', file = 'rtl/lutnet/lutnet_core.sv', from = 'logic [IN_BITS-1:0] xin;', to = 'xin <= {mem_wdata, xin[IN_BITS-1:8]};' },
  { name = 'ln-neurons', file = 'model/lutnet_local/lutnet_gen.sv', from = 'localparam logic [15:0] T1_0 =', to = 'localparam logic [15:0] T1_2 =' },
  { name = 'ln-pc', file = 'model/lutnet_local/lutnet_gen.sv', from = 'function automatic logic [6:0] pc64', to = 'endfunction' },
  -- physical design
  { name = 'flow-tcl', file = 'scripts/build.tcl', from = 'prj_create -name $name', to = 'prj_run_bitstream' },
  { name = 'flow-clock', file = 'constraints/npu_upduino3.pdc', from = '# Clock: HSOSC, 24 MHz nominal.', to = 'create_clock -name {clk24}' },
  -- verification
  { name = 'sim-ref', file = 'tb/eng/tb_eng_matvec.sv', from = 'longint sum = b.P[param_base + 8*g + L];', to = 'exp_y[img][8*g + L] = b.requant(sum, shift, relu);' },
  { name = 'sim-clocks', file = 'tb/eng/tb_eng_matvec.sv', from = 'want_clocks = n_groups *', to = 'if (clocks != want_clocks)' },
  { name = 'sim-assert', file = 'tb/common/eng_checks.sv', from = '// rule 3: an idle engine asserts no strobe', to = 'else $error("%m: engine drives a field that is missing from its drives declaration");' },
  { name = 'sim-lost', file = 'tb/common/eng_checks.sv', from = '// rule 6: no operand is given to a PE in the clock before a load.', to = 'else $error("%m: a product was dropped by a load' , after = 1 },
  { name = 'sim-bind', file = 'tb/common/eng_checks.sv', from = 'module eng_checks;', to = 'endmodule' },
  { name = 'post-watch', file = 'tb/post/post_checks.sv', from = 'a_no_row_conflict: assert property (@(posedge RCLK)', to = 'else $error("%m: a row is read and written in the same clock' },
}
