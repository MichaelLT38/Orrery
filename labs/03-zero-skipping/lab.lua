-- The check of lab 3. tools/lab.lua runs it in a copy of this folder.
return {
  title = 'Skipping the zeros',
  check = function(ctx)
    -- part 1: the clock count
    local C, expected, make_layer, images = ctx.load('clocks.lua'), ctx.load('expected.lua'), ctx.load('layers.lua'), ctx.load('activations.lua')
    for seed, want in ipairs(expected.layers) do
      local v, n_in, groups = make_layer(seed)
      local got = C.layer(v, n_in, groups)
      if got ~= want then
        local nonzero = 0
        for i = 0, n_in - 1 do if v[i] ~= 0 then nonzero = nonzero + 1 end end
        return false, string.format('clocks.lua: test layer %d (%d inputs, %d of them not zero, %d groups) takes %s clocks, expected %d', seed, n_in, nonzero, groups, tostring(got), want)
      end
    end
    for k, want in ipairs(expected.images) do
      local got = C.image(images[k].x, images[k].h)
      if got ~= want then return false, string.format('clocks.lua: image %d takes %s clocks, expected %d', k, tostring(got), want) end
    end

    -- part 2: the scanner
    local ok, message = ctx.verdict(ctx.simulate{ top = 'tb_nz_scan', files = { './nz_scan.sv', './tb_nz_scan.sv' } })
    if not ok then return false, 'nz_scan.sv: ' .. tostring(message) end

    local ok2, message2 = ctx.check_answers()
    if not ok2 then return false, message2 end
    return true, #expected.images .. ' images; ' .. message .. '; ' .. message2
  end,
}
