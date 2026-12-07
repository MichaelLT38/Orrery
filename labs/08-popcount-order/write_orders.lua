-- Writes the orders that order.lua produces as a file for the exporter of the table network:
--
--   luajit write_orders.lua > orders.lua              (in this folder)
--
-- The file returns orders[c] for the classes c = 0..9, each a list of neurons by their number of
-- creation. sw/lua/train_lutnet.lua takes it with the option order=file:<path>.
local cost  = dofile('cost.lua')
local net   = dofile('network.lua')
local order = dofile('order.lua')
io.write('-- Orders of the neurons of each class, from labs/08-popcount-order/order.lua.\nreturn {\n')
for c = 0, 9 do
  local list = order(net, c, cost.class_neurons(net, c))
  io.write(string.format('  [%d] = { %s },\n', c, table.concat(list, ', ')))
end
io.write('}\n')
