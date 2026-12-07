-- Helpers for the tools that write LaTeX for the manual (manual/generated/).
--
--   local T = dofile('tools/tex.lua')
--   T.esc(text)              plain text made safe for LaTeX
--   T.tt(name)               a name in typewriter type, with its underscores kept
--   T.num(n)                 \num{n}: the manual's digit grouping
--   T.macro(name, value)     \newcommand{\name}{value}
--   T.write(path, lines)     writes the file if its text changed; returns true if it wrote
local T = {}

-- Text from the interface definition and from reports contains characters that LaTeX reserves.
function T.esc(s)
  s = tostring(s)
  s = s:gsub('\\', '\1')                                  -- placeholder: the replacements below add backslashes
  s = s:gsub('([%%&#_{}])', '\\%1')
  s = s:gsub('(%w+)%^(%d+)', '$%1^{%2}$')                 -- 2^16 and x^8 as powers
  s = s:gsub('%^', '\\textasciicircum{}')
  s = s:gsub('~', '\\textasciitilde{}')
  s = s:gsub('"([^"]*)"', "``%1''")
  s = s:gsub('<=', '$\\le$'):gsub('>=', '$\\ge$')
  s = s:gsub('\1', '\\textbackslash{}')
  return s
end

function T.tt(s)
  -- \allowbreak after dots and underscores: instance paths are long
  local e = tostring(s):gsub('\\', '\1'):gsub('([%%&#{}])', '\\%1'):gsub('_', '\\_\\allowbreak '):gsub('%.', '.\\allowbreak ')
  e = e:gsub('%[%*%]', '[*]'):gsub('\1', '\\textbackslash{}')
  return '\\texttt{' .. e .. '}'
end

function T.num(n) return '\\num{' .. tostring(n) .. '}' end

function T.macro(name, value)
  assert(name:match('^%a+$'), 'a LaTeX macro name has letters only: ' .. name)
  return string.format('\\newcommand{\\%s}{%s}', name, tostring(value))
end

function T.write(path, lines)
  local text = table.concat(lines, '\n') .. '\n'
  local f = io.open(path, 'rb')
  local have = f and f:read('*a'):gsub('\r\n', '\n') or nil
  if f then f:close() end
  if have == text then return false end
  local w = assert(io.open(path, 'wb'), 'cannot write ' .. path .. ' (does the folder exist?)')
  w:write(text); w:close()
  return true
end

return T
