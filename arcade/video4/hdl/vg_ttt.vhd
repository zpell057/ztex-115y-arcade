-- FPGA 2: Tic-Tac-Toe (you X, the FPGA O), rendered in hardware. The status messages ("The FPGA
-- played 7", "That square is taken") are built here from the core's registers.
-- Keys: 1-9 play, n new game (you start), f new game (FPGA starts).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.vid_pkg.all;

entity vg_ttt is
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
end vg_ttt;

architecture rtl of vg_ttt is
    constant HH : string := u8(226, 148, 129);    -- U+2501 heavy horizontal
    constant HX : string := u8(226, 149, 139);    -- U+254B heavy cross
    constant HV : string := u8(226, 148, 131);    -- U+2503 heavy vertical

    constant S0  : string := header(2, "TIC-TAC-TOE  -  you vs FPGA 2", "39")
                             & "  You: " & fg("51") & BOLD & "X" & SGR0 & "   FPGA: " & fg("203") & BOLD & "O" & SGR0
                             & "        Score  you ";
    constant S1  : string := " : ";
    constant S2  : string := " FPGA   (draws ";
    constant S3  : string := ")" & NL & NL;
    constant S4  : string := "      ";
    constant S5  : string := fg("51") & BOLD & " X " & SGR0;
    constant S6  : string := fg("203") & BOLD & " O " & SGR0;
    constant S7  : string := fg("203") & BOLD & ESC & "[4m" & " O " & SGR0;   -- the FPGA's last move
    constant S8  : string := DIM & " ";
    constant S9  : string := " " & SGR0;
    constant S10 : string := fg("240") & HV & SGR0;
    constant S11 : string := NL & "      " & fg("240") & HH & HH & HH & HX & HH & HH & HH & HX & HH & HH & HH & SGR0 & NL;
    constant S12 : string := NL & NL & "  ";
    constant S13 : string := BOLD & fg("46") & "You win! " & SGR0 & "(the FPGA is sulking)";
    constant S14 : string := BOLD & fg("196") & "The FPGA wins." & SGR0;
    constant S15 : string := BOLD & fg("226") & "Draw." & SGR0;
    constant S16 : string := fg("196") & "That square is taken." & SGR0;
    constant S17 : string := "The FPGA played ";
    constant S18 : string := ". Your move.";
    constant S19 : string := "Your move.";
    constant S20 : string := NL & NL & "  " & DIM & "1-9 play   n new game (you start)   f new game (FPGA starts)"
                             & SGR0 & NL & NL & FOOTER;

    constant ALLS : string := S0 & S1 & S2 & S3 & S4 & S5 & S6 & S7 & S8 & S9 & S10 & S11 & S12 & S13 & S14
                              & S15 & S16 & S17 & S18 & S19 & S20;
    constant ROM_LEN : integer := ALLS'length;
    constant SLEN : int_arr(0 to 20) := (S0'length, S1'length, S2'length, S3'length, S4'length, S5'length,
                                         S6'length, S7'length, S8'length, S9'length, S10'length, S11'length,
                                         S12'length, S13'length, S14'length, S15'length, S16'length,
                                         S17'length, S18'length, S19'length, S20'length);
    constant SSTART : int_arr(0 to 20) := starts(SLEN);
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
    signal ren_go, ren_done : std_logic := '0';

    type rs_t is (R_IDLE, R_SNAP, R_N1, R_S1, R_N2, R_S2, R_N3, R_S3, R_ROW, R_CELL, R_DIG, R_E2, R_CSEP,
                  R_MSG, R_LD, R_LD2, R_TAIL, R_FL, R_DONE, R_WAIT);
    signal rs, ret : rs_t := R_IDLE;
    -- snapshot of registers 2..16: cells 0..8, status, last, xwins, owins, draws, illegal
    type snap_t is array(0 to 14) of std_logic_vector(7 downto 0);
    signal snap   : snap_t := (others => (others => '0'));
    signal snap_i : integer range 0 to 15 := 0;
    signal row, col : integer range 0 to 2 := 0;
begin
    assert ROM_LEN <= 2**ROM_AW report "ttt ROM too big" severity failure;
    rom_data <= ROM(rom_addr) when rom_addr < ROM_LEN else x"00";

    game: entity work.game_ttt port map (clk => clk, cmd_valid => g_cmd_valid, cmd => g_cmd, rnd => rnd,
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
                        if k >= 49 and k <= 57 then                      -- '1'..'9'
                            g_cmd <= kc;
                            g_cmd_valid <= '1';
                            sq <= Q_GWAIT;
                        elsif k = 110 then                               -- n
                            g_cmd <= to_unsigned(78, 7);
                            g_cmd_valid <= '1';
                            sq <= Q_GWAIT;
                        elsif k = 102 then                               -- f
                            g_cmd <= to_unsigned(70, 7);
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
            end if;
        end if;
    end process;

    ------------------------------------------------------------------ renderer
    process(clk)
        variable i : integer range 0 to 8;
        variable v : std_logic_vector(7 downto 0);

        procedure seg(n : integer; nx : rs_t) is
        begin
            e_go <= '1'; e_kind <= K_SEG; e_addr <= SSTART(n); e_len <= SLEN(n);
            ret <= nx; rs <= R_WAIT;
        end procedure;
        procedure num(v : std_logic_vector(7 downto 0); nx : rs_t) is
        begin
            e_go <= '1'; e_kind <= K_NUM; e_val <= resize(unsigned(v), 10);
            ret <= nx; rs <= R_WAIT;
        end procedure;
        procedure chr(cc : integer; nx : rs_t) is
        begin
            e_go <= '1'; e_kind <= K_CHR; e_val <= to_unsigned(cc, 10);
            ret <= nx; rs <= R_WAIT;
        end procedure;
    begin
        if rising_edge(clk) then
            ren_done <= '0';
            e_go     <= '0';
            i := row * 3 + col;
            case rs is
                when R_IDLE =>
                    if ren_go = '1' then
                        snap_i  <= 0;
                        rd_addr <= to_unsigned(2, 7);
                        rs <= R_SNAP;
                    end if;
                when R_SNAP =>                                    -- rd_addr = snap_i + 2 now
                    snap(snap_i) <= rd_data;
                    if snap_i = 14 then
                        seg(0, R_N1);
                    else
                        snap_i  <= snap_i + 1;
                        rd_addr <= to_unsigned(snap_i + 3, 7);
                    end if;

                when R_N1 => num(snap(11), R_S1);                 -- your wins
                when R_S1 => seg(1, R_N2);
                when R_N2 => num(snap(12), R_S2);                 -- FPGA wins
                when R_S2 => seg(2, R_N3);
                when R_N3 => num(snap(13), R_S3);                 -- draws
                when R_S3 => row <= 0; seg(3, R_ROW);

                when R_ROW => col <= 0; seg(4, R_CELL);
                when R_CELL =>
                    v := snap(i);
                    if v(1 downto 0) = "01" then
                        seg(5, R_CSEP);
                    elsif v(1 downto 0) = "10" then
                        if unsigned(snap(10)) = i + 1 then seg(7, R_CSEP); else seg(6, R_CSEP); end if;
                    else
                        seg(8, R_DIG);
                    end if;
                when R_DIG => chr(49 + i, R_E2);
                when R_E2  => seg(9, R_CSEP);
                when R_CSEP =>
                    if col < 2 then
                        col <= col + 1;
                        seg(10, R_CELL);
                    elsif row < 2 then
                        row <= row + 1;
                        seg(11, R_ROW);
                    else
                        seg(12, R_MSG);
                    end if;

                when R_MSG =>
                    v := snap(9);                                 -- status
                    if v(1 downto 0) = "01" then seg(13, R_TAIL);
                    elsif v(1 downto 0) = "10" then seg(14, R_TAIL);
                    elsif v(1 downto 0) = "11" then seg(15, R_TAIL);
                    elsif snap(14)(0) = '1' then seg(16, R_TAIL);
                    elsif unsigned(snap(10)) /= 0 then seg(17, R_LD);
                    else seg(19, R_TAIL);
                    end if;
                when R_LD  => chr(48 + to_integer(unsigned(snap(10)(3 downto 0))), R_LD2);
                when R_LD2 => seg(18, R_TAIL);
                when R_TAIL => seg(20, R_FL);
                when R_FL =>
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
