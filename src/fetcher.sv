`default_nettype none
`timescale 1ns/1ns

// INSTRUCTION FETCHER
// > Retrieves the instruction at the current PC
// > Each core has it's own fetcher with a small direct-mapped instruction cache (one
//   instruction per line). A hit is served in the same cycle the core enters FETCH; a miss
//   goes to program memory and fills the line.
// > The cache keeps its contents across core resets (the core is reset between blocks), and is
//   invalidated only by cache_flush (GPU reset / new kernel launch via the DCR).
module fetcher #(
    parameter PROGRAM_MEM_ADDR_BITS = 8,
    parameter PROGRAM_MEM_DATA_BITS = 20,
    parameter CACHE_LINES = 32            // number of cache lines (power of 2)
) (
    input wire clk,
    input wire reset,
    input wire cache_flush,
    
    // Execution State
    input reg [2:0] core_state,
    input reg [PROGRAM_MEM_ADDR_BITS-1:0] current_pc,

    // Program Memory
    output reg mem_read_valid,
    output reg [PROGRAM_MEM_ADDR_BITS-1:0] mem_read_address,
    input reg mem_read_ready,
    input reg [PROGRAM_MEM_DATA_BITS-1:0] mem_read_data,

    // Fetcher Output
    output reg [2:0] fetcher_state,
    output wire fetch_ready,      // instruction for current_pc is (or is becoming) available
    output reg [PROGRAM_MEM_DATA_BITS-1:0] instruction,
    output reg [PROGRAM_MEM_DATA_BITS-1:0] instruction_next   // value `instruction` takes after this clock edge
);
    localparam IDLE = 3'b000, 
        FETCHING = 3'b001, 
        FETCHED = 3'b010;

    localparam IDX_BITS = $clog2(CACHE_LINES);
    localparam TAG_BITS = (PROGRAM_MEM_ADDR_BITS > IDX_BITS) ? PROGRAM_MEM_ADDR_BITS - IDX_BITS : 1;

    reg [PROGRAM_MEM_DATA_BITS-1:0] cache_data [CACHE_LINES-1:0];
    reg [TAG_BITS-1:0] cache_tag [CACHE_LINES-1:0];
    reg [CACHE_LINES-1:0] cache_valid;
    initial cache_valid = 0;

    wire [31:0] index = current_pc % CACHE_LINES;
    wire [TAG_BITS-1:0] tag = current_pc / CACHE_LINES;
    wire hit = cache_valid[index] && (cache_tag[index] == tag);

    // The scheduler can leave FETCH when we hit in the cache, or once a miss has been filled
    assign fetch_ready = (fetcher_state == IDLE && hit) || (fetcher_state == FETCHED);

    // The instruction register's next value, exposed so the core can decode it and register the
    // decoded control signals on the same edge (decode is then off the REQUEST-cycle paths).
    always @* begin
        instruction_next = instruction;
        case (fetcher_state)
            IDLE:     if (core_state == 3'b001 && hit) instruction_next = cache_data[index];  // 1-cycle fetch
            FETCHING: if (mem_read_ready) instruction_next = mem_read_data;                   // miss filled
            default: ;
        endcase
    end

    always @(posedge clk) begin
        if (reset) begin
            fetcher_state <= IDLE;
            mem_read_valid <= 0;
            mem_read_address <= 0;
            instruction <= {PROGRAM_MEM_DATA_BITS{1'b0}};
        end else begin
            instruction <= instruction_next;
            case (fetcher_state)
                IDLE: begin
                    // Start fetching when core_state = FETCH
                    if (core_state == 3'b001) begin
                        if (hit) begin
                            // instruction loads from the cache (see instruction_next)
                        end else begin
                            fetcher_state <= FETCHING;
                            mem_read_valid <= 1;
                            mem_read_address <= current_pc;
                        end
                    end
                end
                FETCHING: begin
                    // Wait for response from program memory
                    if (mem_read_ready) begin
                        fetcher_state <= FETCHED;
                        mem_read_valid <= 0;
                        cache_data[index] <= mem_read_data;
                        cache_tag[index] <= tag;
                        cache_valid[index] <= 1;
                    end
                end
                FETCHED: begin
                    // Back to IDLE once the core has moved on to REQUEST
                    if (core_state == 3'b011) begin 
                        fetcher_state <= IDLE;
                    end
                end
            endcase
        end

        // Invalidate last so it wins over a fill on the same edge
        if (cache_flush) cache_valid <= 0;
    end
endmodule
