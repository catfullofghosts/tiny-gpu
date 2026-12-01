`default_nettype none
`timescale 1ns/1ns

// ARITHMETIC-LOGIC UNIT
// > Executes computations on register values
// > In this minimal implementation, the ALU supports the 4 basic arithmetic operations
// > Each thread in each core has it's own ALU
// > ADD, SUB, MUL, DIV instructions are all executed here
module alu (
    input wire clk,
    input wire reset,
    input wire enable, // If current block has less threads then block size, some ALUs will be inactive

    input reg [2:0] core_state,

    input reg [3:0] decoded_alu_arithmetic_mux,
    input reg decoded_alu_output_mux,
    input reg decoded_alu_use_imm,     // Use decoded_imm4 (sign-extended) instead of rt as operand B
    input reg [3:0] decoded_imm4,

    input reg [7:0] rs,
    input reg [7:0] rt,
    input reg [2:0] nzp,           // this thread's NZP flags (set by CMP), used by SEL
    input reg [2:0] decoded_nzp,   // condition mask for SEL
    input reg [7:0] rd_val, // current Rd value, used as the accumulator by MAC
    output wire [7:0] alu_out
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
    wire [7:0] operand_b = decoded_alu_use_imm ? {{4{decoded_imm4[3]}}, decoded_imm4} : rt;

    reg [7:0] alu_out_reg;
    assign alu_out = alu_out_reg;

    always @(posedge clk) begin 
        if (reset) begin 
            alu_out_reg <= 8'b0;
        end else if (enable) begin
            // Calculate alu_out when core_state = EXECUTE
            if (core_state == 3'b101) begin 
                if (decoded_alu_output_mux == 1) begin 
                    // Set values to compare with NZP register in alu_out[2:0]
                    // Signed compare, flags ordered {n, z, p} to match the BRnzp / SEL masks
                    alu_out_reg <= {5'b0, ($signed(rs) < $signed(rt)), (rs == rt), ($signed(rs) > $signed(rt))};
                end else begin 
                    // Execute the specified arithmetic instruction
                    case (decoded_alu_arithmetic_mux)
                        ADD: begin 
                            alu_out_reg <= rs + operand_b;
                        end
                        SUB: begin 
                            alu_out_reg <= rs - operand_b;
                        end
                        MUL: begin 
                            alu_out_reg <= rs * rt;
                        end
                        DIV: begin 
                            alu_out_reg <= rs / rt;
                        end
                        AND: alu_out_reg <= rs & rt;
                        OR:  alu_out_reg <= rs | rt;
                        XOR: alu_out_reg <= rs ^ rt;
                        NOT: alu_out_reg <= ~rs;
                        MIN: alu_out_reg <= ($signed(rs) < $signed(rt)) ? rs : rt;
                        MAX: alu_out_reg <= ($signed(rs) > $signed(rt)) ? rs : rt;
                        MAC: alu_out_reg <= rd_val + rs * rt;
                        SHL: alu_out_reg <= rs << operand_b[2:0];
                        SHR: alu_out_reg <= rs >> operand_b[2:0];
                        SAR: alu_out_reg <= $signed(rs) >>> operand_b[2:0];
                        MOV: alu_out_reg <= rs;
                        SEL: alu_out_reg <= ((nzp & decoded_nzp) != 3'b0) ? rs : rt;
                        default: alu_out_reg <= 8'b0;
                    endcase
                end
            end
        end
    end
endmodule
