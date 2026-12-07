-- Writes the constraint files of the Fomu designs: constraints/fomu_pvt_direct.pdc for top modules
-- that contain fomu_usb directly, and constraints/fomu_pvt_wrap.pdc for the wrappers (u_top/...).
--
--   luajit tools/fomu_pdc.lua
--
-- Besides pins and clocks, the files hold the four-clock paths of the USB core. The core updates
-- most of its registers only when its enable clk_gate_q is high, one clock in four
-- (rtl/fomu/usb_cdc/usb_cdc.v). A path from such a register to another one has four clocks of
-- 48 MHz. The registers listed below were checked in the core's source: every assignment to them
-- outside reset lies inside "if (clk_gate_i)". Paths that start anywhere else (the receiver's
-- sample-clock registers, the enable itself, the 24 MHz handshake) keep one clock.
--
-- Radiant expands a cell into all of its pins, and a name pattern such as endp_q* also matches the
-- lookup tables that synthesis names after a register (endp_q_RNI...). The paths therefore start
-- at the Q pins of flip-flops (*.ff_inst/Q) and end at their D and SP (enable) pins. Their reset
-- pins keep one clock. A "*" in get_pins does not cross a "/", and a pattern that matches nothing
-- makes the whole constraint invalid: map removes it with warning 1011001.
local GATED = {
  'u_ctrl_endp/*',
  'u_sie/in_req_q*', 'u_sie/in_data_ack_q*', 'u_sie/delay_cnt_q*', 'u_sie/out_err_q*', 'u_sie/out_eop_q*',
  'u_sie/phy_state_q*', 'u_sie/pid_q*', 'u_sie/addr_q*', 'u_sie/endp_q*', 'u_sie/data_q*', 'u_sie/crc16_q*',
  'u_sie/in_toggle_q*', 'u_sie/out_toggle_q*', 'u_sie/in_zlp_q*', 'u_sie/in_byte_q*',
  'u_sie/u_phy_rx/cnt_q*', 'u_sie/u_phy_rx/state_q*', 'u_sie/u_phy_rx/dp_pu_q*', 'u_sie/u_phy_rx/bus_reset_q*',
  'u_sie/u_phy_rx/rx_valid_qq*', 'u_sie/u_phy_rx/rx_err_qq*', 'u_sie/u_phy_rx/rx_eop_qq*',
  'u_sie/u_phy_tx/*',
  'BULK/u_in_fifo/in_first_q*', 'BULK/u_in_fifo/*in_fifo_q*', 'BULK/u_in_fifo/*in_last_q*',
  'BULK/u_out_fifo/out_fifo_q*', 'BULK/u_out_fifo/out_last_q*', 'BULK/u_out_fifo/out_nak_q*', 'BULK/u_out_fifo/*out_first_q*',
}

local function pdc(prefix)
  local core = prefix .. 'u_usb/u_cdc/'
  local from, to = {}, {}
  for _, g in ipairs(GATED) do
    local p = core .. g:gsub('^BULK/', 'u_bulk_endps?0?.u_bulk_endp/')
    from[#from + 1] = p .. '.ff_inst/Q'
    to[#to + 1] = p .. '.ff_inst/D'
    to[#to + 1] = p .. '.ff_inst/SP'
  end
  local function list(t) return '{\n  ' .. table.concat(t, '\n  ') .. '\n}' end
  return table.concat({
    '# Fomu PVT (iCE40UP5K-UWG30). Written by tools/fomu_pdc.lua; edit that file, not this one.',
    '# Pins from the Fomu project\'s fomu-pvt.pcf (im-tomu/fomu-workshop).',
    'ldc_set_location -site {F4} [get_ports clki]',
    'ldc_set_location -site {A1} [get_ports usb_dp]',
    'ldc_set_location -site {A2} [get_ports usb_dn]',
    'ldc_set_location -site {A4} [get_ports usb_dp_pu]',
    'ldc_set_location -site {A5} [get_ports rgb0]',
    'ldc_set_location -site {B5} [get_ports rgb1]',
    'ldc_set_location -site {C5} [get_ports rgb2]',
    '# The 48 MHz crystal oscillator, and the design\'s clock at half of it. A crystal needs no margin',
    '# for tolerance, unlike the internal oscillator of the UPduino designs.',
    'create_clock -name {clk48} -period 20.833 [get_ports clki]',
    'create_clock -name {clk24} -period 41.667 [get_nets ' .. prefix .. 'clk24]',
    'set_clock_groups -asynchronous -group [get_clocks clk48] -group [get_clocks clk24]',
    '# The USB core\'s registers that change only on its enable: four clocks between them (tools/fomu_pdc.lua)',
    'set_multicycle_path -setup -from [get_pins ' .. list(from) .. '] -to [get_pins ' .. list(to) .. '] 4',
    'set_multicycle_path -hold -from [get_pins ' .. list(from) .. '] -to [get_pins ' .. list(to) .. '] 3',
    '',
  }, '\n')
end

local function write(path, text) local f = assert(io.open(path, 'wb')); f:write(text); f:close(); print('written ' .. path) end
write('constraints/fomu_pvt_direct.pdc', pdc(''))
write('constraints/fomu_pvt_wrap.pdc', pdc('u_top/'))
