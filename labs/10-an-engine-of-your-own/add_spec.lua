-- Lab 10: the entry of the instruction ADD for the interface definition, in the form of the
-- entries of spec/orrery.lua. Complete it.
--
-- A field is { name = ..., byte = ..., bits = ..., doc = ... }, and a field of fewer than eight
-- bits also has bit = ..., the position of its lowest bit in the byte. `byte` is the first byte
-- of the field in the instruction, 1 to 11. A field of 16 bits takes two bytes, the low one
-- first. The check needs fields with the names relu (one bit), dst and length.
return {
  name = 'ADD', opcode = 0x05, engine = 'add',
  doc = '',          -- one or two sentences for the reference: what the instruction computes
  illegal = '',      -- the operands that the engine refuses, as the other entries state them
  fields = {
  },
}
