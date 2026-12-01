`default_nettype none
`timescale 1ns/1ns

// PROGRAM COUNTER
// > Calculates the next PC for each thread to update to (but currently we assume all threads
//   update to the same PC and don't support branch divergence)
// > Currently, each thread in each core has it's own calculation for next PC
// > The NZP register value is set by the CMP instruction (based on >/=/< comparison) to 
//   initiate the BRnzp instruction for branching
module pc #(
    parameter DATA_MEM_DATA_BITS = 8,
    parameter PROGRAM_MEM_ADDR_BITS = 8,
    parameter IMM_BITS = 8
) (
    input wire clk,
    input wire reset,
    input wire enable, // If current block has less threads then block size, some PCs will be inactive

    // State
    input reg [2:0] core_state,

    // Control Signals
    input reg [2:0] decoded_nzp,
    input reg [IMM_BITS-1:0] decoded_immediate,   // branch target (truncated to the PC width)
    input reg decoded_nzp_write_enable,
    input reg decoded_pc_mux, 

    // ALU Output - used for alu_out[2:0] to compare with NZP register
    input reg [DATA_MEM_DATA_BITS-1:0] alu_out,

    // Current & Next PCs
    input reg [PROGRAM_MEM_ADDR_BITS-1:0] current_pc,
    output reg [PROGRAM_MEM_ADDR_BITS-1:0] next_pc,

    // This thread's NZP flags (used by SEL)
    output wire [2:0] nzp_out
);
    reg [2:0] nzp;
    assign nzp_out = nzp;

    // Next PC is combinational: the branch target when a BRnzp matches the flags set by an
    // earlier CMP, otherwise PC + 1. The scheduler latches it at the end of EXECUTE.
    always @* begin
        if (decoded_pc_mux && ((nzp & decoded_nzp) != 3'b0))
            next_pc = decoded_immediate;
        else
            next_pc = current_pc + 1;
    end

    always @(posedge clk) begin
        if (reset) begin
            nzp <= 3'b0;
        end else if (enable) begin
            // Write the NZP flags at the end of EXECUTE on a CMP instruction
            if (core_state == 3'b101 && decoded_nzp_write_enable)
                nzp <= alu_out[2:0];
        end
    end

endmodule
