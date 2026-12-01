-- Image-processing testbench for tinyGPU (VHDL-2008).
--
-- Kernel (one thread per pixel, 8x8 8-bit image, 64 threads):
--   1. Horizontal smoothing  : blur = left/4 + centre/2 + right/4
--      Edge columns reuse the centre pixel as the missing neighbour (SELz, no branches).
--   2. Threshold             : out = (blur >= 128) ? 255 : 0
--      CMP is signed, so the blurred value is XORed with 0x80 first (unsigned -> signed order).
--
-- Memory map (data memory):   0..63 input    64..127 blurred    128..191 thresholded
--
-- The expected images are computed in VHDL and compared pixel by pixel.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
use std.textio.all;

entity tb_image is
    generic (
        MEM_LAT  : natural := 0;   -- data memory latency in clocks (0 = combinational ack)
        PROG_LAT : natural := 0);  -- program memory latency in clocks (0 = combinational ack)
end entity;


architecture sim of tb_image is
    constant D_CH : natural := 8;
    constant P_CH : natural := 1;
    constant ADDR : natural := 8;
    constant DW   : natural := 8;
    constant PW   : natural := 20;
    constant W    : natural := 8;
    constant H    : natural := 8;
    constant NPIX : natural := W * H;

    type prog_t is array (natural range <>) of std_logic_vector(PW-1 downto 0);
    type mem8_t is array (0 to 255) of unsigned(7 downto 0);

    -- Instruction format: opcode[19:12] rd[11:8] rs[7:4] rt[3:0]
    constant PROG : prog_t := (
        x"050DE",  --  0 MUL   R0, %blockIdx, %blockDim
        x"0300F",  --  1 ADD   R0, R0, %threadIdx        ; i = pixel index
        x"09107",  --  2 CONST R1, #7
        x"10201",  --  3 AND   R2, R0, R1                ; col = i & 7
        x"09300",  --  4 CONST R3, #0
        x"1D50F",  --  5 ADDI  R5, R0, #-1               ; left addr
        x"02023",  --  6 CMP   R2, R3
        x"22505",  --  7 SELz  R5, R0, R5                ; col == 0 ? i : i-1
        x"1D601",  --  8 ADDI  R6, R0, #1                ; right addr
        x"02021",  --  9 CMP   R2, R1
        x"22606",  -- 10 SELz  R6, R0, R6                ; col == 7 ? i : i+1
        x"07750",  -- 11 LDR   R7, R5                    ; left
        x"07800",  -- 12 LDR   R8, R0                    ; centre
        x"07960",  -- 13 LDR   R9, R6                    ; right
        x"1B772",  -- 14 SHRI  R7, R7, #2                ; left/4
        x"1B992",  -- 15 SHRI  R9, R9, #2                ; right/4
        x"1BA81",  -- 16 SHRI  R10, R8, #1               ; centre/2
        x"03779",  -- 17 ADD   R7, R7, R9
        x"03A7A",  -- 18 ADD   R10, R7, R10              ; blurred
        x"09B40",  -- 19 CONST R11, #64
        x"03BB0",  -- 20 ADD   R11, R11, R0
        x"080BA",  -- 21 STR   [R11], R10                ; blurred image at 64+i
        x"09C80",  -- 22 CONST R12, #0x80
        x"127AC",  -- 23 XOR   R7, R10, R12              ; unsigned -> signed order
        x"02073",  -- 24 CMP   R7, R3                    ; vs 0 (== 128 unsigned)
        x"098FF",  -- 25 CONST R8, #255
        x"23983",  -- 26 SELzp R9, R8, R3                ; blur >= 128 ? 255 : 0
        x"09B80",  -- 27 CONST R11, #128
        x"03BB0",  -- 28 ADD   R11, R11, R0
        x"080B9",  -- 29 STR   [R11], R9                 ; thresholded image at 128+i
        x"0F000"); -- 30 RET

    -- Synthetic input: horizontal ramp + slight vertical ramp, one hot pixel and one dead pixel
    function pixel(i : natural) return natural is
        variable r : natural := i / W;
        variable c : natural := i mod W;
    begin
        if r = 3 and c = 3 then return 255; end if;
        if r = 5 and c = 5 then return 0;   end if;
        return c * 32 + r * 4;
    end function;

    function blur_ref(i : natural) return natural is
        variable c : natural := i mod W;
        variable l, rr : natural;
    begin
        if c = 0 then l := pixel(i); else l := pixel(i - 1); end if;
        if c = W - 1 then rr := pixel(i); else rr := pixel(i + 1); end if;
        return l / 4 + pixel(i) / 2 + rr / 4;
    end function;

    function thresh_ref(i : natural) return natural is
    begin
        if blur_ref(i) >= 128 then return 255; else return 0; end if;
    end function;

    function init_data return mem8_t is
        variable m : mem8_t := (others => (others => '0'));
    begin
        for i in 0 to NPIX - 1 loop m(i) := to_unsigned(pixel(i), 8); end loop;
        return m;
    end function;

    function pad3(n : natural) return string is
        constant s : string := integer'image(n);
    begin
        if s'length = 1 then return "  " & s;
        elsif s'length = 2 then return " " & s;
        else return s; end if;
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

    signal data_mem : mem8_t := init_data;   -- driven only by the data memory model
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

    -- Memory models. With latency 0 the acks are combinational (ideal memory). With latency N
    -- the ack/data appear N clocks after the request is first seen and stay up until it drops.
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

    g_data0 : if MEM_LAT = 0 generate
        -- Data memory: asynchronous read/ack, writes on the clock edge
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
                    -- read channel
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
                    -- write channel: the write lands when the ack is raised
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

        procedure show(title : string; base : natural) is
            variable line_s : string(1 to 4 * W);
        begin
            report title;
            for r in 0 to H - 1 loop
                for c in 0 to W - 1 loop
                    line_s(4*c+1 to 4*c+4) := pad3(to_integer(data_mem(base + r*W + c))) & " ";
                end loop;
                report "  " & line_s;
            end loop;
        end procedure;

        -- Dump every pixel (input, DUT blur/threshold, reference blur/threshold) for
        -- test/vhdl/view_image.py. One line per pixel: "i input blur thr blur_ref thr_ref".
        procedure dump(fname : string) is
            file f : text;
            variable l : line;
        begin
            file_open(f, fname, write_mode);
            write(l, string'("# tb_image W=" & integer'image(W) & " H=" & integer'image(H)));
            writeline(f, l);
            for i in 0 to NPIX - 1 loop
                write(l, integer'image(i) & " " &
                         integer'image(to_integer(data_mem(i))) & " " &
                         integer'image(to_integer(data_mem(64 + i))) & " " &
                         integer'image(to_integer(data_mem(128 + i))) & " " &
                         integer'image(blur_ref(i)) & " " &
                         integer'image(thresh_ref(i)));
                writeline(f, l);
            end loop;
            file_close(f);
        end procedure;
    begin
        reset <= '1';
        wait until rising_edge(clk);
        wait for 1 ns;
        reset <= '0';

        show("INPUT IMAGE (8x8)", 0);

        wait until rising_edge(clk);
        wait for 1 ns;
        dcr_we  <= '1';
        dcr_dat <= std_logic_vector(to_unsigned(NPIX, 8));   -- 64 threads, one per pixel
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
        report "Processed " & integer'image(NPIX) & " pixels in " & integer'image(cycles) & " cycles";

        show("BLURRED IMAGE", 64);
        show("THRESHOLDED IMAGE", 128);
        dump("image_dump.txt");

        for i in 0 to NPIX - 1 loop
            if to_integer(data_mem(64 + i)) /= blur_ref(i) then
                report "Blur mismatch at pixel " & integer'image(i) & ": expected " &
                       integer'image(blur_ref(i)) & ", got " & integer'image(to_integer(data_mem(64 + i)))
                       severity error;
                errors := errors + 1;
            end if;
            if to_integer(data_mem(128 + i)) /= thresh_ref(i) then
                report "Threshold mismatch at pixel " & integer'image(i) & ": expected " &
                       integer'image(thresh_ref(i)) & ", got " & integer'image(to_integer(data_mem(128 + i)))
                       severity error;
                errors := errors + 1;
            end if;
        end loop;

        if errors = 0 then
            report "TEST PASSED: image pipeline (blur + threshold), " & integer'image(NPIX) & " pixels";
        else
            report "TEST FAILED: " & integer'image(errors) & " errors" severity failure;
        end if;
        finish;
    end process;
end architecture;
