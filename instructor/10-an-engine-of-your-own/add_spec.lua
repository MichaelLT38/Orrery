-- Lab 10, a solution: the entry of the instruction ADD for the interface definition. The fields
-- are where the other instructions have fields of the same name: flags in byte 1, dst in byte 3,
-- a length in bytes 5 and 6.
return {
  name = 'ADD', opcode = 0x05, engine = 'add',
  doc = 'The sum of the two activation buffers, value by value: dst[i] = saturate8(A[i] + B[i]); optional ReLU. The other buffer and the values from `length` on are not changed.',
  illegal = 'length = 0 or above 2048; a dst other than 1 or 2.',
  fields = {
    { name = 'relu',   byte = 1, bit = 0, bits = 1, doc = 'Apply ReLU after saturation.' },
    { name = 'dst',    byte = 3, bits = 8,  doc = 'Destination buffer id, 1 or 2.' },
    { name = 'length', byte = 5, bits = 16, doc = 'Number of values.' },
  },
}
