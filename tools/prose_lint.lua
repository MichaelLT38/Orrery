-- Prose lint: flags the wording patterns that manual/STYLE.md rules out.
--
--   luajit tools/prose_lint.lua [--errors] <file> [file ...]
--
-- Works on LaTeX and Markdown sources. Code listings, verbatim blocks, mathematics, figures,
-- comments and tables are skipped. Exit status 1 if any finding of class "error" is reported.
-- "note" findings are for a human to judge; --errors counts them without listing them.
local errors = {
  { 'em dash',                 '\226\128\148' },                 -- U+2014
  { 'em dash (TeX)',           '%-%-%-' },
  { 'arrow in prose',          '\226\134\146' },                 -- U+2192
  { 'intensifier "simply"',    '%f[%a][Ss]imply%f[%A]' },
  { 'intensifier "really"',    '%f[%a][Rr]eally%f[%A]' },
  { 'intensifier "very"',      '%f[%a][Vv]ery%f[%A]' },
  { 'intensifier "quite"',     '%f[%a][Qq]uite%f[%A]' },
  { 'intensifier "crucial"',   '%f[%a][Cc]rucial' },
  { 'filler "basically"',      '%f[%a][Bb]asically%f[%A]' },
  { 'filler "actually"',       '%f[%a][Aa]ctually%f[%A]' },
  { 'filler "essentially"',    '%f[%a][Ee]ssentially%f[%A]' },
  { 'filler "of course"',      '%f[%a][Oo]f course%f[%A]' },
  { 'filler "in essence"',     '%f[%a][Ii]n essence%f[%A]' },
  { 'filler "worth noting"',   '[Ww]orth noting' },
  { '"the heart of"',          '[Tt]he heart of' },
  { '"at its core"',           '[Aa]t its core' },
  { '"is the point"',          'is the point%f[%A]' },
  { '"not luck"',              'not luck' },
  { 'contrast "not just"',     '%f[%a]not just%f[%A]' },
  { 'contrast "not only"',     '%f[%a]not only%f[%A]' },
  { 'announcement',            '[Hh]ere is the' },
  { 'announcement',            "[Ll]et's " },
  { 'announcement',            '[Kk]ey insight' },
  { 'announcement',            '[Kk]ey idea' },
  { 'word "delve"',            '%f[%a][Dd]elv' },
  { 'word "seamless"',         '%f[%a][Ss]eamless' },
  { 'word "leverage"',         '%f[%a][Ll]everag' },
  { 'rhetorical heading',      '^\\%a*section%*?{[^}]*%?}' },
  { 'rhetorical heading',      '^\\chapter%*?{[^}]*%?}' },
  { 'rhetorical heading',      '^#+ .*%?%s*$' },
}
local notes = {
  { 'word "just"',                    '%f[%a][Jj]ust%f[%A]' },
  { 'word "exactly" (technical use only)', '%f[%a][Ee]xactly%f[%A]' },
  { 'contrast ", not"',               ', not %a' },
  { 'colon before a lower-case clause', '%a: %l' },
  { 'semicolon',                      ';%s' },
  { 'word "real" (as emphasis)',      '%f[%a]real%f[%A]' },
}

-- environments whose contents are not prose
local SKIP = { 'lstlisting', 'verbatim', 'equation', 'align', 'tabular', 'longtable', 'tikzpicture', 'gather', 'multline' }

local function strip(line, state, is_tex)
  -- returns the prose part of the line, updating the skip state
  if is_tex then
    for _, env in ipairs(SKIP) do
      if line:find('\\begin{' .. env, 1, true) then state.skip = true end
    end
    if line:match('\\%[') then state.skip = true end
    local was = state.skip
    for _, env in ipairs(SKIP) do
      if line:find('\\end{' .. env, 1, true) then state.skip = false end
    end
    if line:match('\\%]') then state.skip = false end
    if was then return '' end
    line = line:gsub('\\%%', ' percent ')         -- a printed per cent sign is not a comment
    line = line:gsub('%%.*$', '')                 -- comments
    line = line:gsub('%$[^$]*%$', ' M ')          -- inline mathematics
    line = line:gsub('\\lstinline(.)(.-)%1', ' C ')
    line = line:gsub('\\texttt{[^}]*}', ' C ')
    line = line:gsub('\\code{[^}]*}', ' C ')
    line = line:gsub('\\excerpt{[^}]*}', ''):gsub('\\input{[^}]*}', '')
    line = line:gsub('\\[%a]+%*?%[[^%]]*%]', ' ') -- command options
    line = line:gsub('\\label{[^}]*}', ''):gsub('\\[cC]?ref{[^}]*}', 'R'):gsub('\\cite{[^}]*}', 'R')
    return line
  else
    if line:match('^```') then state.skip = not state.skip; return '' end
    if state.skip or line:match('^%s*|') then return '' end   -- code blocks and table rows
    line = line:gsub('`[^`]*`', ' C ')
    return line
  end
end

local files, errors_only = {}, false
for _, a in ipairs(arg) do
  if a == '--errors' then errors_only = true else files[#files + 1] = a end
end
local total_errors, total_notes = 0, 0
for _, path in ipairs(files) do
  local f = io.open(path, 'r')
  if not f then io.stderr:write('prose_lint: cannot read ' .. path .. '\n'); os.exit(2) end
  local is_tex = path:match('%.tex$') ~= nil
  local state, n = { skip = false }, 0
  for raw in f:lines() do
    n = n + 1
    local line = strip(raw, state, is_tex)
    if line ~= '' then
      for _, e in ipairs(errors) do
        if line:find(e[2]) then total_errors = total_errors + 1; print(string.format('%s:%d: error: %s', path, n, e[1])) end
      end
      for _, e in ipairs(notes) do
        if line:find(e[2]) then
          total_notes = total_notes + 1
          if not errors_only then print(string.format('%s:%d: note: %s', path, n, e[1])) end
        end
      end
    end
  end
  f:close()
end
print(string.format('prose_lint: %d error(s), %d note(s) in %d file(s)', total_errors, total_notes, #files))
os.exit(total_errors == 0 and 0 or 1)
