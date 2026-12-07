-- Builds the player: a folder, and a zip of it, that runs on a Windows PC with nothing installed.
--
--   luajit tools/release.lua [--love "C:\Program Files\LOVE"] [--images 1000] [--out build/release]
--
-- The player contains
--   Orrery.exe            the LÖVE runtime with the application appended to it (app/, host/orrery,
--                         spec/orrery.lua), as LÖVE's own packaging method prescribes
--   *.dll, license.txt    the rest of the LÖVE runtime, unchanged
--   bitstreams/           the published bitstreams: four for the UPduino, four for the Fomu
--   model/                the model files the application and the board need (no training files)
--   datasets/mnist/       the first --images test images and their labels, in the IDX format
--   QuickStart.pdf        the quick start of the manual (docs/Orrery_QuickStart.pdf), if it exists
--   README.txt            how to start
-- With a UPduino the PC needs the FTDI driver for the board's USB chip. Windows installs it by
-- itself when the board is plugged in for the first time. With a Fomu, the designs are USB serial
-- ports, for which Windows has its own driver, and the Fomu's boot loader needs the WinUSB driver,
-- which the Fomu documentation installs once with Zadig.
--
-- Uses tar.exe, which Windows 10 and 11 include, to write the two zip files. It is called by its
-- full path: in a Git Bash or MSYS2 shell `tar` is GNU tar, which cannot write a zip file and
-- writes a tar archive under the name given. LÖVE does not open such an archive.
local opt = { love = 'C:\\Program Files\\LOVE', images = 1000, out = 'build/release' }
do
  local i = 1
  while arg[i] do
    local a = arg[i]
    if a == '--love' or a == '--out' then opt[a:sub(3)] = arg[i + 1]; i = i + 1
    elseif a == '--images' then opt.images = tonumber(arg[i + 1]); i = i + 1
    else io.stderr:write('unknown option ' .. a .. '\n'); os.exit(2) end
    i = i + 1
  end
end

local function win(p) return (p:gsub('/', '\\')) end
-- The outer pair of quotes is for cmd.exe, which removes the first and the last quote of a
-- command line that begins with one (tools/orrery.lua does the same).
local function run(cmd)
  local ok = os.execute('"' .. cmd .. '"')
  if ok ~= 0 and ok ~= true then error('command failed: ' .. cmd, 0) end
end
local TAR = (os.getenv('SystemRoot') or 'C:\\Windows') .. '\\System32\\tar.exe'
do local f = io.open(TAR, 'rb'); if not f then error('Windows\' tar.exe was not found at ' .. TAR, 0) end; f:close() end
-- a zip file begins with the bytes "PK"
local function check_zip(path)
  local f = assert(io.open(path, 'rb')); local magic = f:read(2); f:close()
  if magic ~= 'PK' then error(path .. ' is not a zip file', 0) end
end
local function mkdir(p) os.execute('mkdir "' .. win(p) .. '" 2>nul') end
local function slurp(p) local f = assert(io.open(p, 'rb'), 'cannot read ' .. p); local s = f:read('*a'); f:close(); return s end
local function spit(p, s) local f = assert(io.open(p, 'wb'), 'cannot write ' .. p); f:write(s); f:close() end
local function copy(from, to) spit(to, slurp(from)) end
local function list(dir, pattern)
  local t, p = {}, io.popen('dir /b "' .. win(dir) .. '" 2>nul')
  for name in p:lines() do if not pattern or name:match(pattern) then t[#t + 1] = name end end
  p:close()
  return t
end

local spec = dofile('spec/orrery.lua')
local version = spec.version.major .. '.' .. spec.version.minor
local out, stage, player = opt.out, opt.out .. '/app', opt.out .. '/Orrery'
os.execute('rmdir /s /q "' .. win(out) .. '" 2>nul')
for _, d in ipairs{ out, stage, stage .. '/orrery', stage .. '/spec', player, player .. '/bitstreams', player .. '/model',
                    player .. '/datasets', player .. '/datasets/mnist' } do mkdir(d) end

-- 1. the application as LÖVE wants it: main.lua at the top, the host library beside it
for _, f in ipairs(list('app', '%.lua$')) do copy('app/' .. f, stage .. '/' .. f) end
for _, f in ipairs(list('host/orrery', '%.lua$')) do copy('host/orrery/' .. f, stage .. '/orrery/' .. f) end
copy('spec/orrery.lua', stage .. '/spec/orrery.lua')
-- The entries are named one by one: with "." as the argument tar stores them as "./main.lua",
-- and LÖVE then finds no main.lua at the top of the archive.
run('"' .. TAR .. '" -a -c -f "' .. win(out .. '/app.zip') .. '" -C "' .. win(stage) .. '" ' .. table.concat(list(stage), ' '))
check_zip(out .. '/app.zip')

-- 2. the runtime, with the application appended to the executable
spit(player .. '/Orrery.exe', slurp(opt.love .. '/love.exe') .. slurp(out .. '/app.zip'))
-- the application archive and its folder are inside Orrery.exe now, and nobody needs them
os.remove(out .. '/app.zip')
os.execute('rmdir /s /q "' .. win(stage) .. '" 2>nul')
for _, f in ipairs(list(opt.love, '%.dll$')) do copy(opt.love .. '/' .. f, player .. '/' .. f) end
copy(opt.love .. '/license.txt', player .. '/LOVE-license.txt')

-- 3. bitstreams and models
for _, f in ipairs(list('bitstreams')) do copy('bitstreams/' .. f, player .. '/bitstreams/' .. f) end
local models = {
  mlp          = { 'manifest.txt', 'weights.bin', 'params.bin', 'program.bin', 'flash_model.bin' },
  cnn          = { 'manifest.txt', 'weights.bin', 'params.bin', 'program.bin' },
  bnn          = { 'manifest.txt', 'weights.bin', 'thresholds.bin', 'program.bin' },
  lutnet_local = { 'manifest.txt', 'lutnet_gen.sv' },      -- the tables, for the pictures and the votes
  lutnet_fomu  = { 'manifest.txt', 'lutnet_gen.sv' },      -- the smaller network of the Fomu
}
for name, files in pairs(models) do
  mkdir(player .. '/model/' .. name); mkdir(player .. '/model/' .. name .. '/golden')
  for _, f in ipairs(files) do copy('model/' .. name .. '/' .. f, player .. '/model/' .. name .. '/' .. f) end
  copy('model/' .. name .. '/golden/pred_all.txt', player .. '/model/' .. name .. '/golden/pred_all.txt')
end

-- 4. a sample of the MNIST test set, in the same file format with a smaller count
local function be32(n) return string.char(math.floor(n / 16777216) % 256, math.floor(n / 65536) % 256, math.floor(n / 256) % 256, n % 256) end
local src = os.getenv('ORRERY_MNIST') or 'datasets/mnist'
local img, lab = slurp(src .. '/t10k-images-idx3-ubyte'), slurp(src .. '/t10k-labels-idx1-ubyte')
local n = math.min(opt.images, #lab - 8)
spit(player .. '/datasets/mnist/t10k-images-idx3-ubyte', img:sub(1, 4) .. be32(n) .. img:sub(9, 16) .. img:sub(17, 16 + 784 * n))
spit(player .. '/datasets/mnist/t10k-labels-idx1-ubyte', lab:sub(1, 4) .. be32(n) .. lab:sub(9, 8 + n))

-- 5. the quick start, and the note for the person who unzips it
local qf = io.open('docs/Orrery_QuickStart.pdf', 'rb')
if qf then qf:close(); copy('docs/Orrery_QuickStart.pdf', player .. '/QuickStart.pdf') else print('note: docs/Orrery_QuickStart.pdf is missing; the player has no quick start') end
spit(player .. '/README.txt', table.concat({
  'Orrery player, contract version ' .. version,
  '',
  '1. Plug the UPduino 3.0 board into a USB port. The first time, Windows installs the driver for',
  '   its USB chip by itself; give it a minute.',
  '2. Start Orrery.exe.',
  '3. If the board has never been used with Orrery, choose "Set up a new board". This writes the',
  '   default design and its model into the flash chip of the board and takes a few seconds.',
  '4. Draw a digit in the black square with the left mouse button. The chip classifies it while',
  '   you draw. The right mouse button erases.',
  '',
  'The four buttons on the left write another design to the board. "Inside" shows the counters',
  'of the running design, "Model" shows what the network has learned, and "Measure" runs the',
  n .. ' test images that come with this player. The button at the top right switches between a',
  'light and a dark window. The window starts in the theme that Windows uses for apps.',
  '',
  'QuickStart.pdf describes the board and the program in more detail.',
  '',
  'Nothing is installed and nothing is written outside this folder, except the design on the board.',
  'If the window says that the FTDI driver is missing, plug the board in again and wait until',
  'Windows has finished installing it.',
  '',
  'A Fomu PVT works too, with its own four bitstreams. Plug it in, and it starts its boot loader,',
  'Foboot. Start Orrery.exe and choose a design: it is loaded through Foboot in a few',
  'seconds and stays until the Fomu is unplugged. Its LUT network is a smaller one (640 + 320',
  'tables), because the UPduino\'s does not fit beside the USB circuit that a Fomu design contains.',
  'Foboot needs the WinUSB driver, which the Fomu documentation installs once with Zadig. If only',
  'a Fomu is plugged in, Orrery uses it; with both boards plugged in, it uses the UPduino.',
  '',
  'Orrery.exe is the LÖVE runtime (love2d.org, see LOVE-license.txt) with the Orrery application',
  'appended. The test images are the first ' .. n .. ' of the MNIST test set.',
  '' }, '\r\n'))

-- 6. the zip
local zip = 'Orrery-player-' .. version .. '.zip'
run('"' .. TAR .. '" -a -c -f "' .. win(out .. '/' .. zip) .. '" -C "' .. win(out) .. '" Orrery')
check_zip(out .. '/' .. zip)
local f = io.open(out .. '/' .. zip, 'rb'); local size = f:seek('end'); f:close()
print(string.format('player: %s/Orrery (%d test images)', out, n))
print(string.format('zip:    %s/%s, %.1f MB', out, zip, size / 1048576))
