// Black box of the IHP SRAM macro for synthesis (the layout comes from macro/RM_IHPSG13_1P_4096x16_c3_bm_bist/,
// see src/config.json "MACROS"). The simulation model is test/models/RM_IHPSG13_1P_4096x16_c3_bm_bist.v.
(* blackbox *)
module RM_IHPSG13_1P_4096x16_c3_bm_bist (
    input  A_CLK,
    input  A_MEN,
    input  A_WEN,
    input  A_REN,
    input  [11:0] A_ADDR,
    input  [15:0] A_DIN,
    input  A_DLY,
    output [15:0] A_DOUT,
    input  [15:0] A_BM,
    input  A_BIST_CLK,
    input  A_BIST_EN,
    input  A_BIST_MEN,
    input  A_BIST_WEN,
    input  A_BIST_REN,
    input  [11:0] A_BIST_ADDR,
    input  [15:0] A_BIST_DIN,
    input  [15:0] A_BIST_BM
);
endmodule
