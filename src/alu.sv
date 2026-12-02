`default_nettype none
`timescale 1ns/1ns

// ARITHMETIC-LOGIC UNIT
// > Executes computations on register values
// > Each thread in each core has it's own ALU
// > The core latches alu_out (register write, NZP, PC) at the end of the last EXECUTE cycle,
//   which is the cycle where alu_ready is high.
//
// Timing structure (keeps the register -> ALU -> register path short):
//   * single-cycle ops (ADD, SUB, logic, shifts, MIN/MAX, MOV, SEL, CMP): purely combinational,
//     alu_ready is always 1, so EXECUTE lasts 1 cycle.
//   * MUL / MAC: the product is registered first (maps onto the DSP multiplier register), then
//     the accumulate happens in the next cycle. EXECUTE lasts 2 cycles.
//   * DIV: unsigned restoring divider, 1 quotient bit per cycle. EXECUTE lasts DATA_BITS + 2 cycles.
//     Division by zero returns all ones (quotient) rather than X.
// > The latency of every op is fixed (independent of the data), so all threads in a core finish
//   together and the scheduler only needs to look at one thread's alu_ready.
module alu #(
    parameter DATA_BITS = 8   // width of the datapath (shift amounts use $clog2(DATA_BITS) bits)
) (
    input wire clk,
    input wire reset,
    input reg [2:0] core_state,        // multi-cycle ops only run while core_state == EXECUTE

    input reg [3:0] decoded_alu_arithmetic_mux,
    input reg decoded_alu_output_mux,
    input reg decoded_alu_use_imm,     // Use decoded_imm4 (sign-extended) instead of rt as operand B
    input reg [3:0] decoded_imm4,

    input reg [DATA_BITS-1:0] rs,
    input reg [DATA_BITS-1:0] rt,
    input reg [2:0] nzp,           // this thread's NZP flags (set by CMP), used by SEL
    input reg [2:0] decoded_nzp,   // condition mask for SEL
    input reg [DATA_BITS-1:0] rd_val, // current Rd value, used as the accumulator by MAC
    output wire alu_ready,         // alu_out is final (always 1 for single-cycle ops)
    output wire [DATA_BITS-1:0] alu_out
);
    localparam ADD = 4'd0,
        SUB = 4'd1,
        MUL = 4'd2,
        DIV = 4'd3,
        AND = 4'd4,
        OR  = 4'd5,
        XOR = 4'd6,
        NOT = 4'd7,
        MIN = 4'd8,  // signed
        MAX = 4'd9,  // signed
        MAC = 4'd10, // Rd = Rd + Rs * Rt
        SHL = 4'd11, // Rs << B[2:0]
        SHR = 4'd12, // logical Rs >> B[2:0]
        SAR = 4'd13, // arithmetic Rs >>> B[2:0]
        MOV = 4'd14, // Rs
        SEL = 4'd15; // ((nzp & mask) != 0) ? Rs : Rt

    localparam EXECUTE = 3'b101;
    wire in_exec = (core_state == EXECUTE);

    wire is_mul = !decoded_alu_output_mux && (decoded_alu_arithmetic_mux == MUL || decoded_alu_arithmetic_mux == MAC);
    wire is_div = !decoded_alu_output_mux && (decoded_alu_arithmetic_mux == DIV);

    // ------------------------------------------------------------------
    // MUL / MAC: stage 1 registers the product, stage 2 (alu_out) accumulates
    // ------------------------------------------------------------------
    reg [DATA_BITS-1:0] prod;
    reg mul_done;
    always @(posedge clk) begin
        if (reset || !in_exec) begin
            mul_done <= 1'b0;
        end else if (is_mul && !mul_done) begin
            prod <= rs * rt;
            mul_done <= 1'b1;
        end
    end

    // ------------------------------------------------------------------
    // DIV: restoring divider, one quotient bit per cycle
    // ------------------------------------------------------------------
    localparam CNT_BITS = $clog2(DATA_BITS + 1);
    reg [DATA_BITS-1:0] quo;        // starts as the dividend, shifts in quotient bits from the LSB
    reg [DATA_BITS-1:0] rem;
    reg [CNT_BITS-1:0] div_cnt;
    reg div_run, div_done;

    wire [DATA_BITS:0] rem_shift = {rem, quo[DATA_BITS-1]};
    wire div_ge = (rem_shift >= {1'b0, rt});
    wire [DATA_BITS:0] rem_sub = rem_shift - {1'b0, rt};

    always @(posedge clk) begin
        if (reset || !in_exec) begin
            div_run <= 1'b0;
            div_done <= 1'b0;
        end else if (is_div && !div_run && !div_done) begin
            // load
            quo <= rs;
            rem <= 0;
            div_cnt <= 0;
            div_run <= 1'b1;
        end else if (div_run) begin
            rem <= div_ge ? rem_sub[DATA_BITS-1:0] : rem_shift[DATA_BITS-1:0];
            quo <= {quo[DATA_BITS-2:0], div_ge};
            div_cnt <= div_cnt + 1'b1;
            if (div_cnt == DATA_BITS - 1) begin
                div_run <= 1'b0;
                div_done <= 1'b1;
            end
        end
    end

    assign alu_ready = is_mul ? mul_done : is_div ? div_done : 1'b1;

    // Operand B: register Rt, or a sign-extended 4-bit immediate (ADDI / shift-by-constant)
    wire signed [3:0] imm4_signed = decoded_imm4;
    wire [DATA_BITS-1:0] imm4_sext = imm4_signed;   // sign-extended
    wire [DATA_BITS-1:0] imm4_zext = decoded_imm4;  // zero-extended (shift counts)
    wire [DATA_BITS-1:0] operand_b = decoded_alu_use_imm ? imm4_sext : rt;

    // Shift amount: Rt, or the unsigned 4-bit immediate; only the low log2(DATA_BITS) bits are used
    localparam SH_BITS = $clog2(DATA_BITS);
    wire [DATA_BITS-1:0] shift_src = decoded_alu_use_imm ? imm4_zext : rt;
    wire [SH_BITS-1:0] shamt = shift_src[SH_BITS-1:0];

    reg [DATA_BITS-1:0] alu_out_reg;
    assign alu_out = alu_out_reg;

    always @* begin
        if (decoded_alu_output_mux == 1) begin
            // Set values to compare with NZP register in alu_out[2:0]
            // Signed compare, flags ordered {n, z, p} to match the BRnzp / SEL masks
            alu_out_reg = {{(DATA_BITS-3){1'b0}}, ($signed(rs) < $signed(rt)), (rs == rt), ($signed(rs) > $signed(rt))};
        end else begin
            // Execute the specified arithmetic instruction
            case (decoded_alu_arithmetic_mux)
                ADD: alu_out_reg = rs + operand_b;
                SUB: alu_out_reg = rs - operand_b;
                MUL: alu_out_reg = prod;                 // registered product (valid when alu_ready)
                DIV: alu_out_reg = quo;                  // valid when alu_ready
                AND: alu_out_reg = rs & rt;
                OR:  alu_out_reg = rs | rt;
                XOR: alu_out_reg = rs ^ rt;
                NOT: alu_out_reg = ~rs;
                MIN: alu_out_reg = ($signed(rs) < $signed(rt)) ? rs : rt;
                MAX: alu_out_reg = ($signed(rs) > $signed(rt)) ? rs : rt;
                MAC: alu_out_reg = rd_val + prod;        // valid when alu_ready
                SHL: alu_out_reg = rs << shamt;
                SHR: alu_out_reg = rs >> shamt;
                SAR: alu_out_reg = $signed(rs) >>> shamt;
                MOV: alu_out_reg = rs;
                SEL: alu_out_reg = ((nzp & decoded_nzp) != 3'b0) ? rs : rt;
                default: alu_out_reg = 0;
            endcase
        end
    end
endmodule
