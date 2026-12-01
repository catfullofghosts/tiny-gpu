-- VHDL-2008 testbench for gpu (via gpu_flat.sv). Port of test_matadd.py / test_matmul.py.
-- Select the test with the TEST generic: 0 = matadd, 1 = matmul, 2 = logic/min/max/mac, 3 = shifts/addi/mov, 4 = SEL.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;

entity tb_gpu is
    generic (TEST : natural := 0);  -- 0 = matadd, 1 = matmul, 2 = logic/min/max/mac, 3 = shifts/addi/mov, 4 = SEL
end entity;

architecture sim of tb_gpu is
    constant D_CH : natural := 4;
    constant P_CH : natural := 1;
    constant ADDR : natural := 8;
    constant DW   : natural := 8;
    constant PW   : natural := 20;

    type prog_t is array (natural range <>) of std_logic_vector(19 downto 0);
    type mem8_t is array (0 to 255) of unsigned(7 downto 0);
    type int_vec is array (natural range <>) of integer;

    constant PROG_MATADD : prog_t := (
        "00000101000011011110", "00000011000000001111", "00001001000100000000", "00001001001000001000",
        "00001001001100010000", "00000011010000010000", "00000111010001000000", "00000011010100100000",
        "00000111010101010000", "00000011011001000101", "00000011011100110000", "00001000000001110110",
        "00001111000000000000");

    constant PROG_MATMUL : prog_t := (
        "00000101000011011110", "00000011000000001111", "00001001000100000001", "00001001001000000010",
        "00001001001100000000", "00001001010000000100", "00001001010100001000", "00000110011000000010",
        "00000101011101100010", "00000100011100000111", "00001001100000000000", "00001001100100000000",
        "00000101101001100010", "00000011101010101001", "00000011101010100011", "00000111101010100000",
        "00000101101110010010", "00000011101110110111", "00000011101110110100", "00000111101110110000",
        "00000101110010101011", "00000011100010001100", "00000011100110010001", "00000010000010010010",
        "00000001100000001100", "00000011100101010000", "00001000000010011000", "00001111000000000000");

    -- 20-bit instructions: opcode[19:12] rd[11:8] rs[7:4] rt[3:0]
    -- Exercises AND/OR/XOR/NOT/MIN/MAX/MAC on a full block (all threads write identical values); results stored at addresses 0..6
    constant PROG_ALU2 : prog_t := (
        x"091F0",  -- CONST R1, #0xF0   (-16 signed)
        x"0923C",  -- CONST R2, #0x3C   (60)
        x"10312",  -- AND R3, R1, R2    -> 0x30
        x"11412",  -- OR  R4, R1, R2    -> 0xFC
        x"12512",  -- XOR R5, R1, R2    -> 0xCC
        x"13610",  -- NOT R6, R1        -> 0x0F
        x"14712",  -- MIN R7, R1, R2    -> 0xF0 (signed)
        x"15812",  -- MAX R8, R1, R2    -> 0x3C (signed)
        x"09905",  -- CONST R9, #5
        x"09A03",  -- CONST R10, #3
        x"09B04",  -- CONST R11, #4
        x"169AB",  -- MAC R9, R10, R11  -> 5 + 3*4 = 17
        x"09C00", x"080C3",  -- STR [0], R3
        x"09C01", x"080C4",  -- STR [1], R4
        x"09C02", x"080C5",  -- STR [2], R5
        x"09C03", x"080C6",  -- STR [3], R6
        x"09C04", x"080C7",  -- STR [4], R7
        x"09C05", x"080C8",  -- STR [5], R8
        x"09C06", x"080C9",  -- STR [6], R9
        x"0F000");           -- RET

    -- Shifts / ADDI / MOV on R1 = 0x96; results stored at addresses 0..8
    constant PROG_SHIFT : prog_t := (
        x"09196",  -- CONST R1, #0x96
        x"09203",  -- CONST R2, #3
        x"17312",  -- SHL  R3, R1, R2   -> 0xB0
        x"18412",  -- SHR  R4, R1, R2   -> 0x12
        x"19512",  -- SAR  R5, R1, R2   -> 0xF2
        x"1A611",  -- SHLI R6, R1, #1   -> 0x2C
        x"1B714",  -- SHRI R7, R1, #4   -> 0x09
        x"1C814",  -- SARI R8, R1, #4   -> 0xF9
        x"1D91D",  -- ADDI R9, R1, #-3  -> 0x93
        x"1DA17",  -- ADDI R10, R1, #7  -> 0x9D
        x"1EB10",  -- MOV  R11, R1      -> 0x96
        x"09C00", x"080C3", x"09C01", x"080C4", x"09C02", x"080C5",
        x"09C03", x"080C6", x"09C04", x"080C7", x"09C05", x"080C8",
        x"09C06", x"080C9", x"09C07", x"080CA", x"09C08", x"080CB",
        x"0F000");

    -- SEL: per-thread data (x = threadIdx*30 = 0,30,60,90), no branches
    constant PROG_SEL : prog_t := (
        x"0911E",  -- CONST R1, #30
        x"052F1",  -- MUL   R2, R15, R1   ; x = threadIdx * 30
        x"09332",  -- CONST R3, #50
        x"02023",  -- CMP   R2, R3
        x"09400",  -- CONST R4, #0
        x"21542",  -- SELp  R5, R4, R2    ; x > 50 ? 0 : x
        x"080F5",  -- STR   [R15], R5     ; addr 0..3
        x"24642",  -- SELn  R6, R4, R2    ; x < 50 ? 0 : x
        x"09704",  -- CONST R7, #4
        x"0377F",  -- ADD   R7, R7, R15
        x"08076",  -- STR   [R7], R6      ; addr 4..7
        x"0993C",  -- CONST R9, #60
        x"02029",  -- CMP   R2, R9
        x"22842",  -- SELz  R8, R4, R2    ; x == 60 ? 0 : x
        x"09A08",  -- CONST R10, #8
        x"03AAF",  -- ADD   R10, R10, R15
        x"080A8",  -- STR   [R10], R8     ; addr 8..11
        x"0F000");

    constant DATA_MATADD : int_vec := (0,1,2,3,4,5,6,7, 0,1,2,3,4,5,6,7);
    constant DATA_MATMUL : int_vec := (1,2,3,4, 1,2,3,4);

    signal clk, reset, start, done : std_logic := '0';
    signal dcr_we  : std_logic := '0';
    signal dcr_dat : std_logic_vector(7 downto 0) := (others => '0');

    signal p_rvalid : std_logic_vector(P_CH-1 downto 0);
    signal p_raddr  : std_logic_vector(P_CH*ADDR-1 downto 0);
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

    -- Initial memory images (selected by TEST); data_mem is driven only by data_wr_p
    function init_prog return prog_t is
        variable m : prog_t(0 to 255) := (others => (others => '0'));
    begin
        if TEST = 0 then
            for i in PROG_MATADD'range loop m(i) := PROG_MATADD(i); end loop;
        elsif TEST = 2 then
            for i in PROG_ALU2'range loop m(i) := PROG_ALU2(i); end loop;
        elsif TEST = 3 then
            for i in PROG_SHIFT'range loop m(i) := PROG_SHIFT(i); end loop;
        elsif TEST = 4 then
            for i in PROG_SEL'range loop m(i) := PROG_SEL(i); end loop;
        else
            for i in PROG_MATMUL'range loop m(i) := PROG_MATMUL(i); end loop;
        end if;
        return m;
    end function;

    function init_data return mem8_t is
        variable m : mem8_t := (others => (others => '0'));
    begin
        if TEST = 0 then
            for i in DATA_MATADD'range loop m(i) := to_unsigned(DATA_MATADD(i), 8); end loop;
        elsif TEST >= 2 then
            null;
        else
            for i in DATA_MATMUL'range loop m(i) := to_unsigned(DATA_MATMUL(i), 8); end loop;
        end if;
        return m;
    end function;

    constant prog_mem : prog_t(0 to 255) := init_prog;
    signal data_mem : mem8_t := init_data;
begin
    clk <= not clk after 5 ns;

    dut : entity work.gpu_flat
        generic map (
            DATA_MEM_ADDR_BITS => ADDR, DATA_MEM_DATA_BITS => DW, DATA_MEM_NUM_CHANNELS => D_CH,
            PROGRAM_MEM_ADDR_BITS => ADDR, PROGRAM_MEM_DATA_BITS => PW, PROGRAM_MEM_NUM_CHANNELS => P_CH,
            NUM_CORES => 2, THREADS_PER_BLOCK => 4)
        port map (
            clk => clk, reset => reset, start => start, done => done,
            device_control_write_enable => dcr_we, device_control_data => dcr_dat,
            program_mem_read_valid => p_rvalid, program_mem_read_address => p_raddr,
            program_mem_read_ready => p_rready, program_mem_read_data => p_rdata,
            data_mem_read_valid => d_rvalid, data_mem_read_address => d_raddr,
            data_mem_read_ready => d_rready, data_mem_read_data => d_rdata,
            data_mem_write_valid => d_wvalid, data_mem_write_address => d_waddr,
            data_mem_write_data => d_wdata, data_mem_write_ready => d_wready);

    -- Program memory: asynchronous read, always ready when requested
    prog_mem_p : process (p_rvalid, p_raddr)
    begin
        for i in 0 to P_CH-1 loop
            p_rready(i) <= p_rvalid(i);
            if p_rvalid(i) = '1' then
                p_rdata((i+1)*PW-1 downto i*PW) <=
                    prog_mem(to_integer(unsigned(p_raddr((i+1)*ADDR-1 downto i*ADDR))));
            else
                p_rdata((i+1)*PW-1 downto i*PW) <= (others => '0');
            end if;
        end loop;
    end process;

    -- Data memory: asynchronous read/ack, writes committed on the clock edge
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
        variable cycles  : natural := 0;
        variable threads : natural;
        variable errors  : natural := 0;

        procedure check(idx, addr, exp : integer) is
        begin
            if to_integer(data_mem(addr)) /= exp then
                report "Result mismatch at index " & integer'image(idx) & ": expected " &
                       integer'image(exp) & ", got " & integer'image(to_integer(data_mem(addr)))
                       severity error;
                errors := errors + 1;
            end if;
        end procedure;
    begin
        -- Reset
        reset <= '1';
        wait until rising_edge(clk);
        wait for 1 ns;
        reset <= '0';

        if TEST = 0 then threads := 8; elsif TEST >= 2 then threads := 4; else threads := 4; end if;

        -- Device control register
        wait until rising_edge(clk);
        wait for 1 ns;
        dcr_we  <= '1';
        dcr_dat <= std_logic_vector(to_unsigned(threads, 8));
        wait until rising_edge(clk);
        wait for 1 ns;
        dcr_we <= '0';

        -- Start
        start <= '1';
        while done /= '1' loop
            wait until rising_edge(clk);
            cycles := cycles + 1;
            if cycles > 10000 then
                report "Timeout waiting for done" severity failure;
            end if;
        end loop;
        wait for 1 ns;
        report "Completed in " & integer'image(cycles) & " cycles";

        if TEST = 0 then
            for i in 0 to 7 loop
                check(i, i + 16, DATA_MATADD(i) + DATA_MATADD(i + 8));
            end loop;
        elsif TEST = 2 then
            check(0, 0, 16#30#);  -- AND
            check(1, 1, 16#FC#);  -- OR
            check(2, 2, 16#CC#);  -- XOR
            check(3, 3, 16#0F#);  -- NOT
            check(4, 4, 16#F0#);  -- MIN (signed)
            check(5, 5, 16#3C#);  -- MAX (signed)
            check(6, 6, 17);      -- MAC
        elsif TEST = 4 then
            check(0, 0, 0);   check(1, 1, 30);  check(2, 2, 0);   check(3, 3, 0);    -- SELp
            check(4, 4, 0);   check(5, 5, 0);   check(6, 6, 60);  check(7, 7, 90);   -- SELn
            check(8, 8, 0);   check(9, 9, 30);  check(10, 10, 0); check(11, 11, 90);  -- SELz
        elsif TEST = 3 then
            check(0, 0, 16#B0#);  -- SHL
            check(1, 1, 16#12#);  -- SHR
            check(2, 2, 16#F2#);  -- SAR
            check(3, 3, 16#2C#);  -- SHLI
            check(4, 4, 16#09#);  -- SHRI
            check(5, 5, 16#F9#);  -- SARI
            check(6, 6, 16#93#);  -- ADDI -3
            check(7, 7, 16#9D#);  -- ADDI +7
            check(8, 8, 16#96#);  -- MOV
        else
            check(0, 8, 1*1 + 2*3);
            check(1, 9, 1*2 + 2*4);
            check(2, 10, 3*1 + 4*3);
            check(3, 11, 3*2 + 4*4);
        end if;

        if errors = 0 then
            report "TEST PASSED: " & integer'image(TEST);
        else
            report "TEST FAILED: " & integer'image(TEST) & " (" & integer'image(errors) & " errors)" severity failure;
        end if;
        finish;
    end process;
end architecture;

-- Convenience tops (the xelab .bat wrapper mangles -generic_top TEST=n on Windows)
entity tb_matadd is end entity;
architecture sim of tb_matadd is
begin
    t : entity work.tb_gpu generic map (TEST => 0);
end architecture;

entity tb_matmul is end entity;
architecture sim of tb_matmul is
begin
    t : entity work.tb_gpu generic map (TEST => 1);
end architecture;

entity tb_alu2 is end entity;
architecture sim of tb_alu2 is
begin
    t : entity work.tb_gpu generic map (TEST => 2);
end architecture;

entity tb_shift is end entity;
architecture sim of tb_shift is
begin
    t : entity work.tb_gpu generic map (TEST => 3);
end architecture;

entity tb_sel is end entity;
architecture sim of tb_sel is
begin
    t : entity work.tb_gpu generic map (TEST => 4);
end architecture;
