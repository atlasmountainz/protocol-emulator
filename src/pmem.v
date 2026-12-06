/*
 * Writable program memory: 512 words x 16 bits (two pages of 256), loaded over the pins (see project.v).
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
    input  wire [8:0]  waddr,
    input  wire [15:0] wdata,
    input  wire [8:0]  raddr,
    input  wire [143:0] raddr_rep,   // 16 copies of raddr, one per bit slice (fan-out)
    output wire [15:0] rdata
);
  // One 512-bit column per instruction bit, each read with its own copy of the address.
  genvar j;
  generate
    for (j = 0; j < 16; j = j + 1) begin : g_col
      reg [511:0] col;
      always @(posedge clk) begin
        if (we) col[waddr] <= wdata[j];
      end
      assign rdata[j] = col[raddr_rep[9*j+:9]];
    end
  endgenerate
  wire _unused = &{raddr, 1'b0};
endmodule
