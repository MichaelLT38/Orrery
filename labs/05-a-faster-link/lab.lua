-- The check of lab 5: the link's testbench with the PHY of this folder, at four pairs of rates.
local RUNS = {
  -- SPI clock, chip clock (MHz)
  { 10, 24 },      -- the rate asked for, with the oscillator at its nominal frequency
  { 10, 21.6 },    -- 10 % slow
  { 10, 26.4 },    -- 10 % fast
  { 1, 24 },       -- a slow PC: a bit lasts 24 clocks
}

return {
  title = 'A faster link',
  check = function(ctx)
    local files = {}
    for _, f in ipairs(ctx.O.src.link) do files[#files + 1] = (f == 'rtl/link/spi_phy.sv') and './spi_phy.sv' or f end
    files[#files + 1] = 'tb/link/tb_link.sv'
    for _, r in ipairs(RUNS) do
      local out = ctx.simulate{ top = 'tb_link', files = files, lattice = true, plusargs = { '+SCK_MHZ=' .. r[1], '+CLK_MHZ=' .. r[2] } }
      local what = string.format('SPI clock %g MHz, chip clock %g MHz', r[1], r[2])
      if ctx.plus then what = what .. ', changed by ' .. ctx.plus end
      local errors = 0
      for _ in out:gmatch('%*%* Error') do errors = errors + 1 end
      if not out:find('TB_LINK PASS', 1, true) or errors > 0 then
        local first = out:match('%*%* Error:%s*([^\r\n]*)') or out:match('TB_LINK FAIL[^\r\n]*') or 'the testbench did not finish'
        return false, string.format('%s: the link\'s testbench fails (%d error messages)\n    %s', what, errors, first)
      end
    end
    return true, #RUNS .. ' runs of the link\'s testbench, up to an SPI clock of 10 MHz'
  end,
}
