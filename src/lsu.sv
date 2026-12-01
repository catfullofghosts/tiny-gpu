`default_nettype none
`timescale 1ns/1ns

// LOAD-STORE UNIT
// > Handles asynchronous memory load and store operations and waits for response
// > Each thread in each core has it's own LSU
// > LDR, STR instructions are executed here
module lsu #(
    parameter ADDR_BITS = 8,
    parameter DATA_BITS = 8
) (
    input wire clk,
    input wire reset,
    input wire enable, // If current block has less threads then block size, some LSUs will be inactive

    // State
    input reg [2:0] core_state,

    // Memory Control Sgiansl
    input reg decoded_mem_read_enable,
    input reg decoded_mem_write_enable,

    // Registers
    input reg [DATA_BITS-1:0] rs,   // address (zero-extended / truncated to ADDR_BITS)
    input reg [DATA_BITS-1:0] rt,

    // Data Memory
    output reg mem_read_valid,
    output reg [ADDR_BITS-1:0] mem_read_address,
    input reg mem_read_ready,
    input reg [DATA_BITS-1:0] mem_read_data,
    output reg mem_write_valid,
    output reg [ADDR_BITS-1:0] mem_write_address,
    output reg [DATA_BITS-1:0] mem_write_data,
    input reg mem_write_ready,

    // LSU Outputs
    output reg [1:0] lsu_state,
    output reg [DATA_BITS-1:0] lsu_out
);
    localparam IDLE = 2'b00, REQUESTING = 2'b01, WAITING = 2'b10, DONE = 2'b11;

    // The request is driven combinationally from the LSU state and the (already latched) rs/rt,
    // so it is visible to the memory controller in the cycle right after REQUEST instead of one
    // cycle later. REQUESTING and WAITING both hold the request up; it drops when the ack lands.
    wire req_active = enable && (lsu_state == REQUESTING || lsu_state == WAITING);
    always @* begin
        mem_read_valid = req_active && decoded_mem_read_enable;
        mem_read_address = rs;
        mem_write_valid = req_active && decoded_mem_write_enable;
        mem_write_address = rs;
        mem_write_data = rt;
    end

    always @(posedge clk) begin
        if (reset) begin
            lsu_state <= IDLE;
            lsu_out <= 0;
        end else if (enable) begin
            if (decoded_mem_read_enable || decoded_mem_write_enable) begin
                case (lsu_state)
                    IDLE: begin
                        // Only start when core_state = REQUEST (rs/rt are latched on this same edge)
                        if (core_state == 3'b011) begin 
                            lsu_state <= REQUESTING;
                        end
                    end
                    REQUESTING: begin 
                        lsu_state <= WAITING;
                    end
                    WAITING: begin
                        if (decoded_mem_read_enable ? mem_read_ready : mem_write_ready) begin
                            if (decoded_mem_read_enable) lsu_out <= mem_read_data;
                            lsu_state <= DONE;
                        end
                    end
                    DONE: begin 
                        // Reset when core_state = EXECUTE (the result is consumed on this edge)
                        if (core_state == 3'b101) begin 
                            lsu_state <= IDLE;
                        end
                    end
                endcase
            end
        end
    end
endmodule
