-- The check of lab 2. tools/lab.lua runs it in a copy of this folder.
return {
  title = 'Rescaling with a fixed-point multiplier',
  check = function(ctx)
    -- No multiplication operator. The module is searched without its comments and without the
    -- three places where SystemVerilog writes a star that does not multiply: the sensitivity
    -- list @(*) or @*, an attribute (* ... *), and the port connection .*
    local f = assert(io.open(ctx.dir .. '/rescale_fp.sv', 'r'))
    local text = f:read('*a'); f:close()
    text = text:gsub('/%*.-%*/', ''):gsub('//[^\n]*', '')
    text = text:gsub('@%s*%(%s*%*%s*%)', ''):gsub('@%s*%*', ''):gsub('%(%*.-%*%)', ''):gsub('%.%*', '')
    if text:find('*', 1, true) then return false, 'rescale_fp.sv contains the operator *' end

    local ok, message = ctx.verdict(ctx.simulate{ top = 'tb_rescale_fp', files = { './rescale_fp.sv', './tb_rescale_fp.sv' } })
    if not ok then return false, message end

    local ok2, message2 = ctx.check_answers()
    if not ok2 then return false, message2 end
    return true, message .. '; ' .. message2
  end,
}
