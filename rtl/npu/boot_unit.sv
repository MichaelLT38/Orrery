// Boot loader and power-up self test.
//
// After configuration the FPGA becomes SPI master on the flash pins (the same wires the host
// link uses afterwards), reads a model image from FLASH_BASE and writes it into the memories
// through the host memory port. It then runs the stored test images with the sequencer and
// counts how many give the stored result.
//
// Flash image (docs/spec/reference.md): a 32-byte little-endian header
//   0 "ORRM"   4 version (minor, major)   6 acc_bits   8 weights_len   12 params_len
//   16 program_len   20 n_test   24 image_bytes
// then the weights (to WEIGHTS), the parameters (to PARAMS), the program (to PROGRAM), and
// n_test records of an image (to ACT_A) and one byte with the expected result.
//
// status: 0 = loading, 1 = model loaded and self test done, 2 = no usable model. A model is not
// usable if the magic is missing, if it was made for another major version of the contract, or
// if it needs wider accumulators than this bitstream has.
module boot_unit
  import orrery_pkg::*;
#(
  parameter logic [23:0] FLASH_BASE  = orrery_pkg::FLASH_BASE,
  parameter int          WAIT_CYCLES = 24_000,     // about 1 ms after configuration
  parameter int          ACC_BITS    = 32          // accumulator width of this bitstream
) (
  input  logic        clk,
  input  logic        rst_n,
  // SPI master (mode 0, SCK = clk/2)
  output logic        spi_active,
  output logic        spi_sck,
  output logic        spi_mosi,
  output logic        spi_cs_n,
  input  logic        spi_miso,
  // memory write port (the host port, until boot is done)
  output logic        m_req,
  output logic        m_we,
  output logic [3:0]  m_region,
  output logic [16:0] m_addr,
  output logic [7:0]  m_wdata,
  // sequencer
  output logic        run_start,
  input  logic        run_done,
  input  logic [31:0] run_result,
  // status
  output logic        done,
  output logic [1:0]  status,
  output logic [11:0] n_pass,
  output logic [11:0] n_total
);
  // ---------------- byte engine ----------------
  logic       b_start, b_busy, b_done, b_phase;
  logic [7:0] b_tx, b_sr, b_rx;
  logic [2:0] b_bit;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      b_busy <= 1'b0; b_done <= 1'b0; b_phase <= 1'b0; b_sr <= '0; b_rx <= '0; b_bit <= '0;
      spi_sck <= 1'b0; spi_mosi <= 1'b0;
    end else begin
      b_done <= 1'b0;
      if (b_start && !b_busy) begin
        b_busy  <= 1'b1;
        b_sr    <= b_tx;
        spi_mosi <= b_tx[7];
        b_bit   <= '0;
        b_phase <= 1'b0;
      end else if (b_busy) begin
        if (!b_phase) begin
          spi_sck <= 1'b1;                       // rising edge: flash samples MOSI
          b_rx    <= {b_rx[6:0], spi_miso};      // MISO valid since the previous falling edge
          b_phase <= 1'b1;
        end else begin
          spi_sck <= 1'b0;                       // falling edge: flash shifts out the next bit
          b_phase <= 1'b0;
          if (b_bit == 3'd7) begin
            b_busy <= 1'b0;
            b_done <= 1'b1;
          end else begin
            b_bit    <= b_bit + 1'b1;
            b_sr     <= {b_sr[6:0], 1'b0};
            spi_mosi <= b_sr[6];
          end
        end
      end
    end
  end

  // ---------------- main sequence ----------------
  typedef enum logic [3:0] {
    B_WAIT, B_WAKE, B_WAKE_WAIT, B_CMD, B_HDR, B_CHECK, B_DATA, B_IMG, B_EXP, B_RUN, B_END
  } bstate_e;
  bstate_e st;

  logic [15:0]  wcnt;
  logic [2:0]   cmd_i;
  logic [4:0]   hdr_i;
  logic [255:0] hdr;
  logic [16:0]  cnt;            // bytes left in the current section
  logic [1:0]   sect;           // 0 = weights, 1 = parameters, 2 = program
  logic [16:0]  addr;
  logic [11:0]  t_left;
  logic [7:0]   expected;
  logic         pending;        // a byte transfer has been issued and not yet consumed

  // header fields: byte k of the header is hdr[8k+7:8k], so a field is a little-endian slice
  wire [31:0] h_magic = hdr[8*FLASH_HDR_MAGIC +: 32];
  wire [7:0]  h_major = hdr[8*(FLASH_HDR_VERSION + 1) +: 8];
  wire [7:0]  h_acc   = hdr[8*FLASH_HDR_ACC_BITS +: 8];
  wire [31:0] h_wlen  = hdr[8*FLASH_HDR_WEIGHTS_LEN +: 32];
  wire [31:0] h_parlen = hdr[8*FLASH_HDR_PARAMS_LEN +: 32];
  wire [31:0] h_plen  = hdr[8*FLASH_HDR_PROGRAM_LEN +: 32];
  wire [31:0] h_ntest = hdr[8*FLASH_HDR_N_TEST +: 32];
  wire [31:0] h_img   = hdr[8*FLASH_HDR_IMAGE_BYTES +: 32];
  wire        usable  = (h_magic == FLASH_MAGIC) && (h_major == VERSION_MAJOR) && (h_acc <= 8'(ACC_BITS));

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      st <= B_WAIT; wcnt <= '0; cmd_i <= '0; hdr_i <= '0; hdr <= '0; cnt <= '0; sect <= '0;
      addr <= '0; t_left <= '0; expected <= '0; pending <= 1'b0;
      spi_active <= 1'b0; spi_cs_n <= 1'b1; b_start <= 1'b0; b_tx <= '0;
      m_req <= 1'b0; m_we <= 1'b0; m_region <= '0; m_addr <= '0; m_wdata <= '0;
      run_start <= 1'b0; done <= 1'b0; status <= 2'd0; n_pass <= '0; n_total <= '0;
    end else begin
      b_start   <= 1'b0;
      m_req     <= 1'b0;
      m_we      <= 1'b0;
      run_start <= 1'b0;

      unique case (st)
        B_WAIT: begin
          wcnt <= wcnt + 1'b1;
          if (wcnt == 16'(WAIT_CYCLES)) begin
            spi_active <= 1'b1;
            spi_cs_n   <= 1'b0;
            b_tx <= 8'hAB; b_start <= 1'b1;       // release from deep power-down
            st <= B_WAKE;
          end
        end

        B_WAKE: if (b_done) begin
          spi_cs_n <= 1'b1;
          wcnt     <= '0;
          st       <= B_WAKE_WAIT;
        end

        B_WAKE_WAIT: begin                       // tRES1 = 3 us; wait ~10 us
          wcnt <= wcnt + 1'b1;
          if (wcnt == 16'd240) begin
            spi_cs_n <= 1'b0;
            cmd_i    <= '0;
            b_tx <= 8'h03; b_start <= 1'b1;       // READ DATA
            st <= B_CMD;
          end
        end

        B_CMD: if (b_done) begin
          cmd_i <= cmd_i + 1'b1;
          unique case (cmd_i)
            3'd0: begin b_tx <= FLASH_BASE[23:16]; b_start <= 1'b1; end
            3'd1: begin b_tx <= FLASH_BASE[15:8];  b_start <= 1'b1; end
            3'd2: begin b_tx <= FLASH_BASE[7:0];   b_start <= 1'b1; end
            default: begin b_tx <= 8'h00; b_start <= 1'b1; hdr_i <= '0; st <= B_HDR; end
          endcase
        end

        B_HDR: if (b_done) begin
          hdr[8*hdr_i +: 8] <= b_rx;
          hdr_i <= hdr_i + 1'b1;
          if (hdr_i == 5'd31) st <= B_CHECK;
          else begin b_tx <= 8'h00; b_start <= 1'b1; end
        end

        B_CHECK: begin
          if (!usable) begin
            status <= 2'd2;
            st     <= B_END;
          end else begin
            n_total <= h_ntest[11:0];
            t_left  <= h_ntest[11:0];
            sect    <= 2'd0;
            cnt     <= h_wlen[16:0];
            addr    <= '0;
            pending <= 1'b0;
            st      <= B_DATA;
          end
        end

        // the three sections of the model
        B_DATA: begin
          if (cnt == 17'd0 && !pending) begin
            addr <= '0;
            unique case (sect)
              2'd0: begin sect <= 2'd1; cnt <= h_parlen[16:0]; end
              2'd1: begin sect <= 2'd2; cnt <= h_plen[16:0]; end
              default: begin cnt <= h_img[16:0]; st <= (t_left == 12'd0) ? B_END : B_IMG; end
            endcase
          end else if (!pending) begin
            b_tx <= 8'h00; b_start <= 1'b1; pending <= 1'b1;
          end else if (b_done) begin
            pending <= 1'b0;
            m_req   <= 1'b1;
            m_we    <= 1'b1;
            m_region <= (sect == 2'd0) ? REGION_WEIGHTS : (sect == 2'd1) ? REGION_PARAMS : REGION_PROGRAM;
            m_addr  <= addr;
            m_wdata <= b_rx;
            addr    <= addr + 1'b1;
            cnt     <= cnt - 1'b1;
          end
        end

        // a test image to buffer A, then its expected result
        B_IMG: begin
          if (cnt == 17'd0 && !pending) begin
            b_tx <= 8'h00; b_start <= 1'b1; pending <= 1'b1;
            st <= B_EXP;
          end else if (!pending) begin
            b_tx <= 8'h00; b_start <= 1'b1; pending <= 1'b1;
          end else if (b_done) begin
            pending <= 1'b0;
            m_req   <= 1'b1; m_we <= 1'b1; m_region <= REGION_ACT_A; m_addr <= addr; m_wdata <= b_rx;
            addr    <= addr + 1'b1;
            cnt     <= cnt - 1'b1;
          end
        end

        B_EXP: if (b_done) begin
          pending   <= 1'b0;
          expected  <= b_rx;
          run_start <= 1'b1;
          st        <= B_RUN;
        end

        B_RUN: if (run_done) begin
          if (run_result == {24'd0, expected}) n_pass <= n_pass + 1'b1;
          t_left <= t_left - 1'b1;
          addr   <= '0;
          cnt    <= h_img[16:0];
          st     <= (t_left == 12'd1) ? B_END : B_IMG;
        end

        B_END: begin
          spi_cs_n   <= 1'b1;
          spi_active <= 1'b0;
          if (status == 2'd0) status <= 2'd1;
          done <= 1'b1;
        end

        default: st <= B_END;
      endcase
    end
  end
endmodule
