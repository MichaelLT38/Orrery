-- Builds the manual and the quick start: regenerates the numbers, tables and code excerpts,
-- lints the prose, runs LuaLaTeX.
--
--   luajit manual/build.lua            (from the repository root)
--   luajit manual/build.lua --quick    one LuaLaTeX pass of the manual only (while writing)
--
-- Output: build/manual/orrery.pdf and build/manual/quickstart.pdf. LuaLaTeX is taken from
-- ORRERY_LUALATEX, then from the per-user MiKTeX install, then from the PATH.
--
-- The numbers come from three kinds of sources. The model files and the interface definition
-- are in the repository. The MNIST test set and the build reports are not: without them the
-- generated files that are in the repository are used as they are.
local lua = arg[-1] or 'luajit'
local quick = arg[1] == '--quick'

local function run(cmd)
  io.write('> ', cmd, '\n'); io.flush()
  local ok = os.execute(cmd)
  return ok == 0 or ok == true
end
local function exists(p) local f = io.open(p, 'rb'); if f then f:close(); return true end; return false end
local function tool(args) return string.format('""%s" %s"', lua, args) end
local function list(dir, pattern)
  local t, p = {}, io.popen('dir /b "' .. dir:gsub('/', '\\') .. '" 2>nul')
  for name in p:lines() do if name:match(pattern) then t[#t + 1] = dir .. '/' .. name end end
  p:close()
  table.sort(t)
  return t
end

-- 1. numbers, tables and excerpts that the text quotes
assert(run(tool('tools/gen_spec.lua >nul')), 'gen_spec failed')
assert(run(tool('tools/model_facts.lua --tex manual/generated/models.tex >nul')), 'model_facts failed')
local mnist = (os.getenv('ORRERY_MNIST') or 'datasets/mnist') .. '/t10k-images-idx3-ubyte'
if exists(mnist) then
  assert(run(tool('tools/acc_bound.lua --tex manual/generated/acc_bound.tex >nul')), 'acc_bound failed')
else print('note: no MNIST test set at ' .. mnist .. '; manual/generated/acc_bound.tex is used as it is') end
if exists('build/npu/impl_1/npu_impl_1.mrp') then
  assert(run(tool('tools/manual_facts.lua >nul')), 'manual_facts failed')
else print('note: no build reports in build/; the results in manual/generated/ are used as they are') end
assert(run(tool('tools/excerpt.lua manual/excerpts.lua')), 'an excerpt could not be pulled from its source: see above')

-- 2. prose rules (manual/STYLE.md)
local chapters = list('manual/chapters', '%.tex$')
local prose = { 'manual/STYLE.md', 'manual/quickstart.tex', 'manual/orrery.tex' }
for _, c in ipairs(chapters) do prose[#prose + 1] = c end
if not run(tool('tools/prose_lint.lua --errors ' .. table.concat(prose, ' '))) then
  error('prose_lint reported errors: fix them, or change manual/STYLE.md and the lint together', 0)
end

-- 3. LuaLaTeX, until references and the table of contents have settled
local lualatex = os.getenv('ORRERY_LUALATEX')
if not lualatex then
  local user = (os.getenv('LOCALAPPDATA') or '') .. '\\Programs\\MiKTeX\\miktex\\bin\\x64\\lualatex.exe'
  lualatex = exists(user) and user or 'lualatex'
end
os.execute('if not exist build\\manual mkdir build\\manual')
local function latex(doc, passes)
  -- (not <doc>.out: that name belongs to hyperref's bookmarks)
  local tex = string.format('cd /d manual && "%s" -interaction=nonstopmode -halt-on-error -output-directory=../build/manual %s.tex >../build/manual/%s-console.txt 2>&1', lualatex, doc, doc)
  for pass = 1, passes do
    if not run(tex) then error('LuaLaTeX failed on pass ' .. pass .. ' of ' .. doc .. ': see the end of build/manual/' .. doc .. '.log', 0) end
  end
  -- references that are still undefined after the last pass are mistakes in the text
  local log = io.open('build/manual/' .. doc .. '.log', 'r')
  local text = log and log:read('*a') or ''
  if log then log:close() end
  local undefined = {}
  for ref in text:gmatch("Reference `([^']+)' on page") do undefined[#undefined + 1] = ref end
  for ref in text:gmatch("Citation `([^']+)' on page") do undefined[#undefined + 1] = ref end
  if #undefined > 0 and passes > 1 then
    error(doc .. ': undefined references: ' .. table.concat(undefined, ', '), 0)
  end
  local overfull = select(2, text:gsub('Overfull \\hbox', ''))
  print(string.format('built build/manual/%s.pdf (%d overfull lines)', doc, overfull))
end
if quick then latex('orrery', 1) else latex('orrery', 3); latex('quickstart', 2) end
