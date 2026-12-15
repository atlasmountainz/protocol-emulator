/*
 * Shared data memory: 8192 bytes (4096 words x 16 bits), one IHP SRAM macro (RM_IHPSG13_1P_4096x16_c3_bm_bist, the
 * same foundry macro as the program memory, pmem.v).
 *
 * Byte b is the low (b even) or high (b odd) byte of word b / 2. A write uses the macro's bit mask to change only
 * its byte. The macro registers the address, the data and the controls on the rising clock edge and gives the
 * word read during the following clock; the CPU starts the access at the edge between an XLD / XST instruction's
 * fetch and its execute (cpu.v), so a load's word is there during the execute clock. Without an access the macro
 * is not enabled and keeps its last output. The loader writes here, one byte per strobe, after the program
 * (docs/loading.md); there is no reset of the contents.
 */

`default_nettype none

module xmem (
    input  wire        clk,
    input  wire        en,      // access at this clock edge
    input  wire        we,      // write wdata (else read)
    input  wire [12:0] addr,    // byte address
    input  wire [7:0]  wdata,
    output wire [15:0] rdata    // the word read: {byte 2k+1, byte 2k}
);
  RM_IHPSG13_1P_4096x16_c3_bm_bist u_sram (
      .A_CLK      (clk),
      .A_MEN      (en),
      .A_WEN      (we),
      .A_REN      (~we),
      .A_ADDR     (addr[12:1]),
      .A_DIN      ({wdata, wdata}),
      .A_DLY      (1'b1),            // required by the macro's datasheet
      .A_DOUT     (rdata),
      .A_BM       (addr[0] ? 16'hFF00 : 16'h00FF),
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
