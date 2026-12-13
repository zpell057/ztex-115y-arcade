-- FPGA 0: Snake, rendered in hardware (ported from ../video/hdl/video_top.vhd onto vid_core).
-- New: pauses itself when you switch to another game, and redraws when you come back.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.vid_pkg.all;

entity vg_snake is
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
end vg_snake;

architecture rtl of vg_snake is
    ------------------------------------------------------------------ string ROM
    constant BLK  : string := u8(226, 150, 136);   -- U+2588 full block
    constant HL   : string := u8(226, 148, 128);   -- U+2500
    constant VL   : string := u8(226, 148, 130);   -- U+2502
    constant TL   : string := u8(226, 148, 140);   -- U+250C
    constant TR   : string := u8(226, 148, 144);   -- U+2510
    constant BL   : string := u8(226, 148, 148);   -- U+2514
    constant BR   : string := u8(226, 148, 152);   -- U+2518
    constant GREY : string := fg("240");

    constant S0  : string := header(0, "SNAKE  -  drawn by FPGA 0", "46") & "  Score: ";
    constant S1  : string := "    Length: ";
    constant S2  : string := NL & "  " & GREY & TL;
    constant S3  : string := HL & HL;
    constant S4  : string := TR & SGR0 & NL;
    constant S5  : string := "  " & GREY & VL & SGR0;
    constant S6  : string := GREY & VL & SGR0 & NL;
    constant S7  : string := "  " & GREY & BL;
    constant S8  : string := BR & SGR0 & NL & NL;
    constant S9  : string := fg("226") & BLK & BLK & SGR0;     -- head
    constant S10 : string := fg("196") & BLK & BLK & SGR0;     -- head, dead
    constant S11 : string := fg("40") & BLK & BLK & SGR0;      -- body
    constant S12 : string := fg("196") & "()" & SGR0;          -- food
    constant S13 : string := "  ";                             -- empty
    constant S14 : string := "  " & DIM & "arrows/WASD steer   p pause" & SGR0 & NL;
    constant S15 : string := "  " & ESC & "[1;38;5;196mGAME OVER" & SGR0 & "   n = play again" & NL;
    constant S16 : string := "  " & ESC & "[1;38;5;226mPAUSED" & SGR0 & "   p = resume" & NL;
    constant S17 : string := "  " & ESC & "[1;38;5;46mYOU FILLED THE BOARD!" & SGR0 & "   n = again" & NL;
    constant S18 : string := NL & FOOTER;

    constant ALLS : string := S0 & S1 & S2 & S3 & S4 & S5 & S6 & S7 & S8 & S9 & S10 & S11 & S12
                              & S13 & S14 & S15 & S16 & S17 & S18;
    constant ROM_LEN : integer := ALLS'length;
    constant SLEN : int_arr(0 to 18) := (S0'length, S1'length, S2'length, S3'length, S4'length, S5'length,
                                         S6'length, S7'length, S8'length, S9'length, S10'length, S11'length,
                                         S12'length, S13'length, S14'length, S15'length, S16'length,
                                         S17'length, S18'length);
    constant SSTART : int_arr(0 to 18) := starts(SLEN);
    constant ROM : byte_arr(0 to ROM_LEN - 1) := to_rom(ALLS);

    ------------------------------------------------------------------ signals
    -- game core
    signal g_cmd_valid : std_logic := '0';
    signal g_cmd       : unsigned(6 downto 0) := (others => '0');
    signal g_done      : std_logic;
    signal rd_addr     : unsigned(6 downto 0) := (others => '0');
    signal rd_data     : std_logic_vector(7 downto 0);

    -- sequencer
    type sq_t is (Q_START, Q_GWAIT, Q_RWAIT, Q_IDLE);
    signal sq : sq_t := Q_START;
    signal key_pend, redraw_pend : std_logic := '0';
    signal kc       : unsigned(6 downto 0) := (others => '0');
    signal tick_acc : unsigned(7 downto 0) := (others => '0');
    signal interval : unsigned(7 downto 0);
    signal paused, after_render, sel_was : std_logic := '0';
    signal ren_go, ren_done : std_logic := '0';

    -- renderer
    type rs_t is (R_IDLE, R_SNAP, R_SCORE, R_S1, R_LENNUM, R_S2, R_TOP, R_ROW, R_CELL_A, R_CELL_B,
                  R_CELL_N, R_ROW_N, R_BOT, R_STATUS, R_FOOT, R_FLUSH, R_DONE, R_WAIT);
    signal rs, ret : rs_t := R_IDLE;
    signal snap_i    : integer range 0 to 7 := 0;
    signal hp, fp    : unsigned(8 downto 0) := (others => '0');
    signal st_len    : unsigned(9 downto 0) := to_unsigned(3, 10);
    signal st_status : unsigned(1 downto 0) := "01";
    signal x   : integer range 0 to 23 := 0;
    signal y   : integer range 0 to 11 := 0;
    signal p   : unsigned(8 downto 0) := (others => '0');
    signal rep_n : integer range 0 to 24 := 0;
begin
    assert ROM_LEN <= 2**ROM_AW report "snake ROM too big" severity failure;
    rom_data <= ROM(rom_addr) when rom_addr < ROM_LEN else x"00";

    game: entity work.game_snake port map (clk => clk, cmd_valid => g_cmd_valid, cmd => g_cmd, rnd => rnd,
                                           done => g_done, rd_addr => rd_addr, rd_data => rd_data);

    ------------------------------------------------------------------ sequencer
    key_rdy <= '1' when sq = Q_IDLE and key_pend = '0' else '0';

    interval <= to_unsigned(70, 8) when st_len >= 28
                else resize(to_unsigned(182, 10) - shift_left(st_len, 2), 8);   -- 170 ms -> 70 ms

    process(clk)
        variable k : integer range 0 to 127;
    begin
        if rising_edge(clk) then
            g_cmd_valid <= '0';
            ren_go      <= '0';

            if ms_tick = '1' and tick_acc /= 255 then tick_acc <= tick_acc + 1; end if;

            -- switched away while playing: pause, so the snake doesn't die unseen
            sel_was <= sel_ok;
            if sel_was = '1' and sel_ok = '0' and st_status = "00" then
                paused <= '1';
            end if;

            case sq is
                when Q_START =>
                    g_cmd <= to_unsigned(78, 7);                  -- 'N'
                    g_cmd_valid  <= '1';
                    after_render <= '1';
                    sq <= Q_GWAIT;
                when Q_GWAIT =>
                    if g_done = '1' then
                        if after_render = '1' then
                            ren_go <= '1';
                            sq <= Q_RWAIT;
                        else
                            sq <= Q_IDLE;
                        end if;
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
                        if k = 119 or k = 97 or k = 115 or k = 100 then      -- w a s d
                            if st_status = "00" and paused = '0' then
                                g_cmd <= kc;
                                g_cmd_valid  <= '1';
                                after_render <= '0';
                                sq <= Q_GWAIT;
                            end if;
                        elsif k = 110 or k = 32 then                       -- n / space
                            if st_status /= "00" then
                                g_cmd <= to_unsigned(78, 7);
                                g_cmd_valid  <= '1';
                                after_render <= '1';
                                paused   <= '0';
                                tick_acc <= (others => '0');
                                sq <= Q_GWAIT;
                            end if;
                        elsif k = 112 then                                 -- p
                            if st_status = "00" then
                                paused <= not paused;
                                tick_acc <= (others => '0');
                                ren_go <= '1';
                                sq <= Q_RWAIT;
                            end if;
                        end if;
                    elsif st_status = "00" and paused = '0' and sel_ok = '1' and tick_acc >= interval then
                        tick_acc <= (others => '0');
                        g_cmd <= to_unsigned(116, 7);                     -- 't'
                        g_cmd_valid  <= '1';
                        after_render <= '1';
                        sq <= Q_GWAIT;
                    end if;
            end case;

            -- latch events last, so one arriving while the previous is consumed isn't lost
            if key_valid = '1' then
                key_pend <= '1';
                kc <= key_code;
            end if;
            if redraw = '1' then redraw_pend <= '1'; end if;

            if rst = '1' then
                sq          <= Q_START;
                key_pend    <= '0';
                redraw_pend <= '0';
                paused      <= '0';
                tick_acc    <= (others => '0');
            end if;
        end if;
    end process;

    ------------------------------------------------------------------ renderer
    process(clk)
        variable sg : integer range 0 to 18;
        variable ob : std_logic;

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
            case rs is
                when R_IDLE =>
                    if ren_go = '1' then
                        snap_i <= 0;
                        rs <= R_SNAP;
                    end if;

                when R_SNAP =>                                    -- read head, food, length, status
                    case snap_i is
                        when 0 => rd_addr <= to_unsigned(4, 7);
                        when 1 => hp(7 downto 0) <= unsigned(rd_data);           rd_addr <= to_unsigned(5, 7);
                        when 2 => hp(8) <= rd_data(0);                           rd_addr <= to_unsigned(6, 7);
                        when 3 => fp(7 downto 0) <= unsigned(rd_data);           rd_addr <= to_unsigned(7, 7);
                        when 4 => fp(8) <= rd_data(0);                           rd_addr <= to_unsigned(8, 7);
                        when 5 => st_len(7 downto 0) <= unsigned(rd_data);       rd_addr <= to_unsigned(9, 7);
                        when 6 => st_len(9 downto 8) <= unsigned(rd_data(1 downto 0)); rd_addr <= to_unsigned(10, 7);
                        when others =>
                            st_status <= unsigned(rd_data(1 downto 0));
                            seg(0, R_SCORE);
                    end case;
                    if snap_i /= 7 then snap_i <= snap_i + 1; end if;

                when R_SCORE  => num(st_len - 3, R_S1);
                when R_S1     => seg(1, R_LENNUM);
                when R_LENNUM => num(st_len, R_S2);
                when R_S2     => rep_n <= 24; seg(2, R_TOP);
                when R_TOP =>
                    if rep_n = 0 then
                        y <= 0; p <= (others => '0');
                        seg(4, R_ROW);
                    else
                        rep_n <= rep_n - 1;
                        seg(3, R_TOP);
                    end if;

                when R_ROW =>
                    x <= 0;
                    seg(5, R_CELL_A);
                when R_CELL_A =>
                    rd_addr <= resize(to_unsigned(16, 7) + p(8 downto 3), 7);
                    rs <= R_CELL_B;
                when R_CELL_B =>
                    ob := rd_data(to_integer(p(2 downto 0)));
                    if p = hp then
                        if st_status = "01" then sg := 10; else sg := 9; end if;
                    elsif ob = '1' then sg := 11;
                    elsif p = fp then sg := 12;
                    else sg := 13;
                    end if;
                    seg(sg, R_CELL_N);
                when R_CELL_N =>
                    p <= p + 1;
                    if x = 23 then
                        seg(6, R_ROW_N);
                    else
                        x <= x + 1;
                        rs <= R_CELL_A;
                    end if;
                when R_ROW_N =>
                    if y = 11 then
                        rep_n <= 24;
                        seg(7, R_BOT);
                    else
                        y <= y + 1;
                        rs <= R_ROW;
                    end if;
                when R_BOT =>
                    if rep_n = 0 then
                        seg(8, R_STATUS);
                    else
                        rep_n <= rep_n - 1;
                        seg(3, R_BOT);
                    end if;
                when R_STATUS =>
                    if st_status = "01" then sg := 15;
                    elsif st_status = "10" then sg := 17;
                    elsif paused = '1' then sg := 16;
                    else sg := 14;
                    end if;
                    seg(sg, R_FOOT);
                when R_FOOT => seg(18, R_FLUSH);
                when R_FLUSH =>
                    e_go <= '1'; e_kind <= K_FLUSH;
                    ret <= R_DONE; rs <= R_WAIT;
                when R_DONE =>
                    ren_done <= '1';
                    rs <= R_IDLE;
                when R_WAIT =>
                    if e_done = '1' then rs <= ret; end if;
            end case;

            if rst = '1' then
                rs <= R_IDLE;
            end if;
        end if;
    end process;
end rtl;
