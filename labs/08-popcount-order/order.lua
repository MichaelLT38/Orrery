-- Lab 8: the order in which the neurons of a class enter the adder tree. Write the function.
--
--   net       the network (network.lua)
--   class     0 to 9
--   neurons   the neurons of the class, in the order of creation (50 numbers)
-- Returns the same neurons in the order of your choice.
--
-- cost.lua has helpers: cost.position(net, m) gives the row and the column of neuron m.
local cost = dofile('cost.lua')

return function(net, class, neurons)
  return neurons            -- the order of creation: replace this
end
