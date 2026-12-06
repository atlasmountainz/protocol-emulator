/*
 * Program memory: 4096 words x 16 bits (16 pages of 256), one IHP SRAM macro
 * (RM_IHPSG13_1P_4096x16_c3_bm_bist, a foundry macro of the PDK; files in macro/, simulation model in test/models/).
 *
 * The macro registers its address (and, for a write, the data) on the rising clock edge and gives the word during
 * the following clock. The CPU's fetch address is a register too (cpu.v: fa, loaded from fa_next), so the SRAM is
 * given the CPU's next fetch address (raddr_next = fetch_next) and returns the instruction at the CPU's current
 * fetch address during exactly the clock in which the flip-flop memory of earlier versions returned it: every
 * instruction keeps its timing. While the loader writes (we), the address is the write address instead; the CPU
 * is held in reset then. There is no reset of the contents: the host loads them (docs/loading.md).
 */

`default_nettype none

module pmem (
    input  wire        clk,
    input  wire        we,           // write wdata at waddr at this clock edge (loader)
    input  wire [11:0] waddr,        // {page, PC}
    input  wire [15:0] wdata,
    input  wire [11:0] raddr_next,   // the fetch address the CPU takes at this clock edge
    output wire [15:0] rdata         // the word at the CPU's current fetch address
);
  RM_IHPSG13_1P_4096x16_c3_bm_bist u_sram (
      .A_CLK      (clk),
      .A_MEN      (1'b1),
      .A_WEN      (we),
      .A_REN      (~we),
      .A_ADDR     (we ? waddr : raddr_next),
      .A_DIN      (wdata),
      .A_DLY      (1'b1),            // required by the macro's datasheet
      .A_DOUT     (rdata),
      .A_BM       (16'hFFFF),
      .A_BIST_CLK (1'b0),
      .A_BIST_EN  (1'b0),
      .A_BIST_MEN (1'b0),
      .A_BIST_WEN (1'b0),
      .A_BIST_REN (1'b0),
      .A_BIST_ADDR(12'd0),
      .A_BIST_DIN (16'd0),
      .A_BIST_BM  (16'd0)
  );
endmodule
