`default_nettype none
`timescale 1ns/1ns

// COMPUTE CORE
// > Handles processing 1 block at a time
// > The core also has it's own scheduler to manage control flow
// > Each core contains 1 fetcher & decoder, and register files, ALUs, LSUs, PC for each thread
module core #(
    parameter DATA_MEM_ADDR_BITS = 8,
    parameter DATA_MEM_DATA_BITS = 8,
    parameter PROGRAM_MEM_ADDR_BITS = 8,
    parameter PROGRAM_MEM_DATA_BITS = 20,
    parameter THREADS_PER_BLOCK = 4,
    parameter BLOCK_ID_BITS = 8,
    parameter INSTR_CACHE_LINES = 16
) (
    input wire clk,
    input wire reset,
    input wire icache_flush,   // invalidate the instruction cache

    // Kernel Execution
    input wire start,
    output wire done,

    // Block Metadata
    input wire [BLOCK_ID_BITS-1:0] block_id,
    input wire [$clog2(THREADS_PER_BLOCK):0] thread_count,

    // Program Memory
    output reg program_mem_read_valid,
    output reg [PROGRAM_MEM_ADDR_BITS-1:0] program_mem_read_address,
    input reg program_mem_read_ready,
    input reg [PROGRAM_MEM_DATA_BITS-1:0] program_mem_read_data,

    // Data Memory
    output reg [THREADS_PER_BLOCK-1:0] data_mem_read_valid,
    output reg [DATA_MEM_ADDR_BITS-1:0] data_mem_read_address [THREADS_PER_BLOCK-1:0],
    input reg [THREADS_PER_BLOCK-1:0] data_mem_read_ready,
    input reg [DATA_MEM_DATA_BITS-1:0] data_mem_read_data [THREADS_PER_BLOCK-1:0],
    output reg [THREADS_PER_BLOCK-1:0] data_mem_write_valid,
    output reg [DATA_MEM_ADDR_BITS-1:0] data_mem_write_address [THREADS_PER_BLOCK-1:0],
    output reg [DATA_MEM_DATA_BITS-1:0] data_mem_write_data [THREADS_PER_BLOCK-1:0],
    input reg [THREADS_PER_BLOCK-1:0] data_mem_write_ready
);
    // State
    reg [2:0] core_state;
    wire fetch_ready;
    reg [PROGRAM_MEM_DATA_BITS-1:0] instruction;
    wire [PROGRAM_MEM_DATA_BITS-1:0] instruction_next;   // decoded and registered below

    // Intermediate Signals
    localparam IMM_BITS = PROGRAM_MEM_DATA_BITS - 12;
    reg [PROGRAM_MEM_ADDR_BITS-1:0] current_pc;
    wire [PROGRAM_MEM_ADDR_BITS-1:0] next_pc[THREADS_PER_BLOCK-1:0];
    reg [DATA_MEM_DATA_BITS-1:0] rs[THREADS_PER_BLOCK-1:0];
    reg [DATA_MEM_DATA_BITS-1:0] rt[THREADS_PER_BLOCK-1:0];
    reg [2:0] nzp_val[THREADS_PER_BLOCK-1:0]; // per-thread NZP flags
    reg [DATA_MEM_DATA_BITS-1:0] rd_val[THREADS_PER_BLOCK-1:0]; // current value of Rd (accumulator for MAC)
    reg [1:0] lsu_state[THREADS_PER_BLOCK-1:0];
    reg [DATA_MEM_DATA_BITS-1:0] lsu_out[THREADS_PER_BLOCK-1:0];
    wire [DATA_MEM_DATA_BITS-1:0] alu_out[THREADS_PER_BLOCK-1:0];
    wire [THREADS_PER_BLOCK-1:0] alu_ready;   // multi-cycle ALU ops (MUL/MAC/DIV) hold EXECUTE until ready

    // Decoded Instruction Signals
    reg [3:0] decoded_rd_address;
    reg [3:0] decoded_rs_address;
    reg [3:0] decoded_rt_address;
    reg [2:0] decoded_nzp;
    reg [IMM_BITS-1:0] decoded_immediate;
    // Immediate sign-extended (or truncated) to the datapath width for CONST
    wire signed [IMM_BITS-1:0] decoded_immediate_signed = decoded_immediate;
    wire [DATA_MEM_DATA_BITS-1:0] decoded_immediate_ext = decoded_immediate_signed;

    // Decoded Control Signals
    reg decoded_reg_write_enable;           // Enable writing to a register
    reg decoded_mem_read_enable;            // Enable reading from memory
    reg decoded_mem_write_enable;           // Enable writing to memory
    reg decoded_nzp_write_enable;           // Enable writing to NZP register
    reg [1:0] decoded_reg_input_mux;        // Select input to register
    reg [3:0] decoded_alu_arithmetic_mux;   // Select arithmetic operation
    reg decoded_alu_output_mux;
    reg decoded_alu_use_imm;             // Select operation in ALU
    reg decoded_pc_mux;                     // Select source of next PC
    reg decoded_ret;

    // Fetcher
    fetcher #(
        .PROGRAM_MEM_ADDR_BITS(PROGRAM_MEM_ADDR_BITS),
        .PROGRAM_MEM_DATA_BITS(PROGRAM_MEM_DATA_BITS),
        .CACHE_LINES(INSTR_CACHE_LINES)
    ) fetcher_instance (
        .clk(clk),
        .reset(reset),
        .cache_flush(icache_flush),
        .core_state(core_state),
        .current_pc(current_pc),
        .mem_read_valid(program_mem_read_valid),
        .mem_read_address(program_mem_read_address),
        .mem_read_ready(program_mem_read_ready),
        .mem_read_data(program_mem_read_data),
        .fetcher_state(),
        .fetch_ready(fetch_ready),
        .instruction(instruction),
        .instruction_next(instruction_next)
    );

    // Decoder (combinational) fed with the NEXT instruction, then registered. The registered
    // signals equal decoder(instruction) in every cycle, but the decode logic is no longer on
    // the paths from the instruction register into the LSUs / memory controller / ALUs.
    wire [3:0] decoded_rd_address_c;
    wire [3:0] decoded_rs_address_c;
    wire [3:0] decoded_rt_address_c;
    wire [2:0] decoded_nzp_c;
    wire [IMM_BITS-1:0] decoded_immediate_c;
    wire decoded_reg_write_enable_c;
    wire decoded_mem_read_enable_c;
    wire decoded_mem_write_enable_c;
    wire decoded_nzp_write_enable_c;
    wire [1:0] decoded_reg_input_mux_c;
    wire [3:0] decoded_alu_arithmetic_mux_c;
    wire decoded_alu_output_mux_c;
    wire decoded_alu_use_imm_c;
    wire decoded_pc_mux_c;
    wire decoded_ret_c;
    decoder #(
        .PROGRAM_MEM_DATA_BITS(PROGRAM_MEM_DATA_BITS)
    ) decoder_instance (
        .instruction(instruction_next),
        .decoded_rd_address(decoded_rd_address_c),
        .decoded_rs_address(decoded_rs_address_c),
        .decoded_rt_address(decoded_rt_address_c),
        .decoded_nzp(decoded_nzp_c),
        .decoded_immediate(decoded_immediate_c),
        .decoded_reg_write_enable(decoded_reg_write_enable_c),
        .decoded_mem_read_enable(decoded_mem_read_enable_c),
        .decoded_mem_write_enable(decoded_mem_write_enable_c),
        .decoded_nzp_write_enable(decoded_nzp_write_enable_c),
        .decoded_reg_input_mux(decoded_reg_input_mux_c),
        .decoded_alu_arithmetic_mux(decoded_alu_arithmetic_mux_c),
        .decoded_alu_output_mux(decoded_alu_output_mux_c),
        .decoded_alu_use_imm(decoded_alu_use_imm_c),
        .decoded_pc_mux(decoded_pc_mux_c),
        .decoded_ret(decoded_ret_c)
    );

    always @(posedge clk) begin
        if (reset) begin
            decoded_rd_address <= 0;
            decoded_rs_address <= 0;
            decoded_rt_address <= 0;
            decoded_nzp <= 0;
            decoded_immediate <= 0;
            decoded_reg_write_enable <= 0;
            decoded_mem_read_enable <= 0;
            decoded_mem_write_enable <= 0;
            decoded_nzp_write_enable <= 0;
            decoded_reg_input_mux <= 0;
            decoded_alu_arithmetic_mux <= 0;
            decoded_alu_output_mux <= 0;
            decoded_alu_use_imm <= 0;
            decoded_pc_mux <= 0;
            decoded_ret <= 0;
        end else begin
            decoded_rd_address <= decoded_rd_address_c;
            decoded_rs_address <= decoded_rs_address_c;
            decoded_rt_address <= decoded_rt_address_c;
            decoded_nzp <= decoded_nzp_c;
            decoded_immediate <= decoded_immediate_c;
            decoded_reg_write_enable <= decoded_reg_write_enable_c;
            decoded_mem_read_enable <= decoded_mem_read_enable_c;
            decoded_mem_write_enable <= decoded_mem_write_enable_c;
            decoded_nzp_write_enable <= decoded_nzp_write_enable_c;
            decoded_reg_input_mux <= decoded_reg_input_mux_c;
            decoded_alu_arithmetic_mux <= decoded_alu_arithmetic_mux_c;
            decoded_alu_output_mux <= decoded_alu_output_mux_c;
            decoded_alu_use_imm <= decoded_alu_use_imm_c;
            decoded_pc_mux <= decoded_pc_mux_c;
            decoded_ret <= decoded_ret_c;
        end
    end

    // Scheduler
    scheduler #(
        .THREADS_PER_BLOCK(THREADS_PER_BLOCK),
        .PROGRAM_MEM_ADDR_BITS(PROGRAM_MEM_ADDR_BITS)
    ) scheduler_instance (
        .clk(clk),
        .reset(reset),
        .start(start),
        .fetch_ready(fetch_ready),
        .core_state(core_state),
        .decoded_mem_read_enable(decoded_mem_read_enable),
        .decoded_mem_write_enable(decoded_mem_write_enable),
        .decoded_ret(decoded_ret),
        .lsu_state(lsu_state),
        .exec_ready(alu_ready[0]),   // fixed-latency ops: thread 0 (always enabled) speaks for all
        .current_pc(current_pc),
        .next_pc(next_pc),
        .done(done)
    );

    // Dedicated ALU, LSU, registers, & PC unit for each thread this core has capacity for
    genvar i;
    generate
        for (i = 0; i < THREADS_PER_BLOCK; i = i + 1) begin : threads
            // ALU
            alu #(
                .DATA_BITS(DATA_MEM_DATA_BITS)
            ) alu_instance (
                .clk(clk),
                .reset(reset),
                .core_state(core_state),
                .alu_ready(alu_ready[i]),
                .decoded_alu_arithmetic_mux(decoded_alu_arithmetic_mux),
                .decoded_alu_output_mux(decoded_alu_output_mux),
                .decoded_alu_use_imm(decoded_alu_use_imm),
                .decoded_imm4(decoded_rt_address),
                .rs(rs[i]),
                .rt(rt[i]),
                .rd_val(rd_val[i]),
                .nzp(nzp_val[i]),
                .decoded_nzp(decoded_nzp),
                .alu_out(alu_out[i])
            );

            // LSU
            lsu #(
                .ADDR_BITS(DATA_MEM_ADDR_BITS),
                .DATA_BITS(DATA_MEM_DATA_BITS)
            ) lsu_instance (
                .clk(clk),
                .reset(reset),
                .enable(i < thread_count),
                .core_state(core_state),
                .decoded_mem_read_enable(decoded_mem_read_enable),
                .decoded_mem_write_enable(decoded_mem_write_enable),
                .mem_read_valid(data_mem_read_valid[i]),
                .mem_read_address(data_mem_read_address[i]),
                .mem_read_ready(data_mem_read_ready[i]),
                .mem_read_data(data_mem_read_data[i]),
                .mem_write_valid(data_mem_write_valid[i]),
                .mem_write_address(data_mem_write_address[i]),
                .mem_write_data(data_mem_write_data[i]),
                .mem_write_ready(data_mem_write_ready[i]),
                .rs(rs[i]),
                .rt(rt[i]),
                .lsu_state(lsu_state[i]),
                .lsu_out(lsu_out[i])
            );

            // Register File
            registers #(
                .THREADS_PER_BLOCK(THREADS_PER_BLOCK),
                .THREAD_ID(i),
                .DATA_BITS(DATA_MEM_DATA_BITS),
                .BLOCK_ID_BITS(BLOCK_ID_BITS)
            ) register_instance (
                .clk(clk),
                .reset(reset),
                .enable(i < thread_count),
                .block_id(block_id),
                .core_state(core_state),
                .decoded_reg_write_enable(decoded_reg_write_enable),
                .decoded_reg_input_mux(decoded_reg_input_mux),
                .decoded_rd_address(decoded_rd_address),
                .decoded_rs_address(decoded_rs_address),
                .decoded_rt_address(decoded_rt_address),
                .decoded_immediate(decoded_immediate_ext),
                .alu_out(alu_out[i]),
                .alu_ready(alu_ready[i]),
                .lsu_out(lsu_out[i]),
                .rs(rs[i]),
                .rt(rt[i]),
                .rd_val(rd_val[i])
            );

            // Program Counter
            pc #(
                .DATA_MEM_DATA_BITS(DATA_MEM_DATA_BITS),
                .PROGRAM_MEM_ADDR_BITS(PROGRAM_MEM_ADDR_BITS),
                .IMM_BITS(IMM_BITS)
            ) pc_instance (
                .clk(clk),
                .reset(reset),
                .enable(i < thread_count),
                .core_state(core_state),
                .decoded_nzp(decoded_nzp),
                .decoded_immediate(decoded_immediate),
                .decoded_nzp_write_enable(decoded_nzp_write_enable),
                .decoded_pc_mux(decoded_pc_mux),
                .alu_out(alu_out[i]),
                .current_pc(current_pc),
                .next_pc(next_pc[i]),
                .nzp_out(nzp_val[i])
            );
        end
    endgenerate
endmodule
