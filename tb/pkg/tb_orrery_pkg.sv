// Checks the generated interface package (rtl/pkg/orrery_pkg.sv):
//   - every operand struct covers the operand bytes, every register struct is 32 bits;
//   - an operand struct laid over instruction bytes picks out the fields the definition names;
//   - the CRC function gives the published check value for CRC-8 with polynomial 0x07;
//   - region_beyond agrees with a comparison against the region's size.
`timescale 1ns/1ps
module tb_orrery_pkg;
  import orrery_pkg::*;

  int errors = 0;
  task automatic check(input string what, input longint got, input longint expected);
    if (got !== expected) begin errors++; $error("%s: got %0d (0x%0h), expected %0d (0x%0h)", what, got, got, expected, expected); end
  endtask

  // operand bytes 1..11 of an instruction, byte 1 in bits [7:0]
  function automatic logic [OPERAND_BITS-1:0] operands(input byte unsigned ins [INSTR_BYTES]);
    logic [OPERAND_BITS-1:0] v;
    for (int k = OPERAND_FIRST; k <= OPERAND_LAST; k++) v[8*(k - OPERAND_FIRST) +: 8] = ins[k];
    return v;
  endfunction

  initial begin
    byte unsigned ins [INSTR_BYTES];
    op_matvec_t mv;
    op_argmax_t am;
    op_bnn_t    bn;
    op_conv_t   cv;
    reg_caps_t  caps;
    logic [7:0] crc;
    string      s;

    check("bits of op_matvec_t", $bits(op_matvec_t), OPERAND_BITS);
    check("bits of op_argmax_t", $bits(op_argmax_t), OPERAND_BITS);
    check("bits of op_bnn_t",    $bits(op_bnn_t),    OPERAND_BITS);
    check("bits of op_conv_t",   $bits(op_conv_t),   OPERAND_BITS);
    check("bits of reg_caps_t",        $bits(reg_caps_t),        32);
    check("bits of reg_status_t",      $bits(reg_status_t),      32);
    check("bits of reg_version_t",     $bits(reg_version_t),     32);
    check("bits of reg_selftest_t",    $bits(reg_selftest_t),    32);
    check("bits of reg_link_frames_t", $bits(reg_link_frames_t), 32);
    check("bits of reg_control_t",     $bits(reg_control_t),     32);

    // MATVEC: relu + flip, A -> B, shift 11, n_in 784 (0x0310), w_row 6272 (0x1880), 8 groups, param_base 300 (0x012C)
    ins = '{8'h01, 8'b0000_1001, 8'd1, 8'd2, 8'd11, 8'h10, 8'h03, 8'h80, 8'h18, 8'd8, 8'h2C, 8'h01, 8'h00, 8'h00, 8'h00, 8'h00};
    mv = op_matvec_t'(operands(ins));
    check("matvec.relu",       mv.relu,       1);
    check("matvec.dual",       mv.dual,       0);
    check("matvec.acc16",      mv.acc16,      0);
    check("matvec.flip",       mv.flip,       1);
    check("matvec.src",        mv.src,        1);
    check("matvec.dst",        mv.dst,        2);
    check("matvec.shift",      mv.shift,      11);
    check("matvec.n_in",       mv.n_in,       784);
    check("matvec.w_row",      mv.w_row,      6272);
    check("matvec.n_groups",   mv.n_groups,   8);
    check("matvec.param_base", mv.param_base, 300);

    // ARGMAX over 10 values of buffer A
    ins = '{8'h02, 8'd0, 8'd1, 8'd0, 8'd0, 8'd10, 8'd0, 8'd0, 8'd0, 8'd0, 8'd0, 8'd0, 8'd0, 8'd0, 8'd0, 8'd0};
    am = op_argmax_t'(operands(ins));
    check("argmax.src",    am.src,    1);
    check("argmax.length", am.length, 10);

    // BNN output layer: X1 -> (unused), 4 rows, 10 neurons, w_row 11520 (0x2D00), param_base 384 (0x0180)
    ins = '{8'h03, 8'b0000_0001, 8'd1, 8'd0, 8'd4, 8'd10, 8'd0, 8'h00, 8'h2D, 8'd0, 8'h80, 8'h01, 8'd0, 8'd0, 8'd0, 8'd0};
    bn = op_bnn_t'(operands(ins));
    check("bnn.out_layer",  bn.out_layer,  1);
    check("bnn.src",        bn.src,        1);
    check("bnn.rows",       bn.rows,       4);
    check("bnn.n_out",      bn.n_out,      10);
    check("bnn.w_row",      bn.w_row,      11520);
    check("bnn.param_base", bn.param_base, 384);

    // CONV with ReLU and pooling, A -> B, shift 9, 28 x 28, w_row 0, param_base 0
    ins = '{8'h04, 8'b0000_0011, 8'd1, 8'd2, 8'd9, 8'd28, 8'd28, 8'd0, 8'd0, 8'd0, 8'd0, 8'd0, 8'd0, 8'd0, 8'd0, 8'd0};
    cv = op_conv_t'(operands(ins));
    check("conv.relu",  cv.relu,  1);
    check("conv.pool",  cv.pool,  1);
    check("conv.shift", cv.shift, 9);
    check("conv.in_w",  cv.in_w,  28);
    check("conv.in_h",  cv.in_h,  28);

    // register struct: a field lands on the bits the definition names
    caps = '0; caps.dual = 1'b1; caps.pes = 4'd8; caps.acc_bits = 6'd31;
    check("caps word", 32'(caps), (32'd1 << 4) | (32'd8 << 8) | (32'd31 << 16));

    // CRC-8, polynomial 0x07: the check value for the ASCII string "123456789" is 0xF4
    s = "123456789";
    crc = LINK_CRC_INIT;
    for (int i = 0; i < s.len(); i++) crc = crc8_next(crc, 8'(s[i]));
    check("crc8 check value", crc, 8'hF4);

    // region_beyond(region, last) is "last >= size", for every region id and offsets on both
    // sides of each power of two
    for (int r = 0; r < 16; r++) begin
      automatic int size = region_size(4'(r));
      for (int k = 0; k <= REGION_SHIFT; k++) begin
        for (int d = -1; d <= 1; d++) begin
          automatic int last = (1 << k) + d;
          automatic bit want = (size == 0) || (last >= size);
          if (region_beyond(4'(r), (REGION_SHIFT + 1)'(last)) !== want) begin
            errors++; $error("region_beyond(%0d, %0d) is %0b, the region has %0d bytes", r, last, !want, size);
          end
        end
      end
      for (int n = 0; n < 200; n++) begin
        automatic int last = $urandom_range(0, (2 << REGION_SHIFT) - 1);
        automatic bit want = (size == 0) || (last >= size);
        if (region_beyond(4'(r), (REGION_SHIFT + 1)'(last)) !== want) begin
          errors++; $error("region_beyond(%0d, %0d) is %0b, the region has %0d bytes", r, last, !want, size);
        end
      end
    end

    check("REG_ID_VALUE spells ORRY", REG_ID_VALUE, {8'h59, 8'h52, 8'h52, 8'h4F});
    check("FLASH_MAGIC spells ORRM",  FLASH_MAGIC,  {8'h4D, 8'h52, 8'h52, 8'h4F});

    if (errors == 0) $display("TB_ORRERY_PKG PASS");
    else             $display("TB_ORRERY_PKG FAIL (%0d errors)", errors);
    $finish;
  end
endmodule
