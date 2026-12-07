# usb_cdc

A USB 2.0 full-speed device with a CDC-ACM serial port, in Verilog, by ulixxe:
https://github.com/ulixxe/usb_cdc, commit `6798bf4` (2024-03-10), the files of its folder
`usb_cdc/`, unchanged. MIT licence (LICENSE in this folder).

The Fomu designs of this repository use it as their link to the PC (rtl/fomu/fomu_usb.sv). The
host model of the same project (examples/common/hdl: usb_test_1ch.v, usb_tasks.v, usb_rx_tasks.v,
sim_tasks.v) is in tb/fomu, also unchanged, with the same licence.
