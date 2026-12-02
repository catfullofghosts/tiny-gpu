-- Multi-cycle ALU testbench (DIV / MUL / MAC) for tinyGPU (VHDL-2008).
--
-- One thread per element (N = 32), full-width unsigned operands A[i], B[i], C[i]:
--     Q[i] = A / B          (DIV; B = 0 must give all ones)
--     P[i] = A * B          (MUL, truncated to DW bits)
--     M[i] = C + A * B      (MAC)
--     R[i] = (A / B) / B    (back-to-back dependent DIVs: checks the divider restarts cleanly)
-- A/B contain hand-picked corner cases (max values, /1, /0, A<B, A=0) then pseudo-random data
-- with divisors of varying magnitude. Run with DW = 16 and 32 (generic).
-- Memory map: A 0..31   B 32..63   Q 64..95   P 96..127   M 128..159   C 160..191   R 192..223
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;

entity tb_div is
    generic (
        DW       : natural := 32;  -- datapath width
        MEM_LAT  : natural := 0;
        PROG_LAT : natural := 0);
end entity;

architecture sim of tb_div is
    constant D_CH : natural := 8;
    constant P_CH : natural := 1;
    constant ADDR : natural := 8;
    constant PW   : natural := 20;
    constant N    : natural := 32;

    type prog_t is array (natural range <>) of std_logic_vector(PW-1 downto 0);
    type mem_t  is array (0 to 255) of unsigned(DW-1 downto 0);

    function rrr(op, rd, rs, rt : natural) return std_logic_vector is
    begin
        return std_logic_vector(to_unsigned(op, 8)) & std_logic_vector(to_unsigned(rd, 4)) &
               std_logic_vector(to_unsigned(rs, 4)) & std_logic_vector(to_unsigned(rt, 4));
    end function;

    function cst(rd, imm : natural) return std_logic_vector is
    begin
        return x"09" & std_logic_vector(to_unsigned(rd, 4)) & std_logic_vector(to_unsigned(imm, 8));
    end function;

    constant OP_ADD : natural := 16#03#;
    constant OP_MUL : natural := 16#05#;
    constant OP_DIV : natural := 16#06#;
    constant OP_LDR : natural := 16#07#;
    constant OP_STR : natural := 16#08#;
    constant OP_RET : natural := 16#0F#;
    constant OP_MAC : natural := 16#16#;

    -- R0 = i, R1 = A, R2 = B, R3 = C then MAC result, R4 = Q, R5 = P, R7 = R, R8 = address
    -- (CONST immediates are sign-extended 8-bit, so bases >= 128 are built as 127 + offset.)
    function make_prog return prog_t is
        variable p : prog_t(0 to 63) := (others => (others => '0'));
        variable n : natural := 0;
        procedure emit(w : std_logic_vector(PW-1 downto 0)) is
        begin p(n) := w; n := n + 1; end procedure;
        procedure addr(base : natural) is
        begin
            if base < 128 then
                emit(cst(8, base));
            else
                emit(cst(8, 127));                       -- R8 = 127
                emit(cst(9, base - 127));                -- R9 = base - 127
                emit(rrr(OP_ADD, 8, 8, 9));              -- R8 = base
            end if;
            emit(rrr(OP_ADD, 8, 8, 0));                  -- R8 = base + i
        end procedure;
        procedure load(reg, base : natural) is
        begin
            addr(base);
            emit(rrr(OP_LDR, reg, 8, 0));
        end procedure;
        procedure store(base, reg : natural) is
        begin
            addr(base);
            emit(rrr(OP_STR, 0, 8, reg));
        end procedure;
    begin
        emit(rrr(OP_MUL, 0, 13, 14));
        emit(rrr(OP_ADD, 0, 0, 15));            -- i
        load(1, 0);                             -- A
        load(2, 32);                            -- B
        load(3, 160);                           -- C
        emit(rrr(OP_DIV, 4, 1, 2));             -- Q = A / B
        emit(rrr(OP_DIV, 7, 4, 2));             -- R = Q / B   (back-to-back DIV, depends on Q)
        emit(rrr(OP_MUL, 5, 1, 2));             -- P = A * B
        emit(rrr(OP_MAC, 3, 1, 2));             -- M = C + A * B
        store(64, 4);
        store(96, 5);
        store(128, 3);
        store(192, 7);
        emit(rrr(OP_RET, 0, 0, 0));
        return p;
    end function;

    constant PROG : prog_t := make_prog;

    constant ONES : unsigned(DW-1 downto 0) := (others => '1');

    -- Pseudo-random value: multiplicative hash, take bits [16+DW-1 : 16]
    function rnd(i, salt : natural) return unsigned is
        variable v : unsigned(63 downto 0);
    begin
        v := to_unsigned(i * 977 + salt + 1, 32) * unsigned'(x"9E3779B1");
        return v(16 + DW - 1 downto 16);
    end function;

    function a_of(i : natural) return unsigned is
    begin
        case i is
            when 0 => return ONES;
            when 1 => return ONES;
            when 2 => return to_unsigned(12345, DW);
            when 3 => return to_unsigned(0, DW);
            when 4 => return to_unsigned(100, DW);
            when 5 => return ONES;
            when 6 => return ONES - 1;
            when 7 => return to_unsigned(1, DW) sll (DW - 1);       -- 0x8000...
            when others => return rnd(i, 1);
        end case;
    end function;

    function b_of(i : natural) return unsigned is
    begin
        case i is
            when 0 => return to_unsigned(1, DW);
            when 1 => return ONES;
            when 2 => return to_unsigned(0, DW);                    -- divide by zero
            when 3 => return to_unsigned(7, DW);
            when 4 => return to_unsigned(1000, DW);                 -- B > A
            when 5 => return to_unsigned(2, DW);
            when 6 => return to_unsigned(0, DW);                    -- divide by zero again
            when 7 => return to_unsigned(3, DW);
            when others =>
                case i mod 4 is
                    when 0 => return rnd(i, 2);                     -- full width
                    when 1 => return rnd(i, 2) srl (DW / 2);        -- half width
                    when 2 => return rnd(i, 2) srl (DW - 4);        -- tiny (may be 0)
                    when others => return rnd(i, 2) srl (DW - 9);
                end case;
        end case;
    end function;

    function c_of(i : natural) return unsigned is
    begin
        return rnd(i, 3);
    end function;

    function div_ref(a, b : unsigned) return unsigned is
    begin
        if b = 0 then return ONES; end if;
        return a / b;
    end function;

    function init_data return mem_t is
        variable m : mem_t := (others => (others => '0'));
    begin
        for i in 0 to N - 1 loop
            m(i)       := a_of(i);
            m(32 + i)  := b_of(i);
            m(160 + i) := c_of(i);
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
                            unsigned(d_wdata((i+1)*DW-1 downto i*DW));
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
                                unsigned(d_wdata((i+1)*DW-1 downto i*DW));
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
        variable a, b, c, q : unsigned(DW-1 downto 0);

        procedure check(what : string; i : natural; got, exp : unsigned) is
        begin
            if got /= exp then
                report what & " mismatch at element " & integer'image(i) & ": expected " &
                       integer'image(to_integer(exp(30 downto 0))) & " (low 31 bits), got " &
                       integer'image(to_integer(got(30 downto 0))) & " (low 31 bits)" severity error;
                errors := errors + 1;
            end if;
        end procedure;
    begin
        reset <= '1';
        wait until rising_edge(clk);
        wait for 1 ns;
        reset <= '0';
        wait until rising_edge(clk);
        wait for 1 ns;
        dcr_we  <= '1';
        dcr_dat <= std_logic_vector(to_unsigned(N, 8));
        wait until rising_edge(clk);
        wait for 1 ns;
        dcr_we <= '0';

        start <= '1';
        while done /= '1' loop
            wait until rising_edge(clk);
            cycles := cycles + 1;
            if cycles > 200000 then
                report "Timeout waiting for done" severity failure;
            end if;
        end loop;
        wait for 1 ns;
        report "DW=" & integer'image(DW) & ": " & integer'image(N) & " elements in " & integer'image(cycles) & " cycles";

        for i in 0 to N - 1 loop
            a := a_of(i); b := b_of(i); c := c_of(i);
            q := div_ref(a, b);
            check("DIV", i, data_mem(64 + i), q);
            check("MUL", i, data_mem(96 + i), resize(a * b, DW));
            check("MAC", i, data_mem(128 + i), c + resize(a * b, DW));
            check("DIV2", i, data_mem(192 + i), div_ref(q, b));
        end loop;

        if errors = 0 then
            report "TEST PASSED: DIV/MUL/MAC DW=" & integer'image(DW);
        else
            report "TEST FAILED: " & integer'image(errors) & " errors" severity failure;
        end if;
        finish;
    end process;
end architecture;
