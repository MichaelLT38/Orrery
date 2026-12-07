-- The check of lab 10. tools/lab.lua runs it in a copy of this folder.
--
--   1. add_spec.lua is added to the interface definition, and the definition must stay consistent.
--   2. The package orrery_pkg is generated from that definition, with the struct op_add_t.
--   3. The assembler of the definition writes the operand bytes of the test instructions.
--   4. add_unit.sv is simulated with the generated package and those bytes.

-- the instructions of the test: dst, relu, length, and whether the engine must accept them
local CASES = {
  { 1, 0, 1, true }, { 2, 0, 1, true }, { 1, 1, 2, true }, { 2, 1, 3, true }, { 1, 0, 7, true }, { 2, 0, 8, true },
  { 1, 1, 64, true }, { 2, 1, 65, true }, { 1, 0, 255, true }, { 2, 0, 256, true }, { 1, 1, 257, true },
  { 2, 1, 1000, true }, { 1, 0, 2047, true }, { 2, 0, 2048, true }, { 1, 1, 2048, true },
  { 1, 0, 0, false }, { 2, 1, 0, false }, { 1, 0, 2049, false }, { 2, 0, 4096, false }, { 1, 0, 65535, false },
  { 0, 0, 10, false }, { 3, 0, 10, false }, { 4, 1, 10, false }, { 255, 0, 10, false },
  { 1, 0, 5, true }, { 2, 1, 5, true },      -- and again after the refusals
}

return {
  title = 'An engine of your own',
  check = function(ctx)
    local O = ctx.O
    local rel = ctx.dir:sub(#ctx.root + 2)                 -- the working copy, relative to the repository

    -- 1. the entry and the definition
    local entry = ctx.load('add_spec.lua')
    if type(entry) ~= 'table' or entry.name ~= 'ADD' or entry.opcode ~= 5 then return false, 'add_spec.lua: the entry must keep name = \'ADD\' and opcode = 0x05' end
    local by_name = {}
    for _, f in ipairs(entry.fields or {}) do by_name[f.name or '?'] = f end
    for _, want in ipairs{ 'relu', 'dst', 'length' } do
      if not by_name[want] then return false, 'add_spec.lua: there is no field named ' .. want end
    end
    if by_name.relu.bits ~= 1 then return false, 'add_spec.lua: relu is one bit' end
    if (entry.doc or '') == '' or (entry.illegal or '') == '' then return false, 'add_spec.lua: doc and illegal are part of the entry: the reference is generated from them' end
    O.spit(ctx.dir .. '/spec.lua', table.concat({
      '-- the interface definition with the entry of this lab (written by the check)',
      'local S = dofile(\'spec/orrery.lua\')',
      'S.instructions[#S.instructions + 1] = dofile(\'' .. rel .. '/add_spec.lua\')',
      'return S',
    }, '\n') .. '\n')
    local out, code = O.capture('cd /d "' .. O.win(ctx.root) .. '" && "' .. O.luajit .. '" tools/gen_spec.lua --spec ' .. rel .. '/spec.lua --sv ' .. rel .. '/orrery_pkg.sv')
    if code ~= 0 then return false, 'add_spec.lua does not fit the interface definition:\n    ' .. out:gsub('%s+$', ''):gsub('\n', '\n    ') end

    -- 2. the operand bytes of the test, from the assembler
    local chunk = assert(loadfile(ctx.root .. '/spec/orrery.lua'))
    local S = chunk()
    S.instructions[#S.instructions + 1] = entry
    local lines = {}
    for _, c in ipairs(CASES) do
      local ok, bytes = pcall(S.assemble, 'ADD', { dst = c[1], relu = c[2], length = c[3] }, 'unchecked')
      if not ok then return false, 'add_spec.lua: the assembler cannot write dst = ' .. c[1] .. ', length = ' .. c[3] .. ': ' .. tostring(bytes) end
      local hex = {}
      for k = 12, 2, -1 do hex[#hex + 1] = string.format('%02x', bytes:byte(k)) end       -- operand byte 11 first
      lines[#lines + 1] = string.format('%s %d %d %d %d', table.concat(hex), c[1], c[2], c[3], c[4] and 1 or 0)
    end
    O.spit(ctx.dir .. '/cases.txt', table.concat(lines, '\n') .. '\n')

    -- 3. the engine
    local ok, message = ctx.verdict(ctx.simulate{
      top = 'tb_add',
      files = { './orrery_pkg.sv', 'rtl/npu/eng_pkg.sv', 'tb/common/eng_checks.sv', './add_unit.sv', './tb_add.sv' },
      plusargs = { '+CASES=' .. ctx.dir .. '/cases.txt' },
    })
    if not ok then return false, 'add_unit.sv: ' .. tostring(message) end
    return true, 'the definition is consistent; ' .. message
  end,
}
