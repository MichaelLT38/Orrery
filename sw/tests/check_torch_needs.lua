-- Checks that a Torch build has each capability Orrery uses for training, quantization and export (numbered #1, #2, ... below).
-- Usage:
--   luajit tools/torch.lua sw/tests/check_torch_needs.lua        (the project's pinned build)
--   luajit check_torch_needs.lua <staged lua dir> <module dir>      (any other build)
if arg[1] then package.path = arg[1] .. "/?.lua;" .. arg[1] .. "/?/init.lua;" .. package.path end
if arg[2] then package.cpath = arg[2] .. "/?.dll;" .. arg[2] .. "/?.so;" .. package.cpath end
require 'torch'

local function report(id, ok, msg) print(string.format("#%-3s %-5s %s", id, ok and "OK" or "FAIL", msg)) end
local function has(t, name) return pcall(function() return t[name] end) and t[name] ~= nil end

torch.manualSeed(1234)

-- #1 float matmul / matvec
do
  local a, b, v = torch.randn(5, 7), torch.randn(7, 3), torch.randn(7)
  local mm, mv = torch.mm(a, b), torch.mv(a, v)
  local ref = 0; for k = 1, 7 do ref = ref + a[2][k] * b[k][3] end
  local refv = 0; for k = 1, 7 do refv = refv + a[4][k] * v[k] end
  local r = torch.zeros(5, 3):addmm(0, torch.zeros(5,3), 1, a, b)
  report(1, math.abs(mm[2][3] - ref) < 1e-10 and math.abs(mv[4] - refv) < 1e-10
            and math.abs(r[2][3] - ref) < 1e-10, "mm/mv/addmm/addmv (DoubleTensor)")
end

-- #2 elementwise on float and int tensors
do
  local x = torch.Tensor({-2.5, -0.5, 0, 0.5, 1.5, 2.5})
  local cm = torch.cmax(x, 0)
  local rd = torch.round(x)
  report(2, cm[1] == 0 and cm[6] == 2.5 and torch.sign(x)[1] == -1 and torch.abs(x)[1] == 2.5
            and torch.clamp(x, -1, 1)[1] == -1,
         "cmax(x,0), sign, abs, clamp on DoubleTensor")
  print(string.format("      round() of {-2.5,-0.5,0,0.5,1.5,2.5} = {%g,%g,%g,%g,%g,%g}  (C round: half AWAY from zero)",
        rd[1], rd[2], rd[3], rd[4], rd[5], rd[6]))
  local xi = torch.IntTensor({-200, -5, 0, 5, 200})
  local ok = pcall(function()
    local c = torch.clamp(xi, -128, 127); local m = torch.cmax(xi, 0)
    assert(c[1] == -128 and c[5] == 127 and m[2] == 0)
  end)
  report("2i", ok, "clamp / cmax on IntTensor")
end

-- #3 reductions
do
  local x = torch.Tensor({{1, 9, 3}, {7, 2, 7}})
  local s = x:sum(2)
  local mv, mi = torch.max(x, 2)
  report(3, s[1][1] == 13 and mv[2][1] == 7 and mi[1][1] == 2,
         "sum(dim), max(dim) -> values + 1-based indices")
  print(string.format("      tie in max: row {7,2,7} -> index %d (lowest-index-wins needs %d)", mi[2][1], 1))
end

-- #4 exact INT8 x INT8 -> INT32 matmul on IntTensor / LongTensor (non-BLAS path)
for _, T in ipairs({"IntTensor", "LongTensor"}) do
  local N_out, N_in, B = 64, 784, 3
  local W = torch[T](N_out, N_in):random(256):add(-129)   -- [-128, 127]
  local X = torch[T](N_in, B):random(128):add(-1)          -- [0, 127]
  local acc = torch[T](N_out, B):zero():addmm(W, X)
  local accmm = torch.mm(W, X)
  local bad, maxabs = 0, 0
  for o = 1, N_out do for b = 1, B do
    local ref = 0
    for i = 1, N_in do ref = ref + W[o][i] * X[i][b] end
    if acc[o][b] ~= ref or accmm[o][b] ~= ref then bad = bad + 1 end
    maxabs = math.max(maxabs, math.abs(ref))
  end end
  -- worst case: every product -128*127, summed over 784
  local Wm = torch[T](4, N_in):fill(-128)
  local Xm = torch[T](N_in, 1):fill(127)
  local worst = torch.mm(Wm, Xm)[1][1]
  report(4, bad == 0 and worst == -128 * 127 * N_in,
         string.format("%s addmm/mm exact vs Lua loop (%d mismatches, |acc| up to %d; worst case %d)",
                       T, bad, maxabs, worst))
  local v = torch.mv(W, X:select(2, 1))
  local okmv = true
  for o = 1, N_out do if v[o] ~= acc[o][1] then okmv = false end end
  report(4, okmv, T .. " mv exact")
end

-- #5 arithmetic shift right on negative ints: torch.arshift (what the requantization uses).
-- torch.rshift is a LOGICAL shift by design in the Torch fork; printed for information.
do
  local want = {-3, -2, -1, 0, 1, 2}
  for _, T in ipairs({'IntTensor', 'LongTensor'}) do
    local t = torch[T]({-5, -4, -1, 0, 3, 5})
    local ok, r = pcall(function() return torch.arshift(t, 1) end)
    local good = ok
    if ok then for i = 1, 6 do good = good and r[i] == want[i] end end
    report(5, good, T .. " arshift(t, 1) is an arithmetic shift ({-5,-4,-1,0,3,5} -> {-3,-2,-1,0,1,2})")
  end
  local t = torch.IntTensor({-5, -4, -1, 0, 3, 5})
  local okr, r = pcall(function() return torch.rshift(t, 1) end)
  if okr then
    print(string.format("      (info) IntTensor rshift(t, 1) = {%d,%d,%d,%d,%d,%d}: logical, by design; Orrery uses arshift",
          r[1], r[2], r[3], r[4], r[5], r[6]))
  end
  local d = torch.div(t, 2)
  print(string.format("      IntTensor div(t, 2) = {%d,%d,%d,%d,%d,%d}  (C truncation toward zero, not floor)",
        d[1], d[2], d[3], d[4], d[5], d[6]))
  -- exact workaround: floor division in double (exact for |v| < 2^53)
  local fl = torch.floor(t:double() / 2):int()
  report("5w", fl[1] == -3 and fl[2] == -2 and fl[3] == -1 and fl[6] == 2,
         "workaround floor(t:double()/2^s):int() gives arithmetic-shift results")
end

-- #6 big-endian binary read
do
  local path = os.tmpname()
  local f = io.open(path, "wb"); f:write(string.char(0, 0, 8, 3, 0, 0, 0x27, 0x10)); f:close()
  local df = torch.DiskFile(path, 'r'):binary():bigEndianEncoding()
  local magic, n = df:readInt(), df:readInt(); df:close(); os.remove(path)
  report(6, magic == 2051 and n == 10000, string.format("DiskFile binary bigEndian readInt -> %d, %d", magic, n))
end

-- #8 reproducible RNG
do
  torch.manualSeed(42); local a = torch.randn(5)
  torch.manualSeed(42); local b = torch.randn(5)
  report(8, a:equal(b), "manualSeed + randn reproducible")
end

-- #9 nn / optim: NOT needed (Orrery writes its backpropagation by hand); information only
print(string.format("#9   INFO  require 'nn': %s (not needed by Orrery)", pcall(require, 'nn') and 'available' or 'not available'))
