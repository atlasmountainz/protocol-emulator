/*
 * A copy of the 9-bit fetch address ({page, PC}), kept separate so it cannot be merged with the
 * others. The program-memory read (512:1 mux per bit) needs the address on thousands of mux
 * selects; one flop driving them through a long chain of buffers was the critical path of an
 * earlier version of the design. Each of the 16 copies drives one bit slice of the memory.
 *
 * keep_hierarchy stops synthesis from noticing that the copies are identical and merging them.
 */

`default_nettype none

(* keep_hierarchy *)
module pc_rep (
    input  wire       clk,
    input  wire       rst_n,
    input  wire [8:0] d,
    output reg  [8:0] q
);
  always @(posedge clk) begin
    if (!rst_n) q <= 9'd0;
    else q <= d;
  end
endmodule
