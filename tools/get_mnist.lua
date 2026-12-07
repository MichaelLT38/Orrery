-- Downloads the MNIST dataset (four files, about 11 MB) and unpacks it.
--
--   luajit tools/get_mnist.lua                 into <repository>/datasets/mnist
--   luajit tools/get_mnist.lua D:\data\mnist   into another folder (then set ORRERY_MNIST to it)
--
-- Source: the public mirror that PyTorch uses (the original host is often down). Each .gz file
-- is checked against its published MD5 before it is unpacked. The download uses curl.exe and the
-- checksum uses certutil.exe; Windows 10 and 11 include both. The files are plain gzip, which no
-- tool of a bare Windows unpacks, so the decompression (RFC 1951 and 1952) is done here.
local ffi = require 'ffi'
local bit = require 'bit'
local O = dofile((arg[0]:gsub('[^/\\]+$', '')) .. 'orrery.lua')
local band, bor, lshift, rshift = bit.band, bit.bor, bit.lshift, bit.rshift

-- ---------------- inflate ----------------
-- Returns the unpacked contents of a gzip file given as a string.
local function gunzip(z)
  assert(z:byte(1) == 0x1f and z:byte(2) == 0x8b and z:byte(3) == 8, 'not a gzip file')
  local flags, pos = z:byte(4), 11
  if band(flags, 4) ~= 0 then pos = pos + 2 + z:byte(pos) + 256 * z:byte(pos + 1) end      -- extra field
  if band(flags, 8) ~= 0 then pos = z:find('\0', pos, true) + 1 end                         -- file name
  if band(flags, 16) ~= 0 then pos = z:find('\0', pos, true) + 1 end                        -- comment
  if band(flags, 2) ~= 0 then pos = pos + 2 end                                             -- header checksum
  local n = #z
  local size = z:byte(n - 3) + 256 * z:byte(n - 2) + 65536 * z:byte(n - 1) + 16777216 * z:byte(n)
  local src = ffi.cast('const uint8_t*', z)
  local out, op = ffi.new('uint8_t[?]', size), 0
  local ip, bitbuf, nbits = pos - 1, 0, 0          -- ip counts bytes from 0

  local function need(k)
    while nbits < k do bitbuf = bor(bitbuf, lshift(src[ip], nbits)); ip = ip + 1; nbits = nbits + 8 end
  end
  local function take(k)
    if k == 0 then return 0 end
    need(k)
    local v = band(bitbuf, lshift(1, k) - 1)
    bitbuf = rshift(bitbuf, k); nbits = nbits - k
    return v
  end
  -- canonical Huffman code from a list of code lengths: counts per length and symbols in order
  local function build(lengths, count)
    local h = { count = {}, symbol = {} }
    for l = 0, 15 do h.count[l] = 0 end
    for i = 0, count - 1 do h.count[lengths[i]] = h.count[lengths[i]] + 1 end
    h.count[0] = 0
    local offs = { [1] = 0 }
    for l = 1, 14 do offs[l + 1] = offs[l] + h.count[l] end
    for i = 0, count - 1 do
      local l = lengths[i]
      if l ~= 0 then h.symbol[offs[l]] = i; offs[l] = offs[l] + 1 end
    end
    return h
  end
  local function decode(h)
    local code, first, index = 0, 0, 0
    for l = 1, 15 do
      need(1)
      code = bor(code, band(bitbuf, 1)); bitbuf = rshift(bitbuf, 1); nbits = nbits - 1
      local c = h.count[l]
      if code - c < first then return h.symbol[index + (code - first)] end
      index, first = index + c, lshift(first + c, 1)
      code = lshift(code, 1)
    end
    error('bad Huffman code in the gzip file')
  end
  local LBASE = { 3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258 }
  local LEXT  = { 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0 }
  local DBASE = { 1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577 }
  local DEXT  = { 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13 }
  local ORDER = { 16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15 }
  local fixed_l, fixed_d
  local function block(hl, hd)
    while true do
      local sym = decode(hl)
      if sym < 256 then out[op] = sym; op = op + 1
      elseif sym == 256 then return
      else
        local len = LBASE[sym - 256] + take(LEXT[sym - 256])
        local ds = decode(hd)
        local dist = DBASE[ds + 1] + take(DEXT[ds + 1])
        for _ = 1, len do out[op] = out[op - dist]; op = op + 1 end
      end
    end
  end
  repeat
    local last, kind = take(1), take(2)
    if kind == 0 then                                -- stored
      bitbuf, nbits = 0, 0
      local len = src[ip] + 256 * src[ip + 1]; ip = ip + 4
      ffi.copy(out + op, src + ip, len); op = op + len; ip = ip + len
    elseif kind == 1 then                            -- fixed codes
      if not fixed_l then
        local l = {}
        for i = 0, 143 do l[i] = 8 end; for i = 144, 255 do l[i] = 9 end; for i = 256, 279 do l[i] = 7 end; for i = 280, 287 do l[i] = 8 end
        fixed_l = build(l, 288)
        local d = {}; for i = 0, 29 do d[i] = 5 end
        fixed_d = build(d, 30)
      end
      block(fixed_l, fixed_d)
    elseif kind == 2 then                            -- codes described in the block
      local nlen, ndist, ncode = take(5) + 257, take(5) + 1, take(4) + 4
      local l = {}
      for i = 0, 18 do l[i] = 0 end
      for i = 1, ncode do l[ORDER[i]] = take(3) end
      local hc = build(l, 19)
      local lengths, i = {}, 0
      while i < nlen + ndist do
        local sym = decode(hc)
        if sym < 16 then lengths[i] = sym; i = i + 1
        else
          local prev, rep = 0, 0
          if sym == 16 then prev = lengths[i - 1]; rep = 3 + take(2)
          elseif sym == 17 then rep = 3 + take(3)
          else rep = 11 + take(7) end
          for _ = 1, rep do lengths[i] = prev; i = i + 1 end
        end
      end
      local dl = {}
      for k = 0, ndist - 1 do dl[k] = lengths[nlen + k] end
      block(build(lengths, nlen), build(dl, ndist))
    else error('bad block type in the gzip file') end
  until last == 1
  assert(op == size, 'the gzip file unpacked to another size than its trailer says')
  return ffi.string(out, size)
end

-- ---------------- the four files ----------------
local dest = (arg[1] or O.mnist()):gsub('\\', '/')
O.mkdir(dest)
local mirror = 'https://ossci-datasets.s3.amazonaws.com/mnist'
local files = {
  { 'train-images-idx3-ubyte', 'f68b3c2dcbeaaa9fbdd348bbdeb94873' },
  { 'train-labels-idx1-ubyte', 'd53e105ee54ea40749a09fcbcd1e9432' },
  { 't10k-images-idx3-ubyte',  '9fb629c4189551a2d022fa330f9573f3' },
  { 't10k-labels-idx1-ubyte',  'ec29112dd5afa0611ce80d1b7f02629c' },
}
local function md5(path)
  local out = O.capture('certutil -hashfile "' .. O.win(path) .. '" MD5')
  for line in out:gmatch('[^\r\n]+') do
    local hex = line:gsub('%s', '')
    if #hex == 32 and hex:match('^%x+$') then return hex:lower() end
  end
end
for _, f in ipairs(files) do
  local name, want = f[1], f[2]
  local raw, gz = dest .. '/' .. name, dest .. '/' .. name .. '.gz'
  if O.exists(raw) then print(string.format('%-26s already there', name))
  else
    if not O.exists(gz) or md5(gz) ~= want then
      print(string.format('%-26s downloading ...', name)); io.stdout:flush()
      O.run('curl.exe --fail --silent --show-error --location -o "' .. O.win(gz) .. '" ' .. mirror .. '/' .. name .. '.gz')
    end
    local got = md5(gz)
    if got ~= want then os.remove(gz); error(string.format('%s.gz: MD5 %s, expected %s (damaged download?)', name, tostring(got), want), 0) end
    local data = gunzip(O.slurp(gz))
    O.spit(raw, data)
    print(string.format('%-26s ok (%d bytes, MD5 of the download verified)', name, #data))
  end
end
print('MNIST ready in ' .. dest)
