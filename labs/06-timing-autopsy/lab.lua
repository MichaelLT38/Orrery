-- The check of lab 6. tools/lab.lua runs it in a copy of this folder.
local REQUIRED_MHZ = 40.0

return {
  title = 'The autopsy of a slow path',
  check = function(ctx)
    -- the function first: a fast circuit that computes something else is worth nothing
    local ok, message = ctx.verdict(ctx.simulate{ top = 'tb_rq', files = { './rq.sv', './tb_rq.sv' } })
    if not ok then return false, 'rq.sv: ' .. tostring(message) end

    -- then the build, which takes about two minutes
    local r, why = ctx.build{ top = 'lab6_top', files = { './rq.sv', './lab6_top.sv' }, pdc = './lab6.pdc' }
    if not r then return false, why end
    local p = r.path or {}
    local where = string.format('the slowest path runs from %s to %s: %d lookup tables, %d carry steps, %d wires (%s)',
      tostring(r.path_begin), tostring(r.path_end), p.n_lut or 0, p.n_carry or 0, p.n_net or 0, r.report)
    if r.fmax < REQUIRED_MHZ then
      return false, string.format('Fmax is %.2f MHz, and %.0f MHz are required\n    %s', r.fmax, REQUIRED_MHZ, where)
    end
    return true, string.format('%s; Fmax %.2f MHz with %d logic cells and %d flip-flops\n    %s', message, r.fmax, r.lut or 0, r.reg or 0, where)
  end,
}
