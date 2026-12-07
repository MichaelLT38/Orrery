// The link of a Fomu design through USB, at the level of the sources: a USB host model (from the
// usb_cdc project, MIT licence) enumerates the device as a PC does and then carries frames of the
// Orrery protocol as bulk data. Every reply is compared byte for byte, checksum included.
//
// Design: fomu_bnn_top. Tests after enumeration:
//   ECHO of ten bytes; READ of the register ID; WRITE of 16 bytes to buffer A and READ of them;
//   a program of ARGMAX and HALT, started by RUN, whose reply comes when the program ends; two
//   READs of 100 bytes in one transfer, the second following the first without a gap; three
//   READs of 200 bytes in one transfer, whose 612 reply bytes do not fit the reply queue of 512.
`timescale 1 ns/10 ps
// The host model takes the bit time as a whole number of nanoseconds (its tasks have `time`
// arguments), so the bit lasts 83 ns, and the device's clock is a quarter of that: the core
// samples each bit four times. Written as 1000/12 and 1000/48, both are integer divisions, 83 and
// 20 ns, and the device ran 3.7 % fast against the host. USB allows 0.25 %. A packet whose
// bit stuffing leaves seven bit times without a transition then lost a sample, and the device
// dropped it for a CRC error.
`define BIT_TIME 83
`define CLK_PER (83.0/4)
module tb_fomu;
  import orrery_pkg::*;
`define USB_CDC_INST tb_fomu.u_dut.u_top.u_usb.u_cdc

  localparam MAX_BITS = 128;
  localparam MAX_BYTES = 128;
  localparam MAX_STRING = 128;
  reg  dp_force, dn_force, power_on;
  reg  [8*MAX_STRING-1:0] test;
  wire dp_sense, dn_sense;
  integer errors, warnings;
  localparam IN_BULK_MAXPACKETSIZE = 'd8;
  localparam OUT_BULK_MAXPACKETSIZE = 'd8;
  localparam VENDORID = 16'h1209;
  localparam PRODUCTID = 16'h0001;

`include "usb_test_1ch.v"

  // ---------------- the device ----------------
  reg clk = 1'b0;
  always @(clk or power_on) if (power_on | clk) #(`CLK_PER/2) clk <= ~clk;

  wire usb_p, usb_n, usb_pu;
  fomu_bnn_top u_dut (.clki (clk), .usb_dp (usb_p), .usb_dn (usb_n), .usb_dp_pu (usb_pu), .rgb0 (), .rgb1 (), .rgb2 ());

  // power off and on: the power-on reset counters start again, as they would on the chip
  always @(negedge power_on) begin force u_dut.u_top.u_usb.por48 = 4'd0; force u_dut.u_top.u_usb.por24 = 4'd0; end
  always @(posedge power_on) begin release u_dut.u_top.u_usb.por48; release u_dut.u_top.u_usb.por24; end

  assign usb_p = dp_force;
  assign usb_n = dn_force;
  assign (pull1, highz0) usb_p = usb_pu;              // the 1.5 kOhm pull-up of the device
  assign (highz1, weak0) usb_p = 1'b0;                // the 15 kOhm pull-downs of the host
  assign (highz1, weak0) usb_n = 1'b0;
  assign dp_sense = usb_p;
  assign dn_sense = usb_n;

  // ---------------- frames of the Orrery protocol ----------------
  typedef byte unsigned bytes_t[$];
  function automatic logic [7:0] crc_of(input bytes_t b);           // over cmd, len and the payload
    logic [7:0] c = LINK_CRC_INIT;
    foreach (b[i]) c = crc8_next(c, b[i]);
    return c;
  endfunction
  function automatic bytes_t frame(input byte unsigned cmd, input bytes_t payload);
    bytes_t body = '{cmd, 8'(payload.size())};
    foreach (payload[i]) body.push_back(payload[i]);
    frame = '{LINK_SYNC[15:8], LINK_SYNC[7:0]};
    foreach (body[i]) frame.push_back(body[i]);
    frame.push_back(crc_of(body));
  endfunction
  function automatic bytes_t reply(input byte unsigned cmd, input bytes_t data);
    bytes_t body = '{cmd, 8'(data.size())};
    foreach (data[i]) body.push_back(data[i]);
    reply = '{LINK_MARKER};
    foreach (body[i]) reply.push_back(body[i]);
    reply.push_back(crc_of(body));
  endfunction
  // the host model takes a byte string as a vector whose last byte is the least significant
  function automatic logic [8*MAX_BYTES-1:0] packed_of(input bytes_t b);
    packed_of = '0;
    foreach (b[i]) packed_of = (packed_of << 8) | b[i];
  endfunction
  function automatic bytes_t addr3(input int unsigned region, input int unsigned offset);
    int unsigned a = (region << REGION_SHIFT) | offset;
    return '{8'(a), 8'(a >> 8), 8'(a >> 16)};
  endfunction

  reg [6:0]  address;
  reg [15:0] datain_toggle, dataout_toggle;
  localparam time TIMEOUT = 2000000/83*`BIT_TIME;    // about 2 ms of NAKs before a test gives up

  task automatic send(input bytes_t b);
    test_data_out(address, ENDP_BULK, packed_of(b), b.size(), PID_ACK, OUT_BULK_MAXPACKETSIZE, TIMEOUT, 0, dataout_toggle);
  endtask
  task automatic fail(input string why);
    $display("TB_FOMU FAIL in \"%0s\": %0s", test, why);
    $finish;
  endtask

  bytes_t early;                    // reply bytes taken in by send_reading, before expect_bytes
  // One IN transaction: the bytes of a data packet are added to `early`.
  task automatic take_in();
    reg [3:0] pid; reg [6:0] a; reg [3:0] e; reg [10:0] fr; reg [8*MAX_BYTES-1:0] d; integer nb;
    token_tx(PID_IN, address, ENDP_BULK, 8, `BIT_TIME);
    packet_rx(pid, a, e, fr, d, nb, `BIT_TIME, 6);
    #(1*`BIT_TIME);
    if (pid == PID_DATA0 || pid == PID_DATA1) begin
      if (pid !== (datain_toggle[ENDP_BULK] ? PID_DATA1 : PID_DATA0)) fail("DATA0/DATA1 out of step");
      for (int k = 0; k < nb; k++) early.push_back(d[8*(MAX_BYTES-1-k) +: 8]);
      handshake_tx(PID_ACK, 8, `BIT_TIME);
      datain_toggle[ENDP_BULK] = ~datain_toggle[ENDP_BULK];
    end else if (pid !== PID_NAK) fail($sformatf("the device answered IN with PID %h", pid));
  endtask
  // Sends as a PC does: a PC's serial driver keeps reading while a write waits. The host model
  // cannot do two transactions at once, so after each refused (NAK) packet it reads once.
  task automatic send_reading(input bytes_t b);
    reg [3:0] pid;
    int i, n;
    time t0;
    i = 0; t0 = $time;
    while (i < b.size()) begin
      n = (b.size() - i < OUT_BULK_MAXPACKETSIZE) ? b.size() - i : OUT_BULK_MAXPACKETSIZE;
      token_tx(PID_OUT, address, ENDP_BULK, 8, `BIT_TIME);
      data_tx(dataout_toggle[ENDP_BULK] ? PID_DATA1 : PID_DATA0, packed_of(b[i : i + n - 1]), n, 8, `BIT_TIME);
      handshake_rx(pid, `BIT_TIME, 6);
      #(1*`BIT_TIME);
      if (pid == PID_ACK) begin
        dataout_toggle[ENDP_BULK] = ~dataout_toggle[ENDP_BULK];
        i = i + n; t0 = $time;
      end else if (pid == PID_NAK) begin
        if ($time - t0 > TIMEOUT) fail("the device refused the data for 2 ms");
        take_in();
      end else fail($sformatf("the device answered OUT data with PID %h", pid));
    end
  endtask
  // Collects reply bytes from IN transactions as a PC's serial driver does: a data packet may
  // hold fewer bytes than the maximum, or none, and a NAK means "nothing yet, ask again". Then
  // compares them with `want`, and checks that nothing more follows.
  task automatic expect_bytes(input bytes_t want);
    bytes_t got;
    reg [3:0] pid; reg [6:0] a; reg [3:0] e; reg [10:0] fr; reg [8*MAX_BYTES-1:0] d; integer nb;
    time t0;
    bit extra_checked;
    got = early; early = {}; t0 = $time; extra_checked = 0;
    while (got.size() < want.size() || !extra_checked) begin
      if (got.size() >= want.size()) extra_checked = 1;
      token_tx(PID_IN, address, ENDP_BULK, 8, `BIT_TIME);
      packet_rx(pid, a, e, fr, d, nb, `BIT_TIME, 6);
      #(1*`BIT_TIME);
      if (pid == PID_DATA0 || pid == PID_DATA1) begin
        if (pid !== (datain_toggle[ENDP_BULK] ? PID_DATA1 : PID_DATA0)) fail("DATA0/DATA1 out of step");
        for (int k = 0; k < nb; k++) got.push_back(d[8*(MAX_BYTES-1-k) +: 8]);
        handshake_tx(PID_ACK, 8, `BIT_TIME);
        datain_toggle[ENDP_BULK] = ~datain_toggle[ENDP_BULK];
        if (nb > 0) t0 = $time;
      end else if (pid == PID_NAK) begin
        if (!extra_checked && $time - t0 > TIMEOUT) fail($sformatf("%0d of %0d reply bytes, then only NAKs", got.size(), want.size()));
        #(10*`BIT_TIME);
      end else begin
        fail($sformatf("the device answered IN with PID %h", pid));
      end
    end
    if (got != want) begin
      string s = "";
      foreach (got[i]) s = {s, $sformatf(" %02h", got[i])};
      s = {s, "; expected"};
      foreach (want[i]) s = {s, $sformatf(" %02h", want[i])};
      fail({"reply", s});
    end
    $display("  %0s: %0d reply bytes as expected, at %t", test, want.size(), $time);
  endtask

  initial begin : u_host
    bytes_t p, q, data, data2, prog;
    op_argmax_t am;
    int best;
    $timeformat(-6, 3, "us", 3);
    power_on = 1'b1; dp_force = 1'bZ; dn_force = 1'bZ;
    errors = 0; warnings = 0; address = 'd0; dataout_toggle = 'd0; datain_toggle = 'd0;
    wait_idle(20000000/83*`BIT_TIME);
    #(100000/83*`BIT_TIME);

    // enumeration and the standard and class requests, as the core's own test does them
    test_usb(address, datain_toggle, dataout_toggle);
    $display("  enumeration, standard and class requests: as the core's own test expects");

    test = "ECHO";
    p = '{8'h01, 8'h23, 8'h45, 8'h67, 8'h89, 8'hAB, 8'hCD, 8'hEF, 8'hA5, 8'hC3};
    send(frame(CMD_ECHO, p));
    expect_bytes(reply(CMD_ECHO, p));

    test = "READ of the register ID";
    p = addr3(REGION_REGS, 4 * REG_ID); p.push_back(8'd4);
    send(frame(CMD_READ, p));
    expect_bytes(reply(CMD_READ, '{"O", "R", "R", "Y"}));

    test = "WRITE and READ of buffer A";
    data = {};
    for (int i = 0; i < 16; i++) data.push_back(8'((i * 37 + 11) % 256) - 8'd64);
    p = addr3(REGION_ACT_A, 0); foreach (data[i]) p.push_back(data[i]);
    send(frame(CMD_WRITE, p));
    expect_bytes(reply(CMD_WRITE, {}));
    p = addr3(REGION_ACT_A, 0); p.push_back(8'd16);
    send(frame(CMD_READ, p));
    expect_bytes(reply(CMD_READ, data));

    test = "RUN of ARGMAX and HALT";
    am = '0; am.src = 8'd1; am.length = 16'd16;
    prog = '{OP_ARGMAX};
    for (int k = 0; k < 11; k++) prog.push_back(am[8*k +: 8]);
    repeat (4) prog.push_back(8'h00);
    prog.push_back(OP_HALT); repeat (15) prog.push_back(8'h00);
    p = addr3(REGION_PROGRAM, 0); foreach (prog[i]) p.push_back(prog[i]);
    send(frame(CMD_WRITE, p));
    expect_bytes(reply(CMD_WRITE, {}));
    best = 0;
    for (int i = 1; i < 16; i++) if ($signed(data[i]) > $signed(data[best])) best = i;
    send(frame(CMD_RUN, '{8'd0, 8'd0}));
    // RESULT = the index; CYCLES = ARGMAX (16 + 2 + 14) and HALT (14)
    expect_bytes(reply(CMD_RUN, '{8'(best), 8'h00, 8'h00, 8'h00, 8'd46, 8'h00, 8'h00, 8'h00}));

    // The PC sends frames back to back: a byte stream has no filler. The second READ arrives
    // while the first is answered, and the design must hold it back (stream_phy, rx_open).
    test = "two READs in one transfer";
    data2 = {};
    for (int i = 0; i < 200; i++) data2.push_back(8'((i * 73 + 5) % 256));
    for (int h = 0; h < 2; h++) begin
      p = addr3(REGION_ACT_A, 100 * h);
      for (int i = 0; i < 100; i++) p.push_back(data2[100 * h + i]);
      send(frame(CMD_WRITE, p));
      expect_bytes(reply(CMD_WRITE, {}));
    end
    p = addr3(REGION_ACT_A, 0);   p.push_back(8'd100); q = frame(CMD_READ, p);
    p = addr3(REGION_ACT_A, 100); p.push_back(8'd100); q = {q, frame(CMD_READ, p)};
    send(q);
    expect_bytes({reply(CMD_READ, data2[0:99]), reply(CMD_READ, data2[100:199])});

    // Three replies of 204 bytes do not fit the queue of 512 together, and USB returns them more
    // slowly than the framer makes them. The design must hold the third READ back until its whole
    // reply fits (link_core, ROOM): the framer drops header and CRC bytes that meet a full queue.
    test = "three READs in one transfer";
    for (int i = 200; i < 600; i++) data2.push_back(8'((i * 151 + 29) % 256));
    for (int h = 2; h < 6; h++) begin
      p = addr3(REGION_ACT_A, 100 * h);
      for (int i = 0; i < 100; i++) p.push_back(data2[100 * h + i]);
      send(frame(CMD_WRITE, p));
      expect_bytes(reply(CMD_WRITE, {}));
    end
    q = {};
    for (int h = 0; h < 3; h++) begin
      p = addr3(REGION_ACT_A, 200 * h); p.push_back(8'd200); q = {q, frame(CMD_READ, p)};
    end
    send_reading(q);
    expect_bytes({reply(CMD_READ, data2[0:199]), reply(CMD_READ, data2[200:399]), reply(CMD_READ, data2[400:599])});

    #(100 * `BIT_TIME);
    $display("TB_FOMU PASS");
    $finish;
  end

  initial begin
    #(50000000/83*`BIT_TIME);
    $display("TB_FOMU FAIL (the test did not finish)");
    $finish;
  end
endmodule
