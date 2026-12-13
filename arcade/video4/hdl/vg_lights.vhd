-- FPGA 1: Lights Out, rendered in hardware. The cursor lives here too (it used to be in Arcade.java).
-- Keys: w/a/s/d (the host maps arrows to these) move, space/enter press, n new puzzle.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.vid_pkg.all;

entity vg_lights is
    port (
        clk       : in  std_logic;
        rst       : in  std_logic;
        rnd       : in  unsigned(31 downto 0);
        sel_ok    : in  std_logic;
        redraw    : in  std_logic;
        key_valid : in  std_logic;
        key_code  : in  unsigned(6 downto 0);
        key_rdy   : out std_logic;                     -- idle: vid_core may hand over the next key
        ms_tick   : in  std_logic;
        e_go      : out std_logic;
        e_kind    : out std_logic_vector(1 downto 0);
        e_addr    : out integer range 0 to 2**ROM_AW - 1;
        e_len     : out integer range 0 to 2**ROM_AW - 1;
        e_val     : out unsigned(9 downto 0);
        e_done    : in  std_logic;
        rom_addr  : in  integer range 0 to 2**ROM_AW - 1;
        rom_data  : out std_logic_vector(7 downto 0)
    );
end vg_lights;

architecture rtl of vg_lights is
    constant LAMP : string := u8(226, 150, 136) & u8(226, 150, 136) & u8(226, 150, 136)
                              & u8(226, 150, 136) & u8(226, 150, 136) & u8(226, 150, 136);   -- 6 x U+2588

    constant S0  : string := header(1, "LIGHTS OUT  -  drawn by FPGA 1", "220")
                             & "  Turn every light off. Pressing a light toggles it and its neighbours." & NL & NL;
    constant S1  : string := "    ";
    constant S2  : string := ESC & "[1;38;5;51m" & u8(226, 150, 144);   -- cursor left  U+2590
    constant S3  : string := " ";
    constant S4  : string := fg("226") & LAMP;                          -- on
    constant S5  : string := fg("237") & LAMP;                          -- off
    constant S6  : string := fg("51") & u8(226, 150, 140) & SGR0;       -- cursor right U+258C
    constant S7  : string := " " & SGR0;
    constant S8  : string := NL;
    constant S9  : string := "  Moves: " & BOLD;
    constant S10 : string := SGR0 & NL & NL;
    constant S11 : string := "  " & BOLD & fg("46") & "SOLVED in ";
    constant S12 : string := " moves!" & SGR0 & "   n = new puzzle" & NL;
    constant S13 : string := "  " & DIM & "arrows/WASD move   space/enter press   n new puzzle" & SGR0 & NL;
    constant S14 : string := NL & FOOTER;

    constant ALLS : string := S0 & S1 & S2 & S3 & S4 & S5 & S6 & S7 & S8 & S9 & S10 & S11 & S12 & S13 & S14;
    constant ROM_LEN : integer := ALLS'length;
    constant SLEN : int_arr(0 to 14) := (S0'length, S1'length, S2'length, S3'length, S4'length, S5'length,
                                         S6'length, S7'length, S8'length, S9'length, S10'length, S11'length,
                                         S12'length, S13'length, S14'length);
    constant SSTART : int_arr(0 to 14) := starts(SLEN);
    constant ROM : byte_arr(0 to ROM_LEN - 1) := to_rom(ALLS);

    signal g_cmd_valid : std_logic := '0';
    signal g_cmd       : unsigned(6 downto 0) := (others => '0');
    signal g_done      : std_logic;
    signal rd_addr     : unsigned(6 downto 0) := (others => '0');
    signal rd_data     : std_logic_vector(7 downto 0);

    type sq_t is (Q_START, Q_GWAIT, Q_RWAIT, Q_IDLE);
    signal sq : sq_t := Q_START;
    signal key_pend, redraw_pend : std_logic := '0';
    signal kc : unsigned(6 downto 0) := (others => '0');
    signal cx, cy : integer range 0 to 4 := 2;
    signal ren_go, ren_done : std_logic := '0';

    type rs_t is (R_IDLE, R_SNAP, R_LINE, R_C0, R_C1, R_C2, R_CN, R_LN, R_RN, R_MV, R_MV2, R_ST,
                  R_SV, R_SV2, R_FT, R_FL, R_DONE, R_WAIT);
    signal rs, ret : rs_t := R_IDLE;
    signal snap_i : integer range 0 to 7 := 0;
    signal lights : std_logic_vector(31 downto 0) := (others => '0');
    signal moves  : unsigned(7 downto 0) := (others => '0');
    signal won    : std_logic := '0';
    signal r, c   : integer range 0 to 4 := 0;
    signal ln     : integer range 0 to 1 := 0;
begin
    assert ROM_LEN <= 2**ROM_AW report "lights ROM too big" severity failure;
    rom_data <= ROM(rom_addr) when rom_addr < ROM_LEN else x"00";

    game: entity work.game_lights port map (clk => clk, cmd_valid => g_cmd_valid, cmd => g_cmd, rnd => rnd,
                                            done => g_done, rd_addr => rd_addr, rd_data => rd_data);

    ------------------------------------------------------------------ sequencer
    key_rdy <= '1' when sq = Q_IDLE and key_pend = '0' else '0';

    process(clk)
        variable k : integer range 0 to 127;
    begin
        if rising_edge(clk) then
            g_cmd_valid <= '0';
            ren_go      <= '0';
            case sq is
                when Q_START =>
                    g_cmd <= to_unsigned(78, 7);                  -- 'N'
                    g_cmd_valid <= '1';
                    sq <= Q_GWAIT;
                when Q_GWAIT =>
                    if g_done = '1' then
                        ren_go <= '1';
                        sq <= Q_RWAIT;
                    end if;
                when Q_RWAIT =>
                    if ren_done = '1' then sq <= Q_IDLE; end if;
                when Q_IDLE =>
                    if redraw_pend = '1' then
                        redraw_pend <= '0';
                        ren_go <= '1';
                        sq <= Q_RWAIT;
                    elsif key_pend = '1' then
                        key_pend <= '0';
                        k := to_integer(kc);
                        if k = 119 then                                    -- w
                            if cy = 0 then cy <= 4; else cy <= cy - 1; end if;
                            ren_go <= '1'; sq <= Q_RWAIT;
                        elsif k = 115 then                                 -- s
                            if cy = 4 then cy <= 0; else cy <= cy + 1; end if;
                            ren_go <= '1'; sq <= Q_RWAIT;
                        elsif k = 97 then                                  -- a
                            if cx = 0 then cx <= 4; else cx <= cx - 1; end if;
                            ren_go <= '1'; sq <= Q_RWAIT;
                        elsif k = 100 then                                 -- d
                            if cx = 4 then cx <= 0; else cx <= cx + 1; end if;
                            ren_go <= '1'; sq <= Q_RWAIT;
                        elsif k = 32 or k = 13 or k = 10 then              -- press
                            g_cmd <= to_unsigned(cy * 5 + cx + 1, 7);
                            g_cmd_valid <= '1';
                            sq <= Q_GWAIT;
                        elsif k = 110 then                                 -- n
                            g_cmd <= to_unsigned(78, 7);
                            g_cmd_valid <= '1';
                            sq <= Q_GWAIT;
                        end if;
                    end if;
            end case;

            if key_valid = '1' then
                key_pend <= '1';
                kc <= key_code;
            end if;
            if redraw = '1' then redraw_pend <= '1'; end if;

            if rst = '1' then
                sq          <= Q_START;
                key_pend    <= '0';
                redraw_pend <= '0';
                cx <= 2;
                cy <= 2;
            end if;
        end if;
    end process;

    ------------------------------------------------------------------ renderer
    process(clk)
        variable sel : boolean;

        procedure seg(n : integer; nx : rs_t) is
        begin
            e_go <= '1'; e_kind <= K_SEG; e_addr <= SSTART(n); e_len <= SLEN(n);
            ret <= nx; rs <= R_WAIT;
        end procedure;
        procedure num(v : unsigned(9 downto 0); nx : rs_t) is
        begin
            e_go <= '1'; e_kind <= K_NUM; e_val <= v;
            ret <= nx; rs <= R_WAIT;
        end procedure;
    begin
        if rising_edge(clk) then
            ren_done <= '0';
            e_go     <= '0';
            sel := (r = cy and c = cx);
            case rs is
                when R_IDLE =>
                    if ren_go = '1' then
                        snap_i <= 0;
                        rs <= R_SNAP;
                    end if;
                when R_SNAP =>                                    -- registers 2..7
                    case snap_i is
                        when 0 => rd_addr <= to_unsigned(2, 7);
                        when 1 => lights(7 downto 0)   <= rd_data; rd_addr <= to_unsigned(3, 7);
                        when 2 => lights(15 downto 8)  <= rd_data; rd_addr <= to_unsigned(4, 7);
                        when 3 => lights(23 downto 16) <= rd_data; rd_addr <= to_unsigned(5, 7);
                        when 4 => lights(31 downto 24) <= rd_data; rd_addr <= to_unsigned(6, 7);
                        when 5 => moves <= unsigned(rd_data);       rd_addr <= to_unsigned(7, 7);
                        when others =>
                            won <= rd_data(0);
                            r <= 0; c <= 0; ln <= 0;
                            seg(0, R_LINE);
                    end case;
                    if snap_i /= 6 then snap_i <= snap_i + 1; end if;

                when R_LINE => c <= 0; seg(1, R_C0);
                when R_C0 =>
                    if sel then seg(2, R_C1); else seg(3, R_C1); end if;
                when R_C1 =>
                    if lights(r * 5 + c) = '1' then seg(4, R_C2); else seg(5, R_C2); end if;
                when R_C2 =>
                    if sel then seg(6, R_CN); else seg(7, R_CN); end if;
                when R_CN =>
                    if c = 4 then
                        seg(8, R_LN);
                    else
                        c <= c + 1;
                        rs <= R_C0;
                    end if;
                when R_LN =>
                    if ln = 0 then
                        ln <= 1;
                        rs <= R_LINE;
                    else
                        ln <= 0;
                        seg(8, R_RN);                             -- blank line between rows
                    end if;
                when R_RN =>
                    if r = 4 then
                        seg(9, R_MV);
                    else
                        r <= r + 1;
                        rs <= R_LINE;
                    end if;
                when R_MV  => num(resize(moves, 10), R_MV2);
                when R_MV2 => seg(10, R_ST);
                when R_ST  =>
                    if won = '1' then seg(11, R_SV); else seg(13, R_FT); end if;
                when R_SV  => num(resize(moves, 10), R_SV2);
                when R_SV2 => seg(12, R_FT);
                when R_FT  => seg(14, R_FL);
                when R_FL  =>
                    e_go <= '1'; e_kind <= K_FLUSH;
                    ret <= R_DONE; rs <= R_WAIT;
                when R_DONE =>
                    ren_done <= '1';
                    rs <= R_IDLE;
                when R_WAIT =>
                    if e_done = '1' then rs <= ret; end if;
            end case;
            if rst = '1' then rs <= R_IDLE; end if;
        end if;
    end process;
end rtl;
