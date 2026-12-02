-- 3D vector transform testbench for tinyGPU (VHDL-2008).
--
-- Kernel: one thread per vertex, rotate (x,y,z) by an integer 3x3 matrix using MUL + MAC:
--     x' = a*x + b*y + c*z      (MUL, MAC, MAC per output row)
-- The matrix is Rx(3-4-5) * Rz(3-4-5), a pure rotation scaled by 25 so every entry is an integer:
--     [ 15 -20   0 ]
--     [ 12   9 -20 ]
--     [ 16  12  15 ]
-- Vertices are signed 16-bit integers, structure-of-arrays layout (one value per address):
--     X: 0..N-1   Y: 32..   Z: 64..   X': 96..   Y': 128..   Z': 160..
-- Expected results are computed in VHDL and compared vertex by vertex.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;

entity tb_vec3 is
    generic (
        MEM_LAT  : natural := 0;   -- data memory latency in clocks (0 = combinational ack)
        PROG_LAT : natural := 0);  -- program memory latency in clocks (0 = combinational ack)
end entity;

architecture sim of tb_vec3 is
    constant D_CH : natural := 8;
    constant P_CH : natural := 1;
    constant ADDR : natural := 8;
    constant DW   : natural := 16;
    constant PW   : natural := 20;
    constant N    : natural := 32;
    constant XB   : natural := 0;
    constant YB   : natural := 32;
    constant ZB   : natural := 64;
    constant OXB  : natural := 96;
    constant OYB  : natural := 128;
    constant OZB  : natural := 160;

    type prog_t is array (natural range <>) of std_logic_vector(PW-1 downto 0);
    type mat_t  is array (0 to 2, 0 to 2) of integer;
    type mem_t  is array (0 to 255) of signed(DW-1 downto 0);
    type integer_vector is array (natural range <>) of integer;

    constant M : mat_t := ((15, -20, 0), (12, 9, -20), (16, 12, 15));

    -- Instruction format: opcode[19:12] rd[11:8] rs[7:4] rt[3:0]; CONST imm = [7:0] (sign-extended)
    function rrr(op, rd, rs, rt : natural) return std_logic_vector is
    begin
        return std_logic_vector(to_unsigned(op, 8)) & std_logic_vector(to_unsigned(rd, 4)) &
               std_logic_vector(to_unsigned(rs, 4)) & std_logic_vector(to_unsigned(rt, 4));
    end function;

    function cst(rd : natural; imm : integer) return std_logic_vector is
    begin
        return x"09" & std_logic_vector(to_unsigned(rd, 4)) & std_logic_vector(to_signed(imm, 8));
    end function;

    constant OP_ADD : natural := 16#03#;
    constant OP_MUL : natural := 16#05#;
    constant OP_LDR : natural := 16#07#;
    constant OP_STR : natural := 16#08#;
    constant OP_MAC : natural := 16#16#;
    constant OP_RET : natural := 16#0F#;

    -- Registers: R0 = i, R1..R3 = x,y,z, R4 = accumulator, R5..R7 = matrix coefficients, R8 = address
    function make_prog return prog_t is
        variable p : prog_t(0 to 39) := (others => (others => '0'));
        variable n : natural := 0;
        procedure emit(w : std_logic_vector(PW-1 downto 0)) is
        begin p(n) := w; n := n + 1; end procedure;
        constant ibase : integer_vector(0 to 2) := (XB, YB, ZB);
        constant obase : integer_vector(0 to 2) := (OXB, OYB, OZB);
    begin
        emit(rrr(OP_MUL, 0, 13, 14));            -- MUL R0, %blockIdx, %blockDim
        emit(rrr(OP_ADD, 0, 0, 15));             -- ADD R0, R0, %threadIdx   ; i = vertex index
        for c in 0 to 2 loop                     -- load x, y, z
            emit(cst(8, ibase(c)));              -- CONST R8, #base
            emit(rrr(OP_ADD, 8, 8, 0));          -- ADD   R8, R8, R0
            emit(rrr(OP_LDR, 1 + c, 8, 0));      -- LDR   R(1+c), R8
        end loop;
        for r in 0 to 2 loop                     -- one output row per iteration
            emit(cst(5, M(r, 0)));
            emit(cst(6, M(r, 1)));
            emit(cst(7, M(r, 2)));
            emit(rrr(OP_MUL, 4, 1, 5));          -- R4  = x * M[r][0]
            emit(rrr(OP_MAC, 4, 2, 6));          -- R4 += y * M[r][1]
            emit(rrr(OP_MAC, 4, 3, 7));          -- R4 += z * M[r][2]
            emit(cst(8, obase(r)));
            emit(rrr(OP_ADD, 8, 8, 0));
            emit(rrr(OP_STR, 0, 8, 4));          -- STR [R8], R4
        end loop;
        emit(rrr(OP_RET, 0, 0, 0));
        return p;
    end function;

    constant PROG : prog_t := make_prog;

    -- Synthetic vertices, signed, spread over roughly +/-20
    function vx(i : natural) return integer is begin return ((i * 7)  mod 41) - 20; end function;
    function vy(i : natural) return integer is begin return ((i * 11) mod 37) - 18; end function;
    function vz(i : natural) return integer is begin return ((i * 5)  mod 29) - 14; end function;

    function ref(i : natural; r : natural) return integer is
    begin
        return M(r, 0) * vx(i) + M(r, 1) * vy(i) + M(r, 2) * vz(i);
    end function;

    function init_data return mem_t is
        variable m : mem_t := (others => (others => '0'));
    begin
        for i in 0 to N - 1 loop
            m(XB + i) := to_signed(vx(i), DW);
            m(YB + i) := to_signed(vy(i), DW);
            m(ZB + i) := to_signed(vz(i), DW);
        end loop;
        return m;
    end function;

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

    signal data_mem : mem_t := init_data;   -- driven only by the data memory model
begin
    clk <= not clk after 5 ns;

    dut : entity work.gpu_flat
        generic map (
            DATA_MEM_ADDR_BITS => ADDR, DATA_MEM_DATA_BITS => DW, DATA_MEM_NUM_CHANNELS => D_CH,
            PROGRAM_MEM_ADDR_BITS => ADDR, PROGRAM_MEM_DATA_BITS => PW, PROGRAM_MEM_NUM_CHANNELS => P_CH,
            NUM_CORES => 1, THREADS_PER_BLOCK => 8)
        port map (
            clk => clk, reset => reset, start => start, done => done,
            device_control_write_enable => dcr_we, device_control_data => dcr_dat,
            program_mem_read_valid => p_rvalid, program_mem_read_address => p_raddr,
            program_mem_read_ready => p_rready, program_mem_read_data => p_rdata,
            data_mem_read_valid => d_rvalid, data_mem_read_address => d_raddr,
            data_mem_read_ready => d_rready, data_mem_read_data => d_rdata,
            data_mem_write_valid => d_wvalid, data_mem_write_address => d_waddr,
            data_mem_write_data => d_wdata, data_mem_write_ready => d_wready);

    -- Program memory model
    g_prog0 : if PROG_LAT = 0 generate
        prog_mem_p : process (p_rvalid, p_raddr)
            variable a : natural;
        begin
            for i in 0 to P_CH-1 loop
                p_rready(i) <= p_rvalid(i);
                a := to_integer(unsigned(p_raddr((i+1)*ADDR-1 downto i*ADDR)));
                if p_rvalid(i) = '1' and a < PROG'length then
                    p_rdata((i+1)*PW-1 downto i*PW) <= PROG(a);
                else
                    p_rdata((i+1)*PW-1 downto i*PW) <= (others => '0');
                end if;
            end loop;
        end process;
    end generate;

    g_progN : if PROG_LAT > 0 generate
        prog_mem_p : process (clk)
            type cnt_t is array (0 to P_CH-1) of natural;
            variable cnt : cnt_t := (others => 0);
            variable a : natural;
        begin
            if rising_edge(clk) then
                for i in 0 to P_CH-1 loop
                    p_rready(i) <= '0';
                    p_rdata((i+1)*PW-1 downto i*PW) <= (others => '0');
                    if p_rvalid(i) = '1' then
                        if cnt(i) >= PROG_LAT then
                            a := to_integer(unsigned(p_raddr((i+1)*ADDR-1 downto i*ADDR)));
                            p_rready(i) <= '1';
                            if a < PROG'length then p_rdata((i+1)*PW-1 downto i*PW) <= PROG(a); end if;
                        else
                            cnt(i) := cnt(i) + 1;
                        end if;
                    else
                        cnt(i) := 0;
                    end if;
                end loop;
            end if;
        end process;
    end generate;

    -- Data memory model
    g_data0 : if MEM_LAT = 0 generate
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
                            signed(d_wdata((i+1)*DW-1 downto i*DW));
                    end if;
                end loop;
            end if;
        end process;
    end generate;

    g_dataN : if MEM_LAT > 0 generate
        data_p : process (clk)
            type cnt_t is array (0 to D_CH-1) of natural;
            variable rcnt : cnt_t := (others => 0);
            variable wcnt : cnt_t := (others => 0);
        begin
            if rising_edge(clk) then
                for i in 0 to D_CH-1 loop
                    d_rready(i) <= '0';
                    d_rdata((i+1)*DW-1 downto i*DW) <= (others => '0');
                    if d_rvalid(i) = '1' then
                        if rcnt(i) >= MEM_LAT then
                            d_rready(i) <= '1';
                            d_rdata((i+1)*DW-1 downto i*DW) <= std_logic_vector(
                                data_mem(to_integer(unsigned(d_raddr((i+1)*ADDR-1 downto i*ADDR)))));
                        else
                            rcnt(i) := rcnt(i) + 1;
                        end if;
                    else
                        rcnt(i) := 0;
                    end if;
                    d_wready(i) <= '0';
                    if d_wvalid(i) = '1' then
                        if wcnt(i) >= MEM_LAT then
                            d_wready(i) <= '1';
                            data_mem(to_integer(unsigned(d_waddr((i+1)*ADDR-1 downto i*ADDR)))) <=
                                signed(d_wdata((i+1)*DW-1 downto i*DW));
                        else
                            wcnt(i) := wcnt(i) + 1;
                        end if;
                    else
                        wcnt(i) := 0;
                    end if;
                end loop;
            end if;
        end process;
    end generate;

    stim : process
        variable cycles : natural := 0;
        variable errors : natural := 0;
        type base_t is array (0 to 2) of natural;
        constant obase : base_t := (OXB, OYB, OZB);
        constant names : string(1 to 3) := "xyz";
    begin
        reset <= '1';
        wait until rising_edge(clk);
        wait for 1 ns;
        reset <= '0';

        wait until rising_edge(clk);
        wait for 1 ns;
        dcr_we  <= '1';
        dcr_dat <= std_logic_vector(to_unsigned(N, 8));   -- one thread per vertex
        wait until rising_edge(clk);
        wait for 1 ns;
        dcr_we <= '0';

        start <= '1';
        while done /= '1' loop
            wait until rising_edge(clk);
            cycles := cycles + 1;
            if cycles > 100000 then
                report "Timeout waiting for done" severity failure;
            end if;
        end loop;
        wait for 1 ns;
        report "Transformed " & integer'image(N) & " vertices in " & integer'image(cycles) & " cycles";

        for i in 0 to N - 1 loop
            for r in 0 to 2 loop
                if to_integer(data_mem(obase(r) + i)) /= ref(i, r) then
                    report "Mismatch vertex " & integer'image(i) & " " & names(r + 1) & "': expected " &
                           integer'image(ref(i, r)) & ", got " &
                           integer'image(to_integer(data_mem(obase(r) + i))) severity error;
                    errors := errors + 1;
                end if;
            end loop;
        end loop;

        if errors = 0 then
            report "TEST PASSED: vec3 rotation, " & integer'image(N) & " vertices";
        else
            report "TEST FAILED: " & integer'image(errors) & " errors" severity failure;
        end if;
        finish;
    end process;
end architecture;
