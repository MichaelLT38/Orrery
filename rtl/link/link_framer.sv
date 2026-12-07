// Host link framer, contract version 2 (docs/spec/reference.md, generated from spec/orrery.lua).
//
//   frame (PC to FPGA):   A5 C3   cmd   len   payload[len]   crc
//   reply (FPGA to PC):   5A      cmd   len   body[len]      crc
//
// The CRC covers cmd, len and the payload or body. Every frame gets one reply:
//
//   ECHO   the same bytes. The reply is sent while the payload arrives, so it cannot become an
//          error reply afterwards. If the frame's CRC turns out wrong, the reply's CRC byte is
//          inverted, and the PC rejects the reply.
//   WRITE  an empty reply. Bytes are stored as they arrive: there is no room to hold back 252 of
//          them. A WRITE with a wrong CRC is answered with ERR CRC and the PC sends it again.
//   READ   the bytes, after the frame's CRC has matched.
//   RUN    RESULT and CYCLES, when the program halts. The frame ends at once, and the PC keeps
//          the clock running with other frames or idle bytes. One more RUN can wait in a queue.
//          It starts when the reply to the previous RUN has been sent, so the two registers
//          hold still while they are transmitted, and no copy of them is needed.
//   ERR    in place of any of these, with a one-byte code. Order of precedence: CRC, COMMAND,
//          ADDRESS, BUSY.
//
// While a RUN is outstanding the PC may access only the live regions (staging and registers).
// An access is checked once, when its address and length are known: first and last byte inside a
// region that this bitstream contains, the region readable or writable, and live if busy.
//
// The reply to a RUN is sent between frames. A new frame may begin while it is being pushed: the
// PHY keeps hunting for the sync word, and the first byte after it is still far away, because
// the push takes 13 clocks and a byte on the wire takes more than 30.
//
// On SPI the PC sends the next frame only after the filler that carries the reply, so the framer
// never receives while it answers. A byte stream (stream_phy) has no filler and holds a byte back
// while rx_open is low: while the framer answers, or while a RUN reply is pushed.
//
// Two things are spread over clocks that the slow link leaves free. The access check adds the
// length to the address in one clock and tests the sum in the next. The reply's CRC is computed
// in one place, from the bytes as they enter the FIFO, so the CRC byte follows one clock later.
//
// The test for "past the end of the region" is an OR of the upper bits of the last offset
// (orrery_pkg, region_beyond), because every region size is a power of two. Written as a
// comparison with the size it was the slowest path of two designs: the size lookup and an 18-bit
// compare in one clock, 22 logic levels (docs/measurements/path-npu-4b-framer-check.txt).
module link_framer
  import orrery_pkg::*;
#(
  parameter logic [15:0] REGIONS  = REGIONS_DEFINED,    // the regions this bitstream contains,
  parameter logic [15:0] READABLE = REGIONS_READABLE,   // those of them the PC may read
  parameter logic [15:0] WRITABLE = REGIONS_WRITABLE    // and write
) (
  input  logic        clk,
  input  logic        rst_n,
  // PHY
  input  logic        sync_found,
  input  logic        rx_valid,
  input  logic [7:0]  rx_byte,
  output logic        hunt,
  output logic        rx_open,         // a received byte is taken now: idle, or receiving a frame
  // reply FIFO
  output logic        push,
  output logic [7:0]  push_data,
  input  logic        full,
  input  logic        room,            // the FIFO can take a whole RUN reply (12 bytes)
  // memory host port: {region, offset}. A read returns its byte two clocks after mem_req.
  output logic        mem_req,
  output logic        mem_we,
  output logic [20:0] mem_addr,
  output logic [7:0]  mem_wdata,
  input  logic [7:0]  mem_rdata,
  // programs
  output logic        run_start,       // one clock
  output logic [4:0]  run_pc,
  output logic        run_bank,        // RUN flag: the staging bank the program reads
  input  logic        run_done,        // one clock: the program has halted
  input  logic [63:0] run_reply,       // {CYCLES, RESULT}, stable from run_done to the next run_start
  output logic        outstanding,     // a RUN is running, queued, or waiting to send its reply
  output logic        queued,
  // counters and status
  output logic [15:0] frame_cnt,       // frames accepted
  output logic [15:0] err_cnt,         // frames refused
  output err_e        last_error
);
  typedef enum logic [3:0] {
    S_IDLE, S_CMD, S_LEN, S_PAYLOAD, S_CRC, S_DECIDE,
    S_HDR,       // reply: marker, cmd, len
    S_ERRCODE,   // reply: the code of an ERR
    S_RD,        // reply: READ data, one byte per three clocks
    S_RUNBODY,   // reply: RESULT and CYCLES
    S_PRETAIL,   // reply: the CRC takes in the last byte
    S_TAIL       // reply: crc
  } state_e;
  typedef enum logic [1:0] { B_NONE, B_ERR, B_READ, B_RUN } body_e;     // what follows a reply header

  state_e      state;
  logic [7:0]  cmd, remaining, rd_count;
  logic [2:0]  pidx;                // index of the payload byte, counting no further than 7
  logic [7:0]  crc_rx, crc_tx;
  err_e        err;                 // the first error found in the frame being received
  logic        addr_hi;             // address bits [23:21] were not zero
  logic        chk_add, chk_cmp;    // the access check: add in one clock, compare in the next
  logic [17:0] last;                // offset of the last byte of the access
  logic        push_mark;           // the byte entering the FIFO is the marker, which starts a new CRC
  logic        inc_pending;         // the address advances in this clock, after a write
  logic        echo_lost;           // an ECHO byte did not fit in the FIFO
  logic        poison;              // send the reply CRC inverted
  logic [7:0]  r_cmd, r_len;
  body_e       r_body;
  logic        r_echo;              // the header belongs to an ECHO: the payload follows it
  logic [1:0]  hdr_idx, rd_phase;
  logic [2:0]  body_idx;
  // programs
  logic        run_busy, pend;
  logic [4:0]  in_pc;               // operands of the RUN frame being received
  logic        in_bank;
  logic        q_valid, q_bank;     // the queued RUN
  logic [4:0]  q_pc;
  logic        async;               // the reply being pushed belongs to a finished RUN
  logic        sync_seen;           // a frame began while it was pushed

  assign hunt        = (state == S_IDLE) || async;
  assign outstanding = run_busy | pend | q_valid;
  assign queued      = q_valid;

  // ---------------- access check ----------------
  // WRITE: the data bytes that follow the address (`remaining`). READ: the count.
  wire        is_write = (cmd == CMD_WRITE);
  wire [3:0]  region   = mem_addr[20:17];
  wire [7:0]  n_bytes  = is_write ? remaining : rd_count;
  err_e       access_err;
  always_comb begin
    access_err = ERR_NONE;
    if (addr_hi || !REGIONS[region] || n_bytes == 8'd0 || region_beyond(region, last))
      access_err = ERR_ADDRESS;
    else if (is_write ? !WRITABLE[region] : !READABLE[region])
      access_err = ERR_ADDRESS;
    else if (region == REGION_REGS && mem_addr[1:0] != 2'd0)
      access_err = ERR_ADDRESS;                     // a register is accessed from its first byte
    else if (is_write && region == REGION_REGS && (mem_addr[16:2] != 15'(REG_CONTROL) || last[16:2] != 15'(REG_CONTROL)))
      access_err = ERR_ADDRESS;                     // CONTROL is the only writable register
    else if (outstanding && !REGIONS_LIVE[region])
      access_err = ERR_BUSY;
  end

  wire [7:0] run_byte = run_reply[8*body_idx +: 8];

  // The frame's CRC runs over cmd, len, the payload and the CRC byte itself. A frame that arrived
  // intact leaves zero. The error of a complete frame is therefore known in S_DECIDE.
  wire  receiving = (state == S_CMD) || (state == S_LEN) || (state == S_PAYLOAD) || (state == S_CRC);
  assign rx_open  = (state == S_IDLE) || receiving;
  err_e err_now;
  assign err_now = (crc_rx != 8'd0) ? ERR_CRC : err;

  // A reply is started by setting r_cmd, r_len, r_body and r_echo and entering S_HDR.

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state <= S_IDLE; cmd <= '0; remaining <= '0; pidx <= '0; rd_count <= '0;
      crc_rx <= '0; crc_tx <= '0; err <= ERR_NONE; addr_hi <= 1'b0;
      chk_add <= 1'b0; chk_cmp <= 1'b0; last <= '0; push_mark <= 1'b0;
      inc_pending <= 1'b0; echo_lost <= 1'b0; poison <= 1'b0;
      r_cmd <= '0; r_len <= '0; r_body <= B_NONE; r_echo <= 1'b0;
      hdr_idx <= '0; rd_phase <= '0; body_idx <= '0;
      push <= 1'b0; push_data <= '0;
      mem_req <= 1'b0; mem_we <= 1'b0; mem_addr <= '0; mem_wdata <= '0;
      run_start <= 1'b0; run_pc <= '0; run_bank <= 1'b0;
      run_busy <= 1'b0; pend <= 1'b0; q_valid <= 1'b0; q_bank <= 1'b0; q_pc <= '0; in_pc <= '0; in_bank <= 1'b0;
      async <= 1'b0; sync_seen <= 1'b0;
      frame_cnt <= '0; err_cnt <= '0; last_error <= ERR_NONE;
    end else begin
      push      <= 1'b0;
      push_mark <= 1'b0;
      mem_req   <= 1'b0;
      mem_we    <= 1'b0;
      run_start <= 1'b0;

      // the CRC of the reply, from the bytes that enter the FIFO, and of the frame, from the
      // bytes that arrive
      if (push) crc_tx <= push_mark ? LINK_CRC_INIT : crc8_next(crc_tx, push_data);
      if (rx_valid && receiving) crc_rx <= crc8_next((state == S_CMD) ? LINK_CRC_INIT : crc_rx, rx_byte);

      if (inc_pending) begin mem_addr <= mem_addr + 1'b1; inc_pending <= 1'b0; end
      chk_add <= 1'b0;
      chk_cmp <= chk_add;
      if (chk_add) last <= {1'b0, mem_addr[16:0]} + 18'(n_bytes) - 18'd1;
      if (chk_cmp && err == ERR_NONE) err <= access_err;

      if (run_done && run_busy) begin run_busy <= 1'b0; pend <= 1'b1; end
      if (async && sync_found) sync_seen <= 1'b1;

      unique case (state)
        // ---------------- between frames ----------------
        S_IDLE: begin
          if (sync_found) state <= S_CMD;
          else if (pend && room) begin                 // a program has halted: send its reply
            r_cmd     <= CMD_RUN;
            r_len     <= 8'd8;
            r_body    <= B_RUN;
            r_echo    <= 1'b0;
            hdr_idx   <= '0;
            state     <= S_HDR;
            pend      <= 1'b0;
            async     <= 1'b1;
            sync_seen <= 1'b0;
            poison    <= 1'b0;
          end else if (q_valid && !run_busy && !pend) begin   // then start the queued RUN
            run_start <= 1'b1;
            run_pc    <= q_pc;
            run_bank  <= q_bank;
            run_busy  <= 1'b1;
            q_valid   <= 1'b0;
          end
        end

        // ---------------- a frame arrives ----------------
        S_CMD: if (rx_valid) begin
          cmd    <= rx_byte;
          state  <= S_LEN;
        end

        S_LEN: if (rx_valid) begin
          remaining <= rx_byte;
          pidx      <= '0;
          rd_count  <= '0;
          addr_hi   <= 1'b0;
          echo_lost <= 1'b0;
          poison    <= 1'b0;
          err       <= ERR_NONE;
          state     <= (rx_byte == 8'd0) ? S_CRC : S_PAYLOAD;
          unique case (cmd)
            CMD_ECHO: begin                            // the reply starts now, the payload follows it
              r_cmd   <= CMD_ECHO;
              r_len   <= rx_byte;
              r_body  <= B_NONE;
              r_echo  <= 1'b1;
              hdr_idx <= '0;
              state   <= S_HDR;
            end
            CMD_WRITE: if (rx_byte < 8'd4)  err <= ERR_ADDRESS;     // three address bytes and data
            CMD_READ:  if (rx_byte != 8'd4) err <= ERR_ADDRESS;     // three address bytes and a count
            CMD_RUN:   if (rx_byte != 8'd2) err <= ERR_ADDRESS;     // pc and flags
            default:   err <= ERR_COMMAND;
          endcase
        end

        S_PAYLOAD: if (rx_valid) begin
          if (pidx != 3'd7) pidx <= pidx + 1'b1;
          remaining <= remaining - 1'b1;
          if (remaining == 8'd1) state <= S_CRC;

          unique case (cmd)
            CMD_ECHO: begin
              if (full) echo_lost <= 1'b1;
              else begin push <= 1'b1; push_data <= rx_byte; end
            end
            CMD_WRITE, CMD_READ: begin
              unique case (pidx)
                3'd0: mem_addr[7:0]  <= rx_byte;
                3'd1: mem_addr[15:8] <= rx_byte;
                3'd2: begin
                  mem_addr[20:16] <= rx_byte[4:0];
                  addr_hi         <= (rx_byte[7:5] != 3'd0);
                  chk_add         <= is_write;
                end
                default:
                  if (is_write) begin
                    if (err == ERR_NONE) begin         // the check was made after the address
                      mem_req     <= 1'b1;
                      mem_we      <= 1'b1;
                      mem_wdata   <= rx_byte;
                      inc_pending <= 1'b1;             // the memory takes the present address first
                    end
                  end else if (pidx == 3'd3) begin
                    rd_count <= rx_byte;
                    chk_add  <= 1'b1;
                  end
              endcase
            end
            CMD_RUN: begin
              if (pidx == 3'd0) begin
                in_pc <= rx_byte[4:0];
                if (rx_byte[7:5] != 3'd0 && err == ERR_NONE) err <= ERR_ADDRESS;   // 32 instructions
              end
              if (pidx == 3'd1) in_bank <= rx_byte[RUN_FLAG_BANK];
            end
            default: ;
          endcase
        end

        S_CRC: if (rx_valid) state <= S_DECIDE;

        // ---------------- the frame is complete: answer it ----------------
        S_DECIDE: begin
          r_echo  <= 1'b0;
          hdr_idx <= '0;
          if (cmd == CMD_ECHO) begin                   // header and body have been sent
            poison <= (err_now != ERR_NONE) || echo_lost;
            if (err_now != ERR_NONE || echo_lost) begin err_cnt <= err_cnt + 1'b1; last_error <= ERR_CRC; end
            else frame_cnt <= frame_cnt + 1'b1;
            state <= S_TAIL;
          end else if (err_now != ERR_NONE || (cmd == CMD_RUN && q_valid)) begin
            // refused. A RUN with the queue full is the one error that is found only here.
            err        <= (err_now == ERR_NONE) ? ERR_BUSY : err_now;
            last_error <= (err_now == ERR_NONE) ? ERR_BUSY : err_now;
            err_cnt    <= err_cnt + 1'b1;
            r_cmd      <= CMD_ERR;
            r_len      <= 8'd1;
            r_body     <= B_ERR;
            state      <= S_HDR;
          end else begin
            frame_cnt <= frame_cnt + 1'b1;
            r_cmd     <= cmd;
            unique case (cmd)
              CMD_WRITE: begin r_len <= 8'd0;     r_body <= B_NONE; state <= S_HDR; end
              CMD_READ:  begin r_len <= rd_count; r_body <= B_READ; state <= S_HDR; end
              default: begin                           // CMD_RUN: its reply comes when the program halts
                state <= S_IDLE;
                if (outstanding) begin                 // it waits for the program that is running
                  q_valid <= 1'b1;
                  q_pc    <= in_pc;
                  q_bank  <= in_bank;
                end else begin
                  run_start <= 1'b1;
                  run_pc    <= in_pc;
                  run_bank  <= in_bank;
                  run_busy  <= 1'b1;
                end
              end
            endcase
          end
        end

        // ---------------- reply ----------------
        // A reply to a finished RUN is pushed without waiting: S_IDLE checked that it fits.
        // Other replies are dropped byte by byte if the FIFO is full, which happens only if the
        // PC has stopped reading. It then finds no valid reply, and that is an error on its side.
        S_HDR: begin
          push <= !full;
          unique case (hdr_idx)
            2'd0:    begin push_data <= LINK_MARKER; push_mark <= 1'b1; end
            2'd1:    push_data <= r_cmd;
            default: push_data <= r_len;
          endcase
          hdr_idx <= hdr_idx + 1'b1;
          if (hdr_idx == 2'd2) begin
            body_idx <= '0;
            rd_phase <= '0;
            if (r_echo)                 state <= (remaining == 8'd0) ? S_CRC : S_PAYLOAD;
            else unique case (r_body)
              B_ERR:   state <= S_ERRCODE;
              B_READ:  state <= S_RD;
              B_RUN:   state <= S_RUNBODY;
              default: state <= S_PRETAIL;
            endcase
          end
        end

        S_ERRCODE: begin
          push      <= !full;
          push_data <= 8'(err);
          state     <= S_PRETAIL;
        end

        S_RD: begin
          unique case (rd_phase)
            2'd0: begin mem_req <= 1'b1; rd_phase <= 2'd1; end     // the memory gets the address
            2'd1: rd_phase <= 2'd2;                                 // and reads
            default: if (!full) begin                               // the byte is here
              push      <= 1'b1;
              push_data <= mem_rdata;
              inc_pending <= 1'b1;                     // in time for the next request
              rd_count  <= rd_count - 1'b1;
              rd_phase  <= 2'd0;
              if (rd_count == 8'd1) state <= S_PRETAIL;
            end
          endcase
        end

        S_RUNBODY: begin
          push      <= 1'b1;
          push_data <= run_byte;
          body_idx  <= body_idx + 1'b1;
          if (body_idx == 3'd7) state <= S_PRETAIL;
        end

        S_PRETAIL: state <= S_TAIL;                    // the last byte is on its way into the CRC

        S_TAIL: begin
          push      <= async || !full;
          push_data <= poison ? ~crc_tx : crc_tx;
          if (async) begin                             // a frame may have begun meanwhile
            async     <= 1'b0;
            sync_seen <= 1'b0;
            state     <= (sync_seen || sync_found) ? S_CMD : S_IDLE;
          end else state <= S_IDLE;
        end

        default: state <= S_IDLE;
      endcase
    end
  end
endmodule
