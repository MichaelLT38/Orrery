-- Are the published bitstreams (bitstreams/*.bin) built from the current sources?
--
--   luajit tools/check_bitstreams.lua [--quiet]      exit 0 = all current, 1 = something is not
--
-- `build.lua --publish` records, for each bitstream, a fingerprint of every source file that went
-- into it (tools/orrery.lua: target_sources, source_hash). Any later edit to one of those files
-- changes the fingerprint, and this check names the bitstream to build again. The regression
-- runs it, and the release tool refuses a bitstream that is out of date.
local O = dofile((arg[0]:gsub('[^/\\]+$', '')) .. 'orrery.lua')
local opts = O.args(arg, {})

local rec = {}
for line in (O.slurp(O.root .. '/bitstreams/BUILD_INFO.txt') or ''):gmatch('[^\r\n]+') do
  local name, commit, src = line:match('^([%w_]+)%s+|.*|%s*commit (%S+)%s*|%s*src (%x+)%s*$')
  if name then rec[name] = { commit = commit, src = src } end
end

local bad, lines = 0, {}
for _, t in ipairs(O.target_order) do
  local status, note
  if not O.exists(O.root .. '/bitstreams/' .. t .. '.bin') then status, note = 'MISSING', 'no bitstreams/' .. t .. '.bin'
  elseif not rec[t] then status, note = 'UNKNOWN', 'no fingerprint recorded'
  elseif rec[t].src ~= O.source_hash(t) then status, note = 'STALE', 'sources differ from the build'
  else status, note = 'ok', 'commit ' .. rec[t].commit end
  if status ~= 'ok' then bad = bad + 1 end
  if not opts.quiet or status ~= 'ok' then lines[#lines + 1] = string.format('%-11s %-8s %s', t, status, note) end
end
if not opts.quiet then
  lines[#lines + 1] = bad > 0 and (bad .. ' bitstream(s) out of date: luajit tools/build.lua <name> --publish  (or: all --publish)')
                               or 'all bitstreams match their sources'
end
if #lines > 0 then print(table.concat(lines, '\n')) end
os.exit(bad > 0 and 1 or 0)
