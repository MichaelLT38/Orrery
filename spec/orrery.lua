-- Orrery interface definition, contract version 2.0.
--
-- This file is the only place where the host link, the address map, the registers, the
-- instruction set and the flash image header are defined. Everything else is generated from it
-- or loads it:
--   tools/gen_spec.lua   writes rtl/pkg/orrery_pkg.sv and docs/spec/reference.md
--   Lua host code        loads this file directly (require 'spec.orrery')
-- To change the interface, edit this file and run:  luajit tools/gen_spec.lua
--
-- Conventions
--   * Every multi-byte value is little-endian: on the link, in memories, in instructions,
--     in registers and in file headers.
--   * Bit ranges are { high, low }. A single bit is { n, n }.
--   * Sizes are in bytes unless a field says otherwise.
local S = {}

S.name    = 'Orrery'
S.version = { major = 2, minor = 1 }

-- ---------------------------------------------------------------------------------------------
-- Host link
-- ---------------------------------------------------------------------------------------------
-- The link is SPI mode 0 without a chip select (the board's chip-select line belongs to the
-- flash). The FPGA finds the start of a frame by hunting for a two-byte sync word at any bit
-- offset.
--
--   frame (PC to FPGA):   sync[2]  cmd  len  payload[len]  crc
--   reply (FPGA to PC):   marker   cmd  len  body[len]     crc
--
-- The CRC covers cmd, len and the payload or body.
S.link = {
  sync       = { 0xA5, 0xC3 },
  marker     = 0x5A,
  idle       = 0xFF,          -- what the PC reads when the FPGA has nothing to send
  max_len    = 255,
  crc        = { bits = 8, poly = 0x07, init = 0x00, doc = 'CRC-8, x^8 + x^2 + x + 1, MSB first, no reflection, no final XOR' },
  addr_bytes = 3,
}

S.commands = {
  { name = 'ECHO',  code = 0x01, payload = 'any bytes', reply = 'the same bytes',
    doc = 'Link test and throughput measurement.' },
  { name = 'WRITE', code = 0x10, payload = 'addr[3], data[1..252]', reply = 'empty',
    doc = 'Write bytes starting at addr. The address increments by one per byte.' },
  { name = 'READ',  code = 0x11, payload = 'addr[3], count[1]', reply = 'count bytes',
    doc = 'Read count bytes (1..255) starting at addr.' },
  { name = 'RUN',   code = 0x20, payload = 'pc[1], flags[1]', reply = 'RESULT[4], CYCLES[4]',
    doc = 'Run the stored program from instruction pc. The reply is sent when the program halts; '
       .. 'the PC keeps clocking (other frames or idle bytes) until it arrives. One further RUN may '
       .. 'wait in a queue; replies keep RUN order.' },
  { name = 'ERR',   code = 0xEE, payload = '(reply only)', reply = 'error code[1]',
    doc = 'Sent instead of the normal reply when a frame is refused.' },
}

S.run_flags = {
  { name = 'bank', bits = { 0, 0 }, doc = 'Input staging bank that buffer id 3 reads during this RUN.' },
}

S.errors = {
  { name = 'NONE',    code = 0, doc = 'No error.' },
  { name = 'CRC',     code = 1, doc = 'The frame checksum did not match. A WRITE may have stored bytes; send it again.' },
  { name = 'COMMAND', code = 2, doc = 'Unknown command code.' },
  { name = 'BUSY',    code = 3, doc = 'Refused while a program runs: a WRITE outside the staging region, a READ outside the registers, or a RUN when the queue is full.' },
  { name = 'ADDRESS', code = 4, doc = 'An access that does not lie inside one region of this bitstream, a write to a read-only region or a read of a write-only one, a register access that does not start at a multiple of 4, a start pc above 31, or a payload of the wrong length.' },
}

-- ---------------------------------------------------------------------------------------------
-- Address map
-- ---------------------------------------------------------------------------------------------
-- One flat 24-bit byte address space. Bits [20:17] select the region, so each region starts at a
-- multiple of 0x20000 and the decoder is a 4-bit compare.
--   access:  rw = host read and write, ro = host read only, wo = host write only
--   live:    true if the host may access the region while a program runs
S.region_shift = 17
S.regions = {
  { name = 'WEIGHTS', id = 0, size = 131072, access = 'rw', word = 8,
    doc = 'Weight memory, 16,384 rows of 64 bits. Row = offset / 8; byte k of a row is lane k.' },
  { name = 'ACT_A',   id = 1, size = 2048,   access = 'rw',
    doc = 'Activation buffer A (buffer id 1), signed 8-bit values.' },
  { name = 'ACT_B',   id = 2, size = 2048,   access = 'rw',
    doc = 'Activation buffer B (buffer id 2).' },
  { name = 'STAGE',   id = 3, size = 2048,   access = 'wo', live = true,
    doc = 'Input staging (buffer id 3): two banks of 1,024 bytes. The PC fills one bank while a program reads the other. Writing into the bank that a running program reads can give the program wrong input bytes.' },
  { name = 'PARAMS',  id = 4, size = 2048,   access = 'rw', word = 4,
    doc = 'Per-output parameters, 512 signed 32-bit words: accumulator start values for MATVEC and CONV, thresholds and output biases for BNN.' },
  { name = 'TRACE',   id = 5, size = 1024,   access = 'ro', word = 4,
    doc = 'Trace memory, 256 signed 32-bit words written by the engines: the final accumulators of the first 256 outputs of a layer (MATVEC), scores (BNN, LUT network).' },
  { name = 'PROGRAM', id = 6, size = 512,    access = 'rw', word = 16,
    doc = 'Program memory, 32 instructions of 16 bytes.' },
  { name = 'BITS',    id = 7, size = 256,    access = 'rw', word = 8,
    doc = 'Bit buffers X0 and X1 for binary activations: 2 x 16 rows of 64 bits. Write whole rows, bytes 0..7 in order.' },
  { name = 'REGS',    id = 8, size = 128,    access = 'rw', word = 4, live = true,
    doc = 'Registers (next table). Only CONTROL is writable. An access starts at a multiple of 4: a whole word is captured when its first byte is read, so a running counter is never seen half-updated.' },
}

-- Buffer ids used in instructions.
S.buffers = {
  { name = 'A',     id = 1, doc = 'Activation buffer A.' },
  { name = 'B',     id = 2, doc = 'Activation buffer B.' },
  { name = 'STAGE', id = 3, doc = 'Input staging, the bank named by the RUN flags. Read only.' },
}

-- ---------------------------------------------------------------------------------------------
-- Registers (region REGS, 32-bit words, offset in bytes)
-- ---------------------------------------------------------------------------------------------
S.registers = {
  { name = 'ID', offset = 0x00, access = 'ro', doc = 'The ASCII bytes "ORRY". Reads as 0x5952524F.',
    value = 0x5952524F },
  { name = 'VERSION', offset = 0x04, access = 'ro', doc = 'Contract version implemented by this bitstream.',
    fields = {
      { name = 'minor', bits = { 7, 0 } },
      { name = 'major', bits = { 15, 8 } },
    } },
  { name = 'CAPS', offset = 0x08, access = 'ro', doc = 'What this bitstream contains.',
    fields = {
      { name = 'matvec',   bits = { 0, 0 },   doc = 'INT8 matrix-vector engine.' },
      { name = 'conv',     bits = { 1, 1 },   doc = '3x3 convolution engine.' },
      { name = 'bnn',      bits = { 2, 2 },   doc = 'XNOR-popcount engine.' },
      { name = 'lutnet',   bits = { 3, 3 },   doc = 'LUT network (fixed circuit, no program). Its input goes to BITS: the rectangle of the image that the network reads, row by row, one bit per pixel. The rectangle is in the model manifest (in_row0, in_col0, in_rows, in_cols).' },
      { name = 'dual',     bits = { 4, 4 },   doc = 'Processing elements are MAC16s in dual 8x8 mode (two images per pass).' },
      { name = 'stage',    bits = { 5, 5 },   doc = 'Input staging region present.' },
      { name = 'boot',     bits = { 6, 6 },   doc = 'Boot loader: the model is read from flash at power-up.' },
      { name = 'pes',      bits = { 11, 8 },  doc = 'Number of processing elements.' },
      { name = 'acc_bits', bits = { 21, 16 }, doc = 'Accumulator width in bits, minus one.' },
    } },
  { name = 'STATUS', offset = 0x0C, access = 'ro', doc = 'Current state.',
    fields = {
      { name = 'boot',     bits = { 1, 0 }, doc = '0 = loading, 1 = model loaded from flash, 2 = no usable model in flash (no image, another contract version, or a model that needs wider accumulators), 3 = no boot loader.' },
      { name = 'led',      bits = { 3, 2 }, doc = 'Activity light: 0 = idle, 1 = working, 2 = result ready.' },
      { name = 'running',  bits = { 4, 4 }, doc = 'A program is running.' },
      { name = 'queued',   bits = { 5, 5 }, doc = 'A RUN is waiting in the queue.' },
      { name = 'error',    bits = { 15, 8 }, doc = 'Code of the most recent ERR reply.' },
    } },
  { name = 'SELFTEST', offset = 0x10, access = 'ro', doc = 'Power-up self test (boot loader only).',
    fields = {
      { name = 'passed', bits = { 15, 0 },  doc = 'Test images whose prediction matched the stored one.' },
      { name = 'total',  bits = { 31, 16 }, doc = 'Test images in the flash image.' },
    } },
  { name = 'RESULT',     offset = 0x14, access = 'ro', doc = 'Result of the last program. Each instruction that produces a result shifts the previous one up 16 bits, so two ARGMAX instructions give { first, second }. A program that did not reach a HALT leaves one of the codes listed below.' },
  { name = 'CYCLES',     offset = 0x18, access = 'ro', doc = 'Clock cycles the last program took.' },
  { name = 'UPTIME',     offset = 0x1C, access = 'ro', doc = 'Free-running clock counter. Wraps.' },
  { name = 'RUNS',       offset = 0x20, access = 'ro', doc = 'Programs completed.' },
  { name = 'SEQ_BUSY',   offset = 0x24, access = 'ro', doc = 'Clocks spent with a program running.' },
  { name = 'ENG_BUSY',   offset = 0x28, access = 'ro', doc = 'Clocks spent with an engine running.' },
  { name = 'ENG_ISSUE',  offset = 0x2C, access = 'ro', doc = 'Clocks in which the processing elements were given operands. ENG_ISSUE / ENG_BUSY is the utilisation.' },
  { name = 'LINK_RX',    offset = 0x30, access = 'ro', doc = 'Link bytes received.' },
  { name = 'LINK_TX',    offset = 0x34, access = 'ro', doc = 'Link bytes sent.' },
  { name = 'LINK_FRAMES', offset = 0x38, access = 'ro', doc = 'Frames and errors.',
    fields = {
      { name = 'frames', bits = { 15, 0 },  doc = 'Frames accepted.' },
      { name = 'errors', bits = { 31, 16 }, doc = 'Frames refused (ERR replies).' },
    } },
  { name = 'CONTROL', offset = 0x40, access = 'rw', doc = 'The only writable register.',
    fields = {
      { name = 'led_rgb',      bits = { 2, 0 }, doc = 'Idle colour of the status light: bit 0 red, bit 1 green, bit 2 blue.' },
      { name = 'reboot',       bits = { 3, 3 }, doc = 'Write 1 to start the boot loader of the board, which can then load another design (contract 2.1). A design for the Fomu warm-boots Foboot about 10 ms after the write, so that the reply to the write still reaches the PC. The designs for the UPduino ignore the bit.' },
    } },
}

-- RESULT after a program that did not end at a HALT. No program can produce these values by
-- itself: an engine's result is 16 bits, and a program holds at most 32 instructions.
S.results = {
  { name = 'BAD_OPCODE',  value = 0xFFFFFFFF, doc = 'An opcode that is not defined, or whose engine this bitstream does not contain.' },
  { name = 'NO_HALT',     value = 0xFFFFFFFE, doc = '32 instructions were executed without a HALT.' },
  { name = 'BAD_OPERAND', value = 0xFFFFFFFD, doc = 'An engine refused its operands (see "illegal" under each instruction). Nothing was written by that instruction.' },
}

-- ---------------------------------------------------------------------------------------------
-- Instruction set
-- ---------------------------------------------------------------------------------------------
-- An instruction is 16 bytes. Byte 0 is the opcode. Operand bytes sit at the same position in
-- every instruction that has them: flags at 1, source at 2, destination at 3, shift at 4, sizes
-- at 5..6, weight row at 7..8, a count at 9, parameter index at 10..11. Bytes 12..15 are reserved
-- and must be zero.
--   field = { name, byte (first byte), bits (width), doc }
--
-- Two kinds of limits apply to the operands.
--   illegal   what the engine refuses (RESULT = BAD_OPERAND, nothing written). An engine refuses
--             every operand that is out of range by itself, which costs a comparison.
--   limits    conditions on a product of operands, such as rows per neuron times neurons. An
--             engine would need a multiplier to test them, so S.assemble tests them (the function
--             `check` returns a message, or nil). In a program that was not assembled and breaks
--             one of them, addresses wrap inside the memory concerned: the result is wrong, and
--             nothing outside that memory is touched.
local WEIGHT_ROWS = 16384
S.instr_bytes = 16
S.instructions = {
  { name = 'HALT', opcode = 0x00, engine = 'sequencer',
    doc = 'Stop. The RUN reply is sent.', fields = {} },

  { name = 'MATVEC', opcode = 0x01, engine = 'matvec',
    doc = 'One fully connected layer on the processing elements, eight outputs at a time: '
       .. 'acc = param + sum(w * x); y = saturate8(acc >> shift); optional ReLU.',
    illegal = 'n_groups = 0; shift above 31; param_base + 8 * n_groups above 512; w_row above 16383; n_in above 2048, or above 1024 with dual or with src = 3; dual without CAPS.dual; and, unless dual is set, a src other than 1, 2 or 3 (3 needs CAPS.stage), a dst other than 1 or 2, or src = dst.',
    limits = 'w_row + n_groups * n_in at most 16384 (the weight rows of the layer lie inside the weight memory).',
    check = function(f)
      if f.w_row + f.n_groups * f.n_in > WEIGHT_ROWS then return 'the weight rows of the layer end past the weight memory' end
    end,
    fields = {
      { name = 'relu',       byte = 1,  bit = 0, bits = 1,  doc = 'Apply ReLU after saturation.' },
      { name = 'dual',       byte = 1,  bit = 1, bits = 1,  doc = 'Two images per pass (needs CAPS.dual): image 1 in buffer A, image 2 in buffer B, same addresses. src and dst are ignored.' },
      { name = 'acc16',      byte = 1,  bit = 2, bits = 1,  doc = 'Requantize the accumulator modulo 2^16, to show what 16-bit accumulators would do.' },
      { name = 'flip',       byte = 1,  bit = 3, bits = 1,  doc = 'Dual mode: 0 = read offset 0 and write offset 1024 of each buffer, 1 = the reverse.' },
      { name = 'src',        byte = 2,  bits = 8,  doc = 'Source buffer id.' },
      { name = 'dst',        byte = 3,  bits = 8,  doc = 'Destination buffer id.' },
      { name = 'shift',      byte = 4,  bits = 8,  doc = 'Right shift, 0..31.' },
      { name = 'n_in',       byte = 5,  bits = 16, doc = 'Inputs per output.' },
      { name = 'w_row',      byte = 7,  bits = 16, doc = 'First weight row. Rows of consecutive groups follow each other.' },
      { name = 'n_groups',   byte = 9,  bits = 8,  doc = 'Groups of eight outputs.' },
      { name = 'param_base', byte = 10, bits = 16, doc = 'Index of the first accumulator start value in PARAMS.' },
    } },

  { name = 'ARGMAX', opcode = 0x02, engine = 'argmax',
    doc = 'Index of the largest signed 8-bit value in a buffer. The lowest index wins a tie.',
    illegal = 'length = 0 or above 2048; a src other than 1 or 2.',
    fields = {
      { name = 'src',    byte = 2, bits = 8,  doc = 'Buffer id.' },
      { name = 'length', byte = 5, bits = 16, doc = 'Number of values.' },
    } },

  { name = 'BNN', opcode = 0x03, engine = 'xnor',
    doc = 'One binarized layer: popcount of XNOR(weights, inputs) per neuron. Thresholds and biases are signed 16-bit values in the low half of their parameter words.',
    illegal = 'rows = 0 or above 16; n_out = 0; param_base + n_out above 512; w_row above 16383; src or dst above 1; a hidden layer with src = dst; an output layer with n_out above 256.',
    limits = 'w_row + n_out * rows at most 16384 (the weight rows of the layer lie inside the weight memory).',
    check = function(f)
      if f.w_row + f.n_out * f.rows > WEIGHT_ROWS then return 'the weight rows of the layer end past the weight memory' end
    end,
    fields = {
      { name = 'out_layer',  byte = 1,  bit = 0, bits = 1, doc = '0 = hidden layer (bit = popcount >= threshold, written to a bit buffer); 1 = output layer (score = 2 * popcount + bias, written to TRACE; the result is the argmax).' },
      { name = 'src',        byte = 2,  bits = 8,  doc = 'Source bit buffer, 0 or 1.' },
      { name = 'dst',        byte = 3,  bits = 8,  doc = 'Destination bit buffer, 0 or 1.' },
      { name = 'rows',       byte = 4,  bits = 8,  doc = '64-bit rows per neuron.' },
      { name = 'n_out',      byte = 5,  bits = 16, doc = 'Neurons.' },
      { name = 'w_row',      byte = 7,  bits = 16, doc = 'First weight row.' },
      { name = 'param_base', byte = 10, bits = 16, doc = 'Index of the first threshold or bias in PARAMS.' },
    } },

  { name = 'CONV', opcode = 0x04, engine = 'conv',
    doc = '3x3 convolution, one input channel, eight output channels, no padding; then requantize, '
       .. 'optional ReLU and optional 2x2 max-pool. Output is height x width x 8 values, channel last.',
    illegal = 'in_w below 3 or above 32; in_h below 3 or above 63; with pool, an odd in_w or in_h; shift above 31; param_base above 504; w_row above 16375; a src other than 1, 2 or 3 (3 needs CAPS.stage); a dst other than 1 or 2; src = dst.',
    limits = 'The output, (in_h - 2) * (in_w - 2) * 8 bytes or a quarter of that with pool, at most 2048 (it fits the destination buffer). With src = 3, in_w * in_h at most 1024 (the input fits a staging bank).',
    check = function(f)
      local out = (f.in_h - 2) * (f.in_w - 2) * 8
      if f.pool == 1 then out = out / 4 end
      if out > 2048 then return string.format('the output of %d bytes does not fit the destination buffer of 2048', out) end
      if f.src == 3 and f.in_w * f.in_h > 1024 then return 'the input does not fit a staging bank of 1024 bytes' end
    end,
    fields = {
      { name = 'relu',       byte = 1,  bit = 0, bits = 1, doc = 'Apply ReLU.' },
      { name = 'pool',       byte = 1,  bit = 1, bits = 1, doc = '2x2 max-pool.' },
      { name = 'src',        byte = 2,  bits = 8,  doc = 'Source buffer id.' },
      { name = 'dst',        byte = 3,  bits = 8,  doc = 'Destination buffer id.' },
      { name = 'shift',      byte = 4,  bits = 8,  doc = 'Right shift, 0..31.' },
      { name = 'in_w',       byte = 5,  bits = 8,  doc = 'Input width.' },
      { name = 'in_h',       byte = 6,  bits = 8,  doc = 'Input height.' },
      { name = 'w_row',      byte = 7,  bits = 16, doc = 'First of nine weight rows; row t, lane c holds weight t of channel c.' },
      { name = 'param_base', byte = 10, bits = 16, doc = 'Index of the first of eight accumulator start values in PARAMS.' },
    } },
}

-- ---------------------------------------------------------------------------------------------
-- Flash model image (read by the boot loader at power-up)
-- ---------------------------------------------------------------------------------------------
-- A 32-byte header, then the sections in this order: weights, parameters, program, then n_test
-- records of { image[image_bytes], expected result[1] }.
S.flash = {
  base  = 0x100000,
  magic = 'ORRM',
  header = {
    { name = 'magic',       offset = 0,  bytes = 4, doc = 'The ASCII bytes "ORRM".' },
    { name = 'version',     offset = 4,  bytes = 2, doc = 'Contract version: minor, major.' },
    { name = 'acc_bits',    offset = 6,  bytes = 1, doc = 'Accumulator width this model needs, in bits.' },
    { name = 'reserved0',   offset = 7,  bytes = 1, doc = 'Zero.' },
    { name = 'weights_len', offset = 8,  bytes = 4, doc = 'Bytes written to WEIGHTS from offset 0.' },
    { name = 'params_len',  offset = 12, bytes = 4, doc = 'Bytes written to PARAMS from offset 0.' },
    { name = 'program_len', offset = 16, bytes = 4, doc = 'Bytes written to PROGRAM from offset 0.' },
    { name = 'n_test',      offset = 20, bytes = 4, doc = 'Self-test records that follow the program.' },
    { name = 'image_bytes', offset = 24, bytes = 4, doc = 'Bytes per test image.' },
    { name = 'reserved1',   offset = 28, bytes = 4, doc = 'Zero.' },
  },
}

-- ---------------------------------------------------------------------------------------------
-- Helpers shared by the generator and the host code
-- ---------------------------------------------------------------------------------------------
function S.region_base(r) return r.id * 2 ^ S.region_shift end

function S.find(list, name)
  for _, e in ipairs(list) do if e.name == name then return e end end
  error('spec: no entry named ' .. tostring(name))
end

-- CRC over a Lua string or a table of byte values; returns the 8-bit checksum.
function S.crc8(data)
  local bit = require 'bit'
  local crc, poly = S.link.crc.init, S.link.crc.poly
  local n = type(data) == 'string' and #data or #data
  for i = 1, n do
    local b = type(data) == 'string' and data:byte(i) or data[i]
    crc = bit.bxor(crc, b)
    for _ = 1, 8 do
      if bit.band(crc, 0x80) ~= 0 then crc = bit.band(bit.bxor(bit.lshift(crc, 1), poly), 0xFF)
      else crc = bit.band(bit.lshift(crc, 1), 0xFF) end
    end
  end
  return crc
end

-- Byte address of an offset inside a named region.
function S.addr(region, offset)
  return S.region_base(S.find(S.regions, region)) + (offset or 0)
end

-- A little-endian value of `n` bytes as a string.
function S.le(value, n)
  local t = {}
  for k = 1, n do t[k] = string.char(value % 256); value = math.floor(value / 256) end
  return table.concat(t)
end

-- One instruction as a 16-byte string: S.assemble('MATVEC', { relu = 1, src = 1, ... }).
-- Fields that are left out are zero. Unknown field names, values that do not fit their field and
-- operands that break the instruction's `limits` are errors. S.assemble(name, fields, 'unchecked')
-- skips the limits: for a test that wants to see what the hardware does with such a program.
function S.assemble(name, fields, unchecked)
  local ins = S.find(S.instructions, name)
  local bytes = {}
  for k = 0, S.instr_bytes - 1 do bytes[k] = 0 end
  bytes[0] = ins.opcode
  local known, value = {}, {}
  for _, f in ipairs(ins.fields) do
    known[f.name] = true
    local v = (fields or {})[f.name] or 0
    if v == true then v = 1 elseif v == false then v = 0 end
    value[f.name] = v
    assert(v >= 0 and v < 2 ^ f.bits and v == math.floor(v), string.format('%s.%s = %s does not fit in %d bits', name, f.name, tostring(v), f.bits))
    local pos = 8 * f.byte + (f.bit or 0)                  -- bit position inside the instruction
    for b = 0, f.bits - 1 do
      if math.floor(v / 2 ^ b) % 2 == 1 then
        local k, bitn = math.floor((pos + b) / 8), (pos + b) % 8
        bytes[k] = bytes[k] + 2 ^ bitn
      end
    end
  end
  for k in pairs(fields or {}) do assert(known[k], name .. ' has no field named ' .. tostring(k)) end
  if ins.check and unchecked ~= 'unchecked' then
    local why = ins.check(value)
    if why then error(name .. ': ' .. why, 2) end
  end
  local t = {}
  for k = 0, S.instr_bytes - 1 do t[k + 1] = string.char(bytes[k]) end
  return table.concat(t)
end

-- The 32-byte header of a flash model image: S.flash_header{ acc_bits = 22, weights_len = ..., ... }.
function S.flash_header(values)
  local t = {}
  for _, h in ipairs(S.flash.header) do
    if h.name == 'magic' then t[#t + 1] = S.flash.magic
    elseif h.name == 'version' then t[#t + 1] = string.char(S.version.minor, S.version.major)
    else t[#t + 1] = S.le(values[h.name] or 0, h.bytes) end
  end
  return table.concat(t)
end

-- Checks that the definition is consistent. Returns true, or false and a list of problems.
function S.validate()
  local bad = {}
  local function chk(c, msg) if not c then bad[#bad + 1] = msg end end
  -- field names become SystemVerilog struct members
  local reserved = {}
  for w in ('input output inout wire reg logic bit int module begin end case default function task ' ..
            'packed struct enum type signed unsigned priority unique static automatic'):gmatch('%S+') do reserved[w] = true end
  local function chk_name(n, where) chk(n:match('^[a-z][a-z0-9_]*$') and not reserved[n], 'unusable field name ' .. where .. '.' .. n) end
  for _, r in ipairs(S.registers) do for _, f in ipairs(r.fields or {}) do chk_name(f.name, r.name) end end
  for _, ins in ipairs(S.instructions) do for _, f in ipairs(ins.fields) do chk_name(f.name, ins.name) end end
  local seen = {}
  for _, r in ipairs(S.regions) do
    chk(not seen[r.id], 'region id used twice: ' .. r.id); seen[r.id] = true
    chk(r.size <= 2 ^ S.region_shift, 'region larger than its slot: ' .. r.name)
  end
  seen = {}
  for _, r in ipairs(S.registers) do
    chk(r.offset % 4 == 0, 'register not word aligned: ' .. r.name)
    chk(not seen[r.offset], 'register offset used twice: ' .. r.name); seen[r.offset] = true
    chk(r.offset + 4 <= S.find(S.regions, 'REGS').size, 'register outside REGS: ' .. r.name)
    local used = {}
    for _, f in ipairs(r.fields or {}) do
      chk(f.bits[1] >= f.bits[2] and f.bits[1] <= 31, 'bad bit range: ' .. r.name .. '.' .. f.name)
      for b = f.bits[2], f.bits[1] do
        chk(not used[b], 'overlapping fields in ' .. r.name .. ' at bit ' .. b); used[b] = true
      end
    end
  end
  seen = {}
  for _, ins in ipairs(S.instructions) do
    chk(not seen[ins.opcode], 'opcode used twice: ' .. ins.name); seen[ins.opcode] = true
    local used = {}
    for _, f in ipairs(ins.fields) do
      local lo = 8 * f.byte + (f.bit or 0)
      chk(f.byte >= 1 and lo + f.bits <= 8 * 12, 'field outside operand bytes 1..11: ' .. ins.name .. '.' .. f.name)
      for b = lo, lo + f.bits - 1 do
        chk(not used[b], 'overlapping fields in ' .. ins.name .. ' at bit ' .. b); used[b] = true
      end
    end
  end
  local pos = 0
  for _, h in ipairs(S.flash.header) do
    chk(h.offset == pos, 'flash header gap or overlap at ' .. h.name); pos = pos + h.bytes
  end
  chk(pos == 32, 'flash header is not 32 bytes')
  -- the assembler's limits: each accepts a legal instruction and refuses one that breaks it
  local function refused(name, fields) return not pcall(S.assemble, name, fields) end
  chk(not refused('MATVEC', { src = 1, dst = 2, n_in = 784, n_groups = 8 }), 'MATVEC: a legal layer is refused')
  chk(refused('MATVEC', { src = 1, dst = 2, n_in = 2048, n_groups = 8, w_row = 1 }), 'MATVEC: weight rows past the memory are accepted')
  chk(not refused('BNN', { dst = 1, rows = 13, n_out = 256, w_row = 8192 }), 'BNN: a legal layer is refused')
  chk(refused('BNN', { dst = 1, rows = 16, n_out = 512, w_row = 8193 }), 'BNN: weight rows past the memory are accepted')
  chk(not refused('CONV', { src = 1, dst = 2, pool = 1, in_w = 28, in_h = 28 }), 'CONV: a legal layer is refused')
  chk(refused('CONV', { src = 1, dst = 2, in_w = 28, in_h = 28 }), 'CONV: an output larger than the buffer is accepted')
  chk(refused('CONV', { src = 3, dst = 2, pool = 1, in_w = 32, in_h = 34 }), 'CONV: an input larger than a staging bank is accepted')
  chk(pcall(S.assemble, 'CONV', { src = 1, dst = 2, in_w = 28, in_h = 28 }, 'unchecked'), 'assemble: "unchecked" does not skip the limits')
  return #bad == 0, bad
end

return S
