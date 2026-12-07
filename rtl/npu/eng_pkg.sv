// The engine port: the one interface between the platform and every engine.
//
// An engine is a controller. It owns no memory and no multiplier. It asks the platform for
// memory reads and writes, drives the shared processing elements (PEs) and the shared
// requantizer, and reports when it has finished. The platform sends the same request struct to
// every engine and combines the engines' response structs with OR gates.
//
// An OR needs every idle engine to contribute zero. Forcing a whole response to zero would put
// an AND gate on every bit of every bus, also in a bitstream with a single engine, where no
// combining is needed at all. Each engine therefore declares the fields it drives (a constant,
// the output `drives`), and the platform masks an idle engine only on the fields that another
// engine of the same bitstream drives as well. A field with one driver is a plain wire.
//
// Rules
//   1. start is high for one clock. The operand bytes in req.prm are valid from the clock before
//      start until the engine reports done. An engine lays its operand struct (orrery_pkg,
//      generated from the interface definition) over them.
//   2. Every memory read returns its data one clock after the address.
//   3. An engine that is neither busy nor reporting done asserts no strobe (w_re, d_we, t_we,
//      xw_we, pe_load, pe_en, rq_v, issue, result_v). Its address and data fields may hold old
//      values; the platform masks them where another engine drives the same field. An engine
//      drives no field that it has not declared in `drives`.
//   4. The platform starts one engine at a time.
//   5. done is high for one clock. result is valid in that clock if result_v is set.
//      An engine checks its operands when it is started. If one is illegal it does nothing and
//      reports done with `error` in the following clock, and the sequencer stops the program.
//   6. A PE computes one sum at a time: start value + the products of the operands it is given.
//      The start value is a parameter word. Call the clock of a request k.
//        pe_load[L], with the index of the start value at p_addr, starts a new sum in PE L.
//          Operands given in clock k or later belong to the new sum. Operands given in clock k-2
//          or earlier belong to the old one. No operand is given in clock k-1.
//        rq_v, with the lane at rq_lane and the index of the same start value at p_addr, hands a
//          sum to the requantizer. Every operand given up to clock k-2 is in it. The requantized
//          value and the sum come back in clock k+4 (rq_out_v, rq_out_lane, rq_y, rq_acc).
//      Both requests may be made for the same PE in the same clock.
//      The platform decides where the start value is added. A MAC16 that accumulates by itself is
//      loaded with it (mac_acc). Accumulators built from logic cells are cleared, and the
//      requantizer adds the start value afterwards (mac_pair). The engine sees no difference.
package eng_pkg;
  import orrery_pkg::*;

  localparam int N_PE = 8;              // processing elements (the eight MAC16 blocks)

  // An engine's slot in the platform is its opcode minus one (opcode 0 is HALT), so the
  // sequencer starts an engine without a table.
  typedef enum int {
    ENG_MATVEC = int'(OP_MATVEC) - 1,
    ENG_ARGMAX = int'(OP_ARGMAX) - 1,
    ENG_BNN    = int'(OP_BNN) - 1,
    ENG_CONV   = int'(OP_CONV) - 1
  } eng_e;
  localparam int N_ENG = 4;

  // ---------------- platform to engine ----------------
  typedef struct packed {
    logic [OPERAND_BITS-1:0] prm;       // operand bytes 1..11 of the instruction, byte 1 in [7:0]
    // memory read data
    logic [63:0]        w_rdata;        // weight row
    logic [7:0]         a_rdata;        // activation buffer selected by rsp.a_id
    logic [7:0]         a2_rdata;       // activation buffer B at the same address (second image in dual mode)
    logic [31:0]        p_rdata;        // parameter word (start value, threshold)
    logic [63:0]        x_rdata;        // bit-buffer row
    // requantizer output
    logic               rq_out_v;
    logic [3:0]         rq_out_lane;
    logic signed [7:0]  rq_y;           // requantized value
    logic signed [31:0] rq_acc;         // the sum it was made from, start value included
  } eng_req_t;

  // ---------------- engine to platform ----------------
  typedef struct packed {
    // control
    logic               busy;
    logic               done;
    logic               error;          // with done: an operand was illegal, nothing was done
    logic               result_v;
    logic [15:0]        result;
    logic               issue;          // the PEs are given operands in this clock (utilisation counter)
    // weight memory
    logic               w_re;
    logic [13:0]        w_row;
    // activation buffers: one read and one write
    logic [1:0]         a_id;           // 1 = A, 2 = B, 3 = input staging
    logic [10:0]        a_addr;
    logic               d_we;
    logic [1:0]         d_id;
    logic [10:0]        d_addr;
    logic [7:0]         d_wdata;
    // parameters (read) and trace (write)
    logic [8:0]         p_addr;
    logic               t_we;
    logic [7:0]         t_addr;
    logic [31:0]        t_wdata;
    // bit buffers
    logic               xr_sel;
    logic [3:0]         xr_addr;
    logic               xw_we;
    logic               xw_sel;
    logic [3:0]         xw_addr;
    logic [63:0]        xw_wdata;
    // processing elements: lane L uses bit L of pe_load / pe_en and byte L of pe_a / pe_b
    logic [N_PE-1:0]    pe_load;        // start a new sum (rule 6)
    logic [N_PE-1:0]    pe_en;          // the operands are valid
    logic [8*N_PE-1:0]  pe_a;           // activation operand per PE
    logic [7:0]         pe_a2;          // second activation, the same for all PEs (dual mode)
    logic [8*N_PE-1:0]  pe_b;           // weight operand per PE
    // requantizer request (rule 6)
    logic               rq_v;
    logic [3:0]         rq_lane;        // {image, lane}
    logic [4:0]         rq_shift;
    logic               rq_relu;
    logic               rq_wrap16;
  } eng_rsp_t;

endpackage
