-- How fast may the PC clock the link? Runs the link's testbench (tb/link/tb_link.sv) at the SPI
-- rates that the FT232H offers, with the chip's oscillator 10 % slow, nominal and 10 % fast, and
-- records which combinations pass.
--
--   luajit tools/link_margin.lua [--out docs/measurements/link_margin.lua]
--
-- The link samples the PC's clock with its own. The number that decides is therefore how many
-- chip clocks one SPI bit lasts. The simulation has no pin or cable delays, so the rate at which
-- it starts to fail is an upper limit for the board. tools/manual_facts.lua turns the record into
-- a table of the manual. About two minutes. Needs Questa; do not run it beside another simulation.
local O = dofile((arg[0]:gsub('[^/\\]+$', '')) .. 'orrery.lua')
local opts = O.args(arg, { out = true })
local out_path = opts.out or (O.root .. '/docs/measurements/link_margin.lua')

local SCK = { 3, 5, 6, 7.5, 10 }          -- 60 MHz / (2 (1 + divisor)) for divisors 9, 5, 4, 3, 2
local CLK = { 21.6, 24, 26.4 }
local files = O.join(O.src.link, { 'tb/link/tb_link.sv' })
local rows = {}
for _, sck in ipairs(SCK) do
  for _, clk in ipairs(CLK) do
    local text = O.simulate{ top = 'tb_link', name = 'tb_link_margin', files = files, lattice = true,
                             plusargs = { '+SCK_MHZ=' .. sck, '+CLK_MHZ=' .. clk } }
    local pass = text:find('TB_LINK PASS', 1, true) ~= nil and not text:find('** Error', 1, true)
    rows[#rows + 1] = { sck = sck, clk = clk, pass = pass }
    print(string.format('SPI clock %4.1f MHz, chip clock %4.1f MHz, %.2f clocks per bit: %s', sck, clk, clk / sck, pass and 'pass' or 'FAIL'))
    io.stdout:flush()
  end
end

local t = { '-- Which SPI clock rates the link accepts, in simulation: written by tools/link_margin.lua.',
            '-- sck_mhz: the PC\'s SPI clock. clk_mhz: the chip\'s clock. pass: tb_link passed without an error.',
            'return {', string.format('  date = %q,', os.date('%Y-%m-%d')), '  rows = {' }
for _, r in ipairs(rows) do
  t[#t + 1] = string.format('    { sck_mhz = %s, clk_mhz = %s, pass = %s },', r.sck, r.clk, tostring(r.pass))
end
t[#t + 1] = '  },'; t[#t + 1] = '}'
O.spit(out_path, table.concat(t, '\n') .. '\n')
print('recorded in ' .. out_path)
