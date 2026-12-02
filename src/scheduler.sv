`default_nettype none
`timescale 1ns/1ns

// SCHEDULER
// > Manages the entire control flow of a single compute core processing 1 block
// 1. FETCH   - Retrieve the instruction at the current PC (1 cycle on an instruction-cache hit)
// 2. REQUEST - The instruction is decoded combinationally; read operands from the registers and,
//              for LDR/STR, start the LSU requests
// 3. WAIT    - Only for LDR/STR: wait for all async memory requests to resolve
// 4. EXECUTE - ALU / PC result is latched: register write, NZP flags and the next PC
// > An ALU instruction therefore takes 3 cycles (FETCH, REQUEST, EXECUTE) on a cache hit.
// > Each core has it's own scheduler where multiple threads can be processed with
//   the same control flow at once.
// > Technically, different instructions can branch to different PCs, requiring "branch divergence." In
//   this minimal implementation, we assume no branch divergence (naive approach for simplicity)
module scheduler #(
    parameter THREADS_PER_BLOCK = 4,
    parameter PROGRAM_MEM_ADDR_BITS = 8
) (
    input wire clk,
    input wire reset,
    input wire start,
    
    // Control Signals
    input reg decoded_mem_read_enable,
    input reg decoded_mem_write_enable,
    input reg decoded_ret,

    // Memory Access State
    input wire fetch_ready,   // instruction for current_pc is available (cache hit or fetch finished)
    input reg [1:0] lsu_state [THREADS_PER_BLOCK-1:0],
    input wire exec_ready,    // ALU result is final (multi-cycle MUL/MAC/DIV hold EXECUTE until then)

    // Current & Next PC
    output reg [PROGRAM_MEM_ADDR_BITS-1:0] current_pc,
    input reg [PROGRAM_MEM_ADDR_BITS-1:0] next_pc [THREADS_PER_BLOCK-1:0],

    // Execution State
    output reg [2:0] core_state,
    output reg done
);
    localparam IDLE = 3'b000, // Waiting to start
        FETCH = 3'b001,       // Fetch instructions (instruction cache / program memory)
        REQUEST = 3'b011,     // Decode (combinational) + request data from registers or memory
        WAIT = 3'b100,        // Wait for response from memory (LDR/STR only)
        EXECUTE = 3'b101,     // Execute ALU and PC calculations, write registers / NZP / PC
        DONE = 3'b111;        // Done executing this block

    always @(posedge clk) begin 
        if (reset) begin
            current_pc <= 0;
            core_state <= IDLE;
            done <= 0;
        end else begin 
            case (core_state)
                IDLE: begin
                    // Here after reset (before kernel is launched, or after previous block has been processed)
                    if (start) begin 
                        core_state <= FETCH;
                    end
                end
                FETCH: begin 
                    if (fetch_ready) begin 
                        core_state <= REQUEST;
                    end
                end
                REQUEST: begin 
                    // Only memory instructions need to wait for the LSUs
                    if (decoded_mem_read_enable || decoded_mem_write_enable) begin
                        core_state <= WAIT;
                    end else begin
                        core_state <= EXECUTE;
                    end
                end
                WAIT: begin
                    // Wait for all LSUs to finish their request before continuing
                    reg any_lsu_waiting = 1'b0;
                    for (int i = 0; i < THREADS_PER_BLOCK; i++) begin
                        // Make sure no lsu_state = REQUESTING or WAITING
                        if (lsu_state[i] == 2'b01 || lsu_state[i] == 2'b10) begin
                            any_lsu_waiting = 1'b1;
                            break;
                        end
                    end

                    // If no LSU is waiting for a response, move onto the next stage
                    if (!any_lsu_waiting) begin
                        core_state <= EXECUTE;
                    end
                end
                EXECUTE: if (exec_ready) begin
                    if (decoded_ret) begin
                        // If we reach a RET instruction, this block is done executing
                        done <= 1;
                        core_state <= DONE;
                    end else begin 
                        // TODO: Branch divergence. For now assume all next_pc converge.
                        // Thread 0 is always enabled, so it is the reference (the last
                        // thread is disabled in a partially filled block).
                        current_pc <= next_pc[0];
                        core_state <= FETCH;
                    end
                end
                DONE: begin 
                    // no-op
                end
            endcase
        end
    end
endmodule
