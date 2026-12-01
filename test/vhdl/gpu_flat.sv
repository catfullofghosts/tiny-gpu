`default_nettype none
`timescale 1ns/1ns

// Flattened wrapper around gpu so a VHDL testbench can instantiate it.
// Mixed-language instantiation can't connect unpacked-array ports, so each array
// is packed into one vector: channel i occupies bits [i*W +: W] (channel 0 = LSBs).
module gpu_flat #(
    parameter DATA_MEM_ADDR_BITS = 8,
    parameter DATA_MEM_DATA_BITS = 8,
    parameter DATA_MEM_NUM_CHANNELS = 4,
    parameter PROGRAM_MEM_ADDR_BITS = 8,
    parameter PROGRAM_MEM_DATA_BITS = 20,
    parameter PROGRAM_MEM_NUM_CHANNELS = 1,
    parameter NUM_CORES = 2,
    parameter THREADS_PER_BLOCK = 4,
    parameter THREAD_COUNT_BITS = 8,
    parameter INSTR_CACHE_LINES = 32
) (
    input wire clk,
    input wire reset,
    input wire start,
    output wire done,
    input wire device_control_write_enable,
    input wire [THREAD_COUNT_BITS-1:0] device_control_data,

    output wire [PROGRAM_MEM_NUM_CHANNELS-1:0] program_mem_read_valid,
    output wire [PROGRAM_MEM_NUM_CHANNELS*PROGRAM_MEM_ADDR_BITS-1:0] program_mem_read_address,
    input wire [PROGRAM_MEM_NUM_CHANNELS-1:0] program_mem_read_ready,
    input wire [PROGRAM_MEM_NUM_CHANNELS*PROGRAM_MEM_DATA_BITS-1:0] program_mem_read_data,

    output wire [DATA_MEM_NUM_CHANNELS-1:0] data_mem_read_valid,
    output wire [DATA_MEM_NUM_CHANNELS*DATA_MEM_ADDR_BITS-1:0] data_mem_read_address,
    input wire [DATA_MEM_NUM_CHANNELS-1:0] data_mem_read_ready,
    input wire [DATA_MEM_NUM_CHANNELS*DATA_MEM_DATA_BITS-1:0] data_mem_read_data,
    output wire [DATA_MEM_NUM_CHANNELS-1:0] data_mem_write_valid,
    output wire [DATA_MEM_NUM_CHANNELS*DATA_MEM_ADDR_BITS-1:0] data_mem_write_address,
    output wire [DATA_MEM_NUM_CHANNELS*DATA_MEM_DATA_BITS-1:0] data_mem_write_data,
    input wire [DATA_MEM_NUM_CHANNELS-1:0] data_mem_write_ready
);
    wire [PROGRAM_MEM_ADDR_BITS-1:0] p_raddr [PROGRAM_MEM_NUM_CHANNELS-1:0];
    wire [PROGRAM_MEM_DATA_BITS-1:0] p_rdata [PROGRAM_MEM_NUM_CHANNELS-1:0];
    wire [DATA_MEM_ADDR_BITS-1:0] d_raddr [DATA_MEM_NUM_CHANNELS-1:0];
    wire [DATA_MEM_DATA_BITS-1:0] d_rdata [DATA_MEM_NUM_CHANNELS-1:0];
    wire [DATA_MEM_ADDR_BITS-1:0] d_waddr [DATA_MEM_NUM_CHANNELS-1:0];
    wire [DATA_MEM_DATA_BITS-1:0] d_wdata [DATA_MEM_NUM_CHANNELS-1:0];

    genvar i;
    generate
        for (i = 0; i < PROGRAM_MEM_NUM_CHANNELS; i = i + 1) begin : g_prog
            assign program_mem_read_address[i*PROGRAM_MEM_ADDR_BITS +: PROGRAM_MEM_ADDR_BITS] = p_raddr[i];
            assign p_rdata[i] = program_mem_read_data[i*PROGRAM_MEM_DATA_BITS +: PROGRAM_MEM_DATA_BITS];
        end
        for (i = 0; i < DATA_MEM_NUM_CHANNELS; i = i + 1) begin : g_data
            assign data_mem_read_address[i*DATA_MEM_ADDR_BITS +: DATA_MEM_ADDR_BITS] = d_raddr[i];
            assign d_rdata[i] = data_mem_read_data[i*DATA_MEM_DATA_BITS +: DATA_MEM_DATA_BITS];
            assign data_mem_write_address[i*DATA_MEM_ADDR_BITS +: DATA_MEM_ADDR_BITS] = d_waddr[i];
            assign data_mem_write_data[i*DATA_MEM_DATA_BITS +: DATA_MEM_DATA_BITS] = d_wdata[i];
        end
    endgenerate

    gpu #(
        .DATA_MEM_ADDR_BITS(DATA_MEM_ADDR_BITS),
        .DATA_MEM_DATA_BITS(DATA_MEM_DATA_BITS),
        .DATA_MEM_NUM_CHANNELS(DATA_MEM_NUM_CHANNELS),
        .PROGRAM_MEM_ADDR_BITS(PROGRAM_MEM_ADDR_BITS),
        .PROGRAM_MEM_DATA_BITS(PROGRAM_MEM_DATA_BITS),
        .PROGRAM_MEM_NUM_CHANNELS(PROGRAM_MEM_NUM_CHANNELS),
        .NUM_CORES(NUM_CORES),
        .THREADS_PER_BLOCK(THREADS_PER_BLOCK),
        .THREAD_COUNT_BITS(THREAD_COUNT_BITS),
        .INSTR_CACHE_LINES(INSTR_CACHE_LINES)
    ) u_gpu (
        .clk(clk), .reset(reset), .start(start), .done(done),
        .device_control_write_enable(device_control_write_enable),
        .device_control_data(device_control_data),
        .program_mem_read_valid(program_mem_read_valid),
        .program_mem_read_address(p_raddr),
        .program_mem_read_ready(program_mem_read_ready),
        .program_mem_read_data(p_rdata),
        .data_mem_read_valid(data_mem_read_valid),
        .data_mem_read_address(d_raddr),
        .data_mem_read_ready(data_mem_read_ready),
        .data_mem_read_data(d_rdata),
        .data_mem_write_valid(data_mem_write_valid),
        .data_mem_write_address(d_waddr),
        .data_mem_write_data(d_wdata),
        .data_mem_write_ready(data_mem_write_ready)
    );
endmodule
