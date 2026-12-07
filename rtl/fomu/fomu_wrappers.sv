// The designs with a program on a Fomu besides the INT8 one: a choice of engines for fomu_npu_top.
module fomu_bnn_top (input wire clki, inout wire usb_dp, inout wire usb_dn, output wire usb_dp_pu,
                     output wire rgb0, output wire rgb1, output wire rgb2);
  fomu_npu_top #(.HAS_MATVEC(1'b0), .HAS_BNN(1'b1), .HAS_DUAL(1'b0), .HAS_STAGE(1'b0)) u_top (.*);
endmodule
module fomu_cnn_top (input wire clki, inout wire usb_dp, inout wire usb_dn, output wire usb_dp_pu,
                     output wire rgb0, output wire rgb1, output wire rgb2);
  fomu_npu_top #(.HAS_MATVEC(1'b1), .HAS_CONV(1'b1), .HAS_DUAL(1'b0), .HAS_STAGE(1'b0)) u_top (.*);
endmodule
