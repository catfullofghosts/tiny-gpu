-- Wide-datapath testbench for tinyGPU (VHDL-2008).
--
-- Exercises the parameterised widths: 32-bit data, 16-bit data addresses, 32-bit instructions
-- (20-bit immediate), 16-bit thread count / block index.
--
--   x[i] = i * 70000                          (input, address 0..N-1)
--   y[i] = x[i] * 3 + 100000 - 5              (address 4096+i)   32-bit math, 20-bit CONST, negative CONST
--   z[i] = i << 20                            (address 12288+i)  shift count > 7
--
-- N = 1200 threads with 4 threads/block = 300 blocks, so the block index exceeds 255 and
-- the thread count does not fit in 8 bits.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;

entity tb_wide is end entity;

architecture sim of tb_wide is
    constant D_CH : natural := 4;
    constant P_CH : natural := 1;
    constant ADDR : natural := 16;
    constant DW   : natural := 32;
    constant PW   : natural := 32;
    constant PADDR : natural := 8;   -- program address bits
    constant TCB  : natural := 16;   -- thread count bits
    constant N    : natural := 1200;
    constant Y0   : natural := 4096;
    constant Z0   : natural := 12288;

    type prog_t is array (natural range <>) of std_logic_vector(PW-1 downto 0);
    type mem_t  is array (0 to 16383) of unsigned(DW-1 downto 0);

    -- Instruction: opcode[31:24] imm[23:12] rd[11:8] rs[7:4] rt[3:0]; CONST imm = {[23:12],[7:0]}
    function rrr(op, rd, rs, rt : natural) return std_logic_vector is
    begin
        return std_logic_vector(to_unsigned(op, 8)) & x"000" &
               std_logic_vector(to_unsigned(rd, 4)) & std_logic_vector(to_unsigned(rs, 4)) &
               std_logic_vector(to_unsigned(rt, 4));
    end function;

    function cst(rd : natural; imm : integer) return std_logic_vector is
        constant v : std_logic_vector(19 downto 0) := std_logic_vector(to_signed(imm, 20));
    begin
        return x"09" & v(19 downto 8) & std_logic_vector(to_unsigned(rd, 4)) & v(7 downto 0);
    end function;

    constant PROG : prog_t := (
        rrr(16#05#, 0, 13, 14),   --  0 MUL   R0, %blockIdx, %blockDim
        rrr(16#03#, 0, 0, 15),    --  1 ADD   R0, R0, %threadIdx     ; i
        rrr(16#07#, 1, 0, 0),     --  2 LDR   R1, R0                 ; x[i]
        cst(2, 3),                --  3 CONST R2, #3
        rrr(16#05#, 1, 1, 2),     --  4 MUL   R1, R1, R2
        cst(3, 100000),           --  5 CONST R3, #100000            ; needs the 20-bit immediate
        rrr(16#03#, 1, 1, 3),     --  6 ADD   R1, R1, R3
        cst(5, -5),               --  7 CONST R5, #-5                ; sign extension
        rrr(16#03#, 1, 1, 5),     --  8 ADD   R1, R1, R5
        cst(4, Y0),               --  9 CONST R4, #4096
        rrr(16#03#, 4, 4, 0),     -- 10 ADD   R4, R4, R0
        rrr(16#08#, 0, 4, 1),     -- 11 STR   [R4], R1               ; y[i]
        cst(7, 20),               -- 12 CONST R7, #20
        rrr(16#17#, 6, 0, 7),     -- 13 SHL   R6, R0, R7             ; i << 20
        cst(8, Z0),               -- 14 CONST R8, #12288
        rrr(16#03#, 8, 8, 0),     -- 15 ADD   R8, R8, R0
        rrr(16#08#, 0, 8, 6),     -- 16 STR   [R8], R6               ; z[i]
        rrr(16#0F#, 0, 0, 0));    -- 17 RET

    function init_data return mem_t is
        variable m : mem_t := (others => (others => '0'));
    begin
        for i in 0 to N - 1 loop m(i) := to_unsigned(i * 70000, DW); end loop;
        return m;
    end function;

    signal clk, reset, start, done : std_logic := '0';
    signal dcr_we  : std_logic := '0';
    signal dcr_dat : std_logic_vector(TCB-1 downto 0) := (others => '0');

    signal p_rvalid : std_logic_vector(P_CH-1 downto 0);
    signal p_raddr  : std_logic_vector(P_CH*PADDR-1 downto 0);
    signal p_rready : std_logic_vector(P_CH-1 downto 0) := (others => '0');
    signal p_rdata  : std_logic_vector(P_CH*PW-1 downto 0) := (others => '0');

    signal d_rvalid : std_logic_vector(D_CH-1 downto 0);
    signal d_raddr  : std_logic_vector(D_CH*ADDR-1 downto 0);
    signal d_rready : std_logic_vector(D_CH-1 downto 0) := (others => '0');
    signal d_rdata  : std_logic_vector(D_CH*DW-1 downto 0) := (others => '0');
    signal d_wvalid : std_logic_vector(D_CH-1 downto 0);
    signal d_waddr  : std_logic_vector(D_CH*ADDR-1 downto 0);
    signal d_wdata  : std_logic_vector(D_CH*DW-1 downto 0);
    signal d_wready : std_logic_vector(D_CH-1 downto 0) := (others => '0');

    signal data_mem : mem_t := init_data;   -- driven only by data_wr_p
begin
    clk <= not clk after 5 ns;

    dut : entity work.gpu_flat
        generic map (
            DATA_MEM_ADDR_BITS => ADDR, DATA_MEM_DATA_BITS => DW, DATA_MEM_NUM_CHANNELS => D_CH,
            PROGRAM_MEM_ADDR_BITS => PADDR, PROGRAM_MEM_DATA_BITS => PW, PROGRAM_MEM_NUM_CHANNELS => P_CH,
            NUM_CORES => 2, THREADS_PER_BLOCK => 4, THREAD_COUNT_BITS => TCB)
        port map (
            clk => clk, reset => reset, start => start, done => done,
            device_control_write_enable => dcr_we, device_control_data => dcr_dat,
            program_mem_read_valid => p_rvalid, program_mem_read_address => p_raddr,
            program_mem_read_ready => p_rready, program_mem_read_data => p_rdata,
            data_mem_read_valid => d_rvalid, data_mem_read_address => d_raddr,
            data_mem_read_ready => d_rready, data_mem_read_data => d_rdata,
            data_mem_write_valid => d_wvalid, data_mem_write_address => d_waddr,
            data_mem_write_data => d_wdata, data_mem_write_ready => d_wready);

    prog_mem_p : process (p_rvalid, p_raddr)
        variable a : natural;
    begin
        for i in 0 to P_CH-1 loop
            p_rready(i) <= p_rvalid(i);
            a := to_integer(unsigned(p_raddr((i+1)*PADDR-1 downto i*PADDR)));
            if p_rvalid(i) = '1' and a < PROG'length then
                p_rdata((i+1)*PW-1 downto i*PW) <= PROG(a);
            else
                p_rdata((i+1)*PW-1 downto i*PW) <= (others => '0');
            end if;
        end loop;
    end process;

    data_rd_p : process (d_rvalid, d_raddr, d_wvalid, data_mem)
    begin
        for i in 0 to D_CH-1 loop
            d_rready(i) <= d_rvalid(i);
            d_wready(i) <= d_wvalid(i);
            if d_rvalid(i) = '1' then
                d_rdata((i+1)*DW-1 downto i*DW) <= std_logic_vector(
                    data_mem(to_integer(unsigned(d_raddr((i+1)*ADDR-1 downto i*ADDR)))));
            else
                d_rdata((i+1)*DW-1 downto i*DW) <= (others => '0');
            end if;
        end loop;
    end process;

    data_wr_p : process (clk)
    begin
        if rising_edge(clk) then
            for i in 0 to D_CH-1 loop
                if d_wvalid(i) = '1' then
                    data_mem(to_integer(unsigned(d_waddr((i+1)*ADDR-1 downto i*ADDR)))) <=
                        unsigned(d_wdata((i+1)*DW-1 downto i*DW));
                end if;
            end loop;
        end if;
    end process;

    stim : process
        variable cycles : natural := 0;
        variable errors : natural := 0;
        variable exp_y, exp_z : unsigned(DW-1 downto 0);
    begin
        reset <= '1';
        wait until rising_edge(clk);
        wait for 1 ns;
        reset <= '0';

        wait until rising_edge(clk);
        wait for 1 ns;
        dcr_we  <= '1';
        dcr_dat <= std_logic_vector(to_unsigned(N, TCB));
        wait until rising_edge(clk);
        wait for 1 ns;
        dcr_we <= '0';

        start <= '1';
        while done /= '1' loop
            wait until rising_edge(clk);
            cycles := cycles + 1;
            if cycles > 5000000 then
                report "Timeout waiting for done" severity failure;
            end if;
        end loop;
        wait for 1 ns;
        report "Processed " & integer'image(N) & " threads in " & integer'image(cycles) & " cycles";

        for i in 0 to N - 1 loop
            exp_y := resize(to_unsigned(i * 70000, DW) * to_unsigned(3, DW), DW) + to_unsigned(99995, DW);
            exp_z := shift_left(to_unsigned(i, DW), 20);
            if data_mem(Y0 + i) /= exp_y then
                report "y mismatch at " & integer'image(i) & ": expected 0x" & to_hstring(exp_y) &
                       " got 0x" & to_hstring(data_mem(Y0 + i)) severity error;
                errors := errors + 1;
            end if;
            if data_mem(Z0 + i) /= exp_z then
                report "z mismatch at " & integer'image(i) & ": expected 0x" & to_hstring(exp_z) &
                       " got 0x" & to_hstring(data_mem(Z0 + i)) severity error;
                errors := errors + 1;
            end if;
        end loop;

        if errors = 0 then
            report "TEST PASSED: wide datapath, " & integer'image(N) & " threads";
        else
            report "TEST FAILED: " & integer'image(errors) & " errors" severity failure;
        end if;
        finish;
    end process;
end architecture;
