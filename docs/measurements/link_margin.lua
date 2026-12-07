-- Which SPI clock rates the link accepts, in simulation: written by tools/link_margin.lua.
-- sck_mhz: the PC's SPI clock. clk_mhz: the chip's clock. pass: tb_link passed without an error.
return {
  date = "2026-11-27",
  rows = {
    { sck_mhz = 3, clk_mhz = 21.6, pass = true },
    { sck_mhz = 3, clk_mhz = 24, pass = true },
    { sck_mhz = 3, clk_mhz = 26.4, pass = true },
    { sck_mhz = 5, clk_mhz = 21.6, pass = true },
    { sck_mhz = 5, clk_mhz = 24, pass = true },
    { sck_mhz = 5, clk_mhz = 26.4, pass = true },
    { sck_mhz = 6, clk_mhz = 21.6, pass = true },
    { sck_mhz = 6, clk_mhz = 24, pass = true },
    { sck_mhz = 6, clk_mhz = 26.4, pass = true },
    { sck_mhz = 7.5, clk_mhz = 21.6, pass = false },
    { sck_mhz = 7.5, clk_mhz = 24, pass = true },
    { sck_mhz = 7.5, clk_mhz = 26.4, pass = true },
    { sck_mhz = 10, clk_mhz = 21.6, pass = false },
    { sck_mhz = 10, clk_mhz = 24, pass = false },
    { sck_mhz = 10, clk_mhz = 26.4, pass = false },
  },
}
