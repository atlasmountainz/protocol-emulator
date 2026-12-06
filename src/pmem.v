/*
 * Writable program memory: 384 words x 16 bits, loaded over the pins (see project.v).
 * Page 0 has 256 words (the whole 8-bit PC range); page 1 has 128 (P1_WORDS): in page 1, PC 128..255 read the
 * same words as PC 0..127. (A full second page of 256 words did not fit in the 8x4 tiles: docs/results.md.)
 *
 * Reads are combinational like the ROM. There is no reset: after power-up the contents are
 * undefined until the host loads them (tools/load_image.py pads page 0 with HALT up to 256 words,
 * so a program that runs off its end stops the CPU exactly as it does in the ROM; page 1 is loaded
 * only when the program uses it, docs/loading.md).
 */

`default_nettype none

module pmem (
    input  wire        clk,
    input  wire        we,
    input  wire [8:0]  waddr,        // {page, PC}; the loader never sends a page-1 PC of 128 or more
    input  wire [15:0] wdata,
    input  wire [8:0]  raddr,
    input  wire [143:0] raddr_rep,   // 16 copies of raddr, one per bit slice (fan-out)
    output wire [15:0] rdata
);
  localparam P1_WORDS = 128;
  localparam WORDS    = 256 + P1_WORDS;

  // the word index of a {page, PC} address: page 0 -> PC, page 1 -> 256 + PC mod P1_WORDS
  function [8:0] index;
    input [8:0] a;
    index = a[8] ? (9'd256 | (a[7:0] & (P1_WORDS - 1))) : {1'b0, a[7:0]};
  endfunction

  // One column per instruction bit, each read with its own copy of the address.
  genvar j;
  generate
    for (j = 0; j < 16; j = j + 1) begin : g_col
      reg [WORDS-1:0] col;
      always @(posedge clk) begin
        if (we) col[index(waddr)] <= wdata[j];
      end
      assign rdata[j] = col[index(raddr_rep[9*j+:9])];
    end
  endgenerate
  wire _unused = &{raddr, 1'b0};
endmodule
