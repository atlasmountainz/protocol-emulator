/*
 * Shared data memory: 16384 bytes, two IHP SRAM macros of 4096 words x 16 bits (RM_IHPSG13_1P_4096x16_c3_bm_bist, the
 * same foundry macro as the program memory, pmem.v): u_sram holds bytes 0..8191, u_sram_hi bytes 8192..16383.
 *
 * Within a macro, byte b is the low (b even) or high (b odd) byte of word b / 2; a write uses the macro's bit mask to
 * change only its byte. The macros register the address, the data and the controls on the rising clock edge and give
 * the word read during the following clock; the CPU starts the access at the edge between an XLD / XST
 * instruction's fetch and its execute (cpu.v), so a load's word is there during the execute clock. Only the macro
 * that holds the byte is enabled; the other keeps its output, and `hi_q` (which macro the last read went to) picks
 * the output. The loader writes here, one byte per strobe, after the program (docs/loading.md); there is no reset of
 * the contents.
 */

`default_nettype none

module xmem (
    input  wire        clk,
    input  wire        en,      // access at this clock edge
    input  wire        we,      // write wdata (else read)
    input  wire [13:0] addr,    // byte address
    input  wire [7:0]  wdata,
    output wire [15:0] rdata    // the word read: {byte 2k+1, byte 2k}
);
  wire [15:0] dout_lo, dout_hi;
  wire [15:0] bm = addr[0] ? 16'hFF00 : 16'h00FF;
  reg         hi_q;                  // the last read was from u_sram_hi
  always @(posedge clk) if (en && !we) hi_q <= addr[13];
  assign rdata = hi_q ? dout_hi : dout_lo;

  RM_IHPSG13_1P_4096x16_c3_bm_bist u_sram (
      .A_CLK      (clk),
      .A_MEN      (en & ~addr[13]),
      .A_WEN      (we),
      .A_REN      (~we),
      .A_ADDR     (addr[12:1]),
      .A_DIN      ({wdata, wdata}),
      .A_DLY      (1'b1),            // required by the macro's datasheet
      .A_DOUT     (dout_lo),
      .A_BM       (bm),
      .A_BIST_CLK (1'b0),
      .A_BIST_EN  (1'b0),
      .A_BIST_MEN (1'b0),
      .A_BIST_WEN (1'b0),
      .A_BIST_REN (1'b0),
      .A_BIST_ADDR(12'd0),
      .A_BIST_DIN (16'd0),
      .A_BIST_BM  (16'd0)
  );

  RM_IHPSG13_1P_4096x16_c3_bm_bist u_sram_hi (
      .A_CLK      (clk),
      .A_MEN      (en & addr[13]),
      .A_WEN      (we),
      .A_REN      (~we),
      .A_ADDR     (addr[12:1]),
      .A_DIN      ({wdata, wdata}),
      .A_DLY      (1'b1),
      .A_DOUT     (dout_hi),
      .A_BM       (bm),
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
