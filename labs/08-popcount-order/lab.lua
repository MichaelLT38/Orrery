-- The check of lab 8. tools/lab.lua runs it in a copy of this folder.
local LIMIT = 1800

return {
  title = 'The order of a sum',
  check = function(ctx)
    -- order.lua loads cost.lua by its name, so the check runs with the lab's folder as the place to look
    local old = package.path
    local function here(file) return ctx.dir .. '/' .. file end
    local real_dofile = dofile
    dofile = function(file) return real_dofile((file:find('[/\\]') and file) or here(file)) end
    local ok, result = pcall(function()
      local cost, net, order = dofile('cost.lua'), dofile('network.lua'), dofile('order.lua')
      local orders = {}
      for c = 0, 9 do
        local given = cost.class_neurons(net, c)
        local list = order(net, c, cost.class_neurons(net, c))
        if type(list) ~= 'table' or #list ~= #given then
          return { false, string.format('class %d: the function returned %s neurons, expected %d', c, type(list) == 'table' and #list or 'no', #given) }
        end
        local seen = {}
        for _, m in ipairs(list) do
          if type(m) ~= 'number' or m <= c * net.group or m > (c + 1) * net.group or seen[m] then
            return { false, string.format('class %d: neuron %s does not belong there, or is listed twice', c, tostring(m)) }
          end
          seen[m] = true
        end
        orders[c] = list
      end
      local total = cost.total(net, orders)
      if total > LIMIT then return { false, string.format('the cost of your order is %.1f, and the limit is %d', total, LIMIT) } end
      return { true, string.format('cost %.1f (the published order: 1937.5)', total) }
    end)
    dofile = real_dofile
    package.path = old
    if not ok then return false, tostring(result) end
    return result[1], result[2]
  end,
}
