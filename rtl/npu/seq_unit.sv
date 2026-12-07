// Sequencer: fetches instructions from the program memory and starts the engine each one names.
//
// An instruction is 16 bytes. The sequencer reads bytes 0 to 11, looks only at the opcode, and
// passes the 11 operand bytes to the engines. Opcode 0 is HALT. Opcode k starts the engine in
// slot k - 1 and waits for its done. An engine that reports a result shifts the previous result
// up 16 bits, so two instructions with a result give {first, second}.
//
// `result` and `cycles` are the RESULT and CYCLES registers. They change when a program starts
// and while it runs, and hold their values after it halts.
//
// A program can end in four ways:
//   HALT                                   RESULT = the results reported by the engines
//   unknown opcode, or an engine that      RESULT = 0xFFFFFFFF
//   this bitstream does not contain
//   32 instructions without a HALT         RESULT = 0xFFFFFFFE
//   an engine refused its operands         RESULT = 0xFFFFFFFD
// (The codes are RESULT_* in orrery_pkg.)
//
// Fetching an instruction takes 13 clocks.
module seq_unit
  import orrery_pkg::*;
  import eng_pkg::*;
#(
  parameter logic [N_ENG-1:0] ENGINES = '1         // the engine slots this bitstream fills
) (
  input  logic             clk,
  input  logic             rst_n,
  input  logic             start,
  input  logic [4:0]       start_pc,
  output logic             busy,
  output logic             done,          // one clock
  output logic [31:0]      result,
  output logic [31:0]      cycles,
  // program memory: a byte is returned one clock after its address
  output logic [8:0]       p_addr,
  input  logic [7:0]       p_rdata,
  // engines
  output logic [N_ENG-1:0] eng_start,     // one clock, one bit per engine slot
  output logic [OPERAND_BITS-1:0] prm,    // operand bytes 1..11, byte 1 in [7:0]
  input  logic             eng_done,
  input  logic             eng_error,
  input  logic             eng_result_v,
  input  logic [15:0]      eng_result
);
  typedef enum logic [1:0] { Q_IDLE, Q_FETCH, Q_DECODE, Q_WAIT } qstate_e;
  qstate_e st;

  logic [4:0] pc;
  logic [5:0] executed;
  logic [3:0] fk;                         // byte whose address is presented in this clock
  logic [7:0] opcode;

  assign p_addr = {pc, fk};

  wire [7:0] slot = opcode - 8'd1;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      st <= Q_IDLE; busy <= 1'b0; done <= 1'b0; result <= '0; cycles <= '0;
      pc <= '0; executed <= '0; fk <= '0; opcode <= '0; prm <= '0; eng_start <= '0;
    end else begin
      done      <= 1'b0;
      eng_start <= '0;
      if (busy) cycles <= cycles + 1'b1;

      unique case (st)
        Q_IDLE: if (start) begin
          busy     <= 1'b1;
          cycles   <= '0;
          result   <= '0;
          pc       <= start_pc;
          executed <= '0;
          fk       <= '0;
          st       <= Q_FETCH;
        end

        Q_FETCH: begin                    // byte fk - 1 is on p_rdata
          if (fk == 4'd1)      opcode <= p_rdata;
          else if (fk != 4'd0) prm[8*(fk - 4'd2) +: 8] <= p_rdata;
          fk <= fk + 1'b1;
          if (fk == 4'(OPERAND_LAST + 1)) st <= Q_DECODE;
        end

        Q_DECODE: begin
          executed <= executed + 1'b1;
          if (executed == 6'd32) begin
            result <= RESULT_NO_HALT;
            busy <= 1'b0; done <= 1'b1; st <= Q_IDLE;
          end else if (opcode == OP_HALT) begin
            busy <= 1'b0; done <= 1'b1; st <= Q_IDLE;
          end else if (slot < 8'(N_ENG) && ENGINES[slot[$clog2(N_ENG)-1:0]]) begin
            eng_start[slot[$clog2(N_ENG)-1:0]] <= 1'b1;
            st <= Q_WAIT;
          end else begin
            result <= RESULT_BAD_OPCODE;
            busy <= 1'b0; done <= 1'b1; st <= Q_IDLE;
          end
        end

        Q_WAIT: if (eng_done) begin
          if (eng_error) begin
            result <= RESULT_BAD_OPERAND;
            busy <= 1'b0; done <= 1'b1; st <= Q_IDLE;
          end else begin
            if (eng_result_v) result <= {result[15:0], eng_result};
            pc <= pc + 1'b1;
            fk <= '0;
            st <= Q_FETCH;
          end
        end

        default: st <= Q_IDLE;
      endcase
    end
  end
endmodule
