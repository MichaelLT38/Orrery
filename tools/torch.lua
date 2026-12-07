-- Runs a training or export script with the Torch build that this project pins
-- (third_party/torch7; docs/toolflow.md, "Lua / Torch").
--
--   luajit tools/torch.lua sw/lua/train_cnn.lua 8
--   luajit tools/torch.lua sw/lua/train_lutnet.lua 20 build/lutx/w16 local w2=16
--
-- It sets the search paths for Torch and its DLLs and the two variables the scripts read
-- (ORRERY_ROOT and ORRERY_MNIST), then starts the same interpreter on the script.
local O = dofile((arg[0]:gsub('[^/\\]+$', '')) .. 'orrery.lua')
if not arg[1] then io.stderr:write('usage: luajit tools/torch.lua <script.lua> [arguments]\n'); os.exit(2) end
local B = O.win(O.root .. '/third_party/torch7/build')
if not O.is_dir(B .. '\\lua') then error('Torch build not found at ' .. B .. ' (see docs/toolflow.md, "Lua / Torch")', 0) end
local msys = os.getenv('ORRERY_MSYS_BIN') or 'C:\\msys64\\ucrt64\\bin'
local root = O.win(O.root)
O.setenv('PATH', B .. ';' .. msys .. ';' .. (os.getenv('PATH') or ''))
-- sw/lua first (require 'mnist'), then the repository (require 'spec.orrery'), then Torch
O.setenv('LUA_PATH', root .. '\\sw\\lua\\?.lua;' .. root .. '\\?.lua;' .. B .. '\\lua\\?.lua;' .. B .. '\\lua\\?\\init.lua;;')
O.setenv('LUA_CPATH', B .. '\\?.dll;;')
O.setenv('ORRERY_ROOT', root)
O.setenv('ORRERY_MNIST', O.win(O.mnist()))
local rest = {}
for i = 2, #arg do rest[#rest + 1] = '"' .. arg[i] .. '"' end
os.exit(O.run('"' .. O.luajit .. '" "' .. arg[1] .. '" ' .. table.concat(rest, ' ')))
