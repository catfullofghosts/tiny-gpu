`default_nettype none
`timescale 1ns/1ns

// ARITHMETIC-LOGIC UNIT
// > Executes computations on register values
// > Purely combinational: alu_out follows rs/rt/the decoded controls, and the core latches it
//   (register write, NZP, PC) at the end of the EXECUTE cycle
// > In this minimal implementation, the ALU supports the 4 basic arithmetic operations
// > Each thread in each core has it's own ALU
// > ADD, SUB, MUL, DIV instructions are all executed here
module alu #(
    parameter DATA_BITS = 8   // width of the datapath (shift amounts use $clog2(DATA_BITS) bits)
) (
    input reg [3:0] decoded_alu_arithmetic_mux,
    input reg decoded_alu_output_mux,
    input reg decoded_alu_use_imm,     // Use decoded_imm4 (sign-extended) instead of rt as operand B
    input reg [3:0] decoded_imm4,

    input reg [DATA_BITS-1:0] rs,
    input reg [DATA_BITS-1:0] rt,
    input reg [2:0] nzp,           // this thread's NZP flags (set by CMP), used by SEL
    input reg [2:0] decoded_nzp,   // condition mask for SEL
    input reg [DATA_BITS-1:0] rd_val, // current Rd value, used as the accumulator by MAC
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
        begin
            begin
                if (decoded_alu_output_mux == 1) begin 
                    // Set values to compare with NZP register in alu_out[2:0]
                    // Signed compare, flags ordered {n, z, p} to match the BRnzp / SEL masks
                    alu_out_reg = {{(DATA_BITS-3){1'b0}}, ($signed(rs) < $signed(rt)), (rs == rt), ($signed(rs) > $signed(rt))};
                end else begin 
                    // Execute the specified arithmetic instruction
                    case (decoded_alu_arithmetic_mux)
                        ADD: begin 
                            alu_out_reg = rs + operand_b;
                        end
                        SUB: begin 
                            alu_out_reg = rs - operand_b;
                        end
                        MUL: begin 
                            alu_out_reg = rs * rt;
                        end
                        DIV: begin 
                            alu_out_reg = rs / rt;
                        end
                        AND: alu_out_reg = rs & rt;
                        OR:  alu_out_reg = rs | rt;
                        XOR: alu_out_reg = rs ^ rt;
                        NOT: alu_out_reg = ~rs;
                        MIN: alu_out_reg = ($signed(rs) < $signed(rt)) ? rs : rt;
                        MAX: alu_out_reg = ($signed(rs) > $signed(rt)) ? rs : rt;
                        MAC: alu_out_reg = rd_val + rs * rt;
                        SHL: alu_out_reg = rs << shamt;
                        SHR: alu_out_reg = rs >> shamt;
                        SAR: alu_out_reg = $signed(rs) >>> shamt;
                        MOV: alu_out_reg = rs;
                        SEL: alu_out_reg = ((nzp & decoded_nzp) != 3'b0) ? rs : rt;
                        default: alu_out_reg = 0;
                    endcase
                end
            end
        end
    end
endmodule
