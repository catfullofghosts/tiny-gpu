`default_nettype none
`timescale 1ns/1ns

// INSTRUCTION DECODER
// > Decodes an instruction into the control signals necessary to execute it
// > Purely combinational: the outputs follow the instruction register, so they are valid
//   from the first cycle after the instruction is fetched
// > Each core has it's own decoder
module decoder #(
    parameter PROGRAM_MEM_DATA_BITS = 20   // instruction width, >= 20
) (
    input reg [PROGRAM_MEM_DATA_BITS-1:0] instruction,
    
    // Instruction Signals
    output reg [3:0] decoded_rd_address,
    output reg [3:0] decoded_rs_address,
    output reg [3:0] decoded_rt_address,
    output reg [2:0] decoded_nzp,
    output reg [PROGRAM_MEM_DATA_BITS-13:0] decoded_immediate,   // PW-12 bits
    
    // Control Signals
    output reg decoded_reg_write_enable,           // Enable writing to a register
    output reg decoded_mem_read_enable,            // Enable reading from memory
    output reg decoded_mem_write_enable,           // Enable writing to memory
    output reg decoded_nzp_write_enable,           // Enable writing to NZP register
    output reg [1:0] decoded_reg_input_mux,        // Select input to register
    output reg [3:0] decoded_alu_arithmetic_mux,   // Select arithmetic operation
    output reg decoded_alu_output_mux,
    output reg decoded_alu_use_imm,                // ALU operand B is the 4-bit immediate in the rt field,             // Select operation in ALU
    output reg decoded_pc_mux,                     // Select source of next PC

    // Return (finished executing thread)
    output reg decoded_ret
);
    // Instruction format (PW bits, PW >= 20): opcode[PW-1:PW-8] | (extension) | rd[11:8] | rs[7:4] | rt[3:0]
    //   PW = 20: opcode[19:12]  imm = [7:0]
    //   PW = 32: opcode[31:24]  imm = {[23:12], [7:0]}  (20 bits, sign-extended by the core)
    // The extension bits sit between the opcode and rd, so 20-bit programs are unchanged.
    localparam PW = PROGRAM_MEM_DATA_BITS;
    localparam IMM_BITS = PW - 12;
    wire [7:0] opcode = instruction[PW-1:PW-8];
    wire [IMM_BITS-1:0] imm_field;
    generate
        if (PW > 20) begin : g_ext_imm
            assign imm_field = {instruction[PW-9:12], instruction[7:0]};
        end else begin : g_base_imm
            assign imm_field = instruction[7:0];
        end
    endgenerate
    localparam NOP = 8'h00,
        BRnzp = 8'h01,
        CMP = 8'h02,
        ADD = 8'h03,
        SUB = 8'h04,
        MUL = 8'h05,
        DIV = 8'h06,
        LDR = 8'h07,
        STR = 8'h08,
        CONST = 8'h09,
        RET = 8'h0F,
        AND = 8'h10,
        OR  = 8'h11,
        XOR = 8'h12,
        NOT = 8'h13,  // Rd = ~Rs (rt unused)
        MIN = 8'h14,  // signed
        MAX = 8'h15,  // signed
        MAC = 8'h16,  // Rd = Rd + Rs * Rt
        SHL = 8'h17,  // Rd = Rs << Rt[2:0]
        SHR = 8'h18,  // logical
        SAR = 8'h19,  // arithmetic
        SHLI = 8'h1A, // Rd = Rs << #imm  (imm in rt field, 0-7)
        SHRI = 8'h1B,
        SARI = 8'h1C,
        ADDI = 8'h1D, // Rd = Rs + #imm   (imm in rt field, signed -8..7)
        MOV  = 8'h1E; // Rd = Rs

    always @* begin
        // Instruction fields
        decoded_rd_address = instruction[11:8];
        decoded_rs_address = instruction[7:4];
        decoded_rt_address = instruction[3:0];
        decoded_immediate = imm_field;
        decoded_nzp = instruction[11:9];

        // Control signals default to off and are set conditionally by instruction
        decoded_reg_write_enable = 0;
        decoded_mem_read_enable = 0;
        decoded_mem_write_enable = 0;
        decoded_nzp_write_enable = 0;
        decoded_reg_input_mux = 0;
        decoded_alu_arithmetic_mux = 0;
        decoded_alu_output_mux = 0;
        decoded_alu_use_imm = 0;
        decoded_pc_mux = 0;
        decoded_ret = 0;

        // Set the control signals for each instruction
        casez (opcode)
            NOP: begin 
                // no-op
            end
            BRnzp: begin 
                decoded_pc_mux = 1;
            end
            CMP: begin 
                decoded_alu_output_mux = 1;
                decoded_nzp_write_enable = 1;
            end
            ADD: begin 
                decoded_reg_write_enable = 1;
                decoded_reg_input_mux = 2'b00;
                decoded_alu_arithmetic_mux = 2'b00;
            end
            SUB: begin 
                decoded_reg_write_enable = 1;
                decoded_reg_input_mux = 2'b00;
                decoded_alu_arithmetic_mux = 4'd1;
            end
            MUL: begin 
                decoded_reg_write_enable = 1;
                decoded_reg_input_mux = 2'b00;
                decoded_alu_arithmetic_mux = 4'd2;
            end
            DIV: begin 
                decoded_reg_write_enable = 1;
                decoded_reg_input_mux = 2'b00;
                decoded_alu_arithmetic_mux = 4'd3;
            end
            // SEL: opcodes 0x20-0x27, low 3 opcode bits are the NZP mask
            // Rd = ((nzp & mask) != 0) ? Rs : Rt
            8'b00100???: begin
                decoded_reg_write_enable = 1;
                decoded_reg_input_mux = 2'b00;
                decoded_alu_arithmetic_mux = 4'd15;
                decoded_nzp = opcode[2:0];
            end
            AND, OR, XOR, NOT, MIN, MAX, MAC, SHL, SHR, SAR, SHLI, SHRI, SARI, ADDI, MOV: begin
                decoded_reg_write_enable = 1;
                decoded_reg_input_mux = 2'b00;
                case (opcode)
                    AND: decoded_alu_arithmetic_mux = 4'd4;
                    OR:  decoded_alu_arithmetic_mux = 4'd5;
                    XOR: decoded_alu_arithmetic_mux = 4'd6;
                    NOT: decoded_alu_arithmetic_mux = 4'd7;
                    MIN: decoded_alu_arithmetic_mux = 4'd8;
                    MAX: decoded_alu_arithmetic_mux = 4'd9;
                    MAC: decoded_alu_arithmetic_mux = 4'd10;
                    SHL, SHLI: decoded_alu_arithmetic_mux = 4'd11;
                    SHR, SHRI: decoded_alu_arithmetic_mux = 4'd12;
                    SAR, SARI: decoded_alu_arithmetic_mux = 4'd13;
                    ADDI:      decoded_alu_arithmetic_mux = 4'd0;
                    MOV:       decoded_alu_arithmetic_mux = 4'd14;
                endcase
                if (opcode == SHLI || opcode == SHRI ||
                    opcode == SARI || opcode == ADDI)
                    decoded_alu_use_imm = 1;
            end
            LDR: begin 
                decoded_reg_write_enable = 1;
                decoded_reg_input_mux = 2'b01;
                decoded_mem_read_enable = 1;
            end
            STR: begin 
                decoded_mem_write_enable = 1;
            end
            CONST: begin 
                decoded_reg_write_enable = 1;
                decoded_reg_input_mux = 2'b10;
            end
            RET: begin 
                decoded_ret = 1;
            end
        endcase
    end
endmodule
