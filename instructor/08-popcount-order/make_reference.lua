-- Writes labs/08-popcount-order/reference.lua: the cost, in the lab's model, of the order of
-- creation, of the published order and of this folder's solution. The handout and the manual
-- quote these numbers.
--
--   luajit instructor/08-popcount-order/make_reference.lua        (from the repository root)
local lab, sol = 'labs/08-popcount-order', 'instructor/08-popcount-order'
local cost, net = dofile(lab .. '/cost.lua'), dofile(lab .. '/network.lua')
-- order.lua loads cost.lua by its bare name, as it does in the lab's folder
local real_dofile = dofile
dofile = function(file) return real_dofile(file:find('[/\\]') and file or (lab .. '/' .. file)) end
local order = real_dofile(sol .. '/order.lua')
dofile = real_dofile

local created, anchor, solution = {}, {}, {}
for c = 0, 9 do
  created[c]  = cost.class_neurons(net, c)
  anchor[c]   = cost.by_anchor(net, c)
  solution[c] = order(net, c, cost.class_neurons(net, c))
end
local f = assert(io.open(lab .. '/reference.lua', 'wb'))
f:write('-- Costs of three orders in the model of cost.lua, written by instructor/08-popcount-order/make_reference.lua.\n')
f:write(string.format('return {\n  as_created = %.1f,\n  by_anchor = %.1f,\n  two_dimensions = %.1f,     -- the instructor\'s order\n}\n',
  cost.total(net, created), cost.total(net, anchor), cost.total(net, solution)))
f:close()
print('written ' .. lab .. '/reference.lua')
