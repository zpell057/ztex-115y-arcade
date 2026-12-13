-- FPGA 3: Mastermind, rendered in hardware: history, the row being typed, the secret at the end.
-- Keys: 1-6 add a peg (the 4th submits), backspace undo, c clear row, n new game.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.vid_pkg.all;

entity vg_mastermind is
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
end vg_mastermind;

architecture rtl of vg_mastermind is
    constant DOT  : string := u8(226, 151, 143);                        -- U+25CF black circle
    constant RING : string := u8(226, 151, 139);                        -- U+25CB white circle
    constant MID  : string := character'val(194) & character'val(183);  -- U+00B7 middle dot

    constant S0  : string := header(3, "MASTERMIND  -  FPGA 3 has a secret", "201")
                             & "  Guess the 4-peg code (6 colours, repeats allowed) in 10 tries." & NL
                             & "  " & fg("255") & DOT & SGR0 & " right colour, right place   "
                             & fg("245") & RING & SGR0 & " right colour, wrong place" & NL & NL;
    constant S1  : string := "   ";
    constant S2  : string := " ";
    constant S3  : string := "  ";
    constant S4  : string := fg("238") & RING & SGR0;                   -- empty peg
    constant S5  : string := fg("196") & DOT & SGR0;                    -- colours 1..6
    constant S6  : string := fg("46")  & DOT & SGR0;
    constant S7  : string := fg("226") & DOT & SGR0;
    constant S8  : string := fg("33")  & DOT & SGR0;
    constant S9  : string := fg("201") & DOT & SGR0;
    constant S10 : string := fg("51")  & DOT & SGR0;
    constant S11 : string := "   ";
    constant S12 : string := fg("255") & DOT & SGR0;                   -- black (right place)
    constant S13 : string := fg("245") & RING & SGR0;                  -- white (wrong place)
    constant S14 : string := DIM & "  " & u8(226, 134, 144) & " your guess" & SGR0;   -- U+2190
    constant S15 : string := DIM & MID & " " & MID & " " & MID & " " & MID & SGR0;
    constant S16 : string := NL;
    constant S17 : string := NL & "  Secret: ";
    constant S18 : string := "   " & BOLD & fg("46") & "Cracked it in ";
    constant S19 : string := "!" & SGR0 & "   n = new game" & NL;
    constant S20 : string := "   " & BOLD & fg("196") & "Out of guesses." & SGR0 & "   n = new game" & NL;
    constant S21 : string := NL & "  Colours: ";
    constant S22 : string := "=";
    constant S23 : string := NL & "  " & DIM & "1-6 add peg   backspace undo   c clear row   n new game" & SGR0
                             & NL & NL & FOOTER;

    constant ALLS : string := S0 & S1 & S2 & S3 & S4 & S5 & S6 & S7 & S8 & S9 & S10 & S11 & S12 & S13 & S14
                              & S15 & S16 & S17 & S18 & S19 & S20 & S21 & S22 & S23;
    constant ROM_LEN : integer := ALLS'length;
    constant SLEN : int_arr(0 to 23) := (S0'length, S1'length, S2'length, S3'length, S4'length, S5'length,
                                         S6'length, S7'length, S8'length, S9'length, S10'length, S11'length,
                                         S12'length, S13'length, S14'length, S15'length, S16'length,
                                         S17'length, S18'length, S19'length, S20'length, S21'length,
                                         S22'length, S23'length);
    constant SSTART : int_arr(0 to 23) := starts(SLEN);
    constant ROM : byte_arr(0 to ROM_LEN - 1) := to_rom(ALLS);
    constant PEG0 : integer := 4;                                       -- segment of colour 0 (empty)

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

    type rs_t is (R_IDLE, R_SNAP, R_ROW, R_RP2, R_RN, R_RN2, R_RB, R_HP_A, R_HP_B, R_HP_C, R_HP_N,
                  R_BK_A, R_BK_B, R_BK_C, R_BL, R_WH, R_CP_A, R_CP_B, R_CP_C, R_CP_N, R_RE, R_RNX,
                  R_BOT, R_SP_A, R_SP_B, R_SP_C, R_SP_N, R_CK2, R_CK3, R_CL, R_CL2, R_CL3, R_CL4, R_CLN,
                  R_TL, R_FL, R_DONE, R_WAIT);
    signal rs, ret : rs_t := R_IDLE;
    signal snap_i : integer range 0 to 2 := 0;
    signal nrows  : integer range 0 to 15 := 0;
    signal status : unsigned(1 downto 0) := "00";
    signal r      : integer range 0 to 9 := 0;
    signal p      : integer range 0 to 3 := 0;
    signal v      : integer range 1 to 6 := 1;
    signal nb, nw : integer range 0 to 7 := 0;
begin
    assert ROM_LEN <= 2**ROM_AW report "mastermind ROM too big" severity failure;
    rom_data <= ROM(rom_addr) when rom_addr < ROM_LEN else x"00";

    game: entity work.game_mastermind port map (clk => clk, cmd_valid => g_cmd_valid, cmd => g_cmd, rnd => rnd,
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
                        if k >= 49 and k <= 54 then                      -- '1'..'6'
                            g_cmd <= kc;
                            g_cmd_valid <= '1';
                            sq <= Q_GWAIT;
                        elsif k = 8 or k = 127 then                      -- backspace
                            g_cmd <= to_unsigned(8, 7);
                            g_cmd_valid <= '1';
                            sq <= Q_GWAIT;
                        elsif k = 99 then                                -- c
                            g_cmd <= to_unsigned(67, 7);
                            g_cmd_valid <= '1';
                            sq <= Q_GWAIT;
                        elsif k = 110 then                               -- n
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
            end if;
        end if;
    end process;

    ------------------------------------------------------------------ renderer
    -- Reads the core's registers on the fly: set rd_addr in one state, use rd_data in the next.
    process(clk)
        variable d : integer range 0 to 7;

        procedure seg(n : integer; nx : rs_t) is
        begin
            e_go <= '1'; e_kind <= K_SEG; e_addr <= SSTART(n); e_len <= SLEN(n);
            ret <= nx; rs <= R_WAIT;
        end procedure;
        procedure num(n : integer; nx : rs_t) is
        begin
            e_go <= '1'; e_kind <= K_NUM; e_val <= to_unsigned(n, 10);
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
            d := to_integer(unsigned(rd_data(2 downto 0)));
            if d > 6 then d := 0; end if;
            case rs is
                when R_IDLE =>
                    if ren_go = '1' then
                        snap_i  <= 0;
                        rd_addr <= to_unsigned(2, 7);
                        rs <= R_SNAP;
                    end if;
                when R_SNAP =>
                    case snap_i is
                        when 0 =>
                            nrows <= to_integer(unsigned(rd_data(3 downto 0)));
                            rd_addr <= to_unsigned(3, 7);
                            snap_i <= 1;
                        when others =>
                            status <= unsigned(rd_data(1 downto 0));
                            r <= 0;
                            seg(0, R_ROW);
                    end case;

                when R_ROW => seg(1, R_RP2);
                when R_RP2 =>
                    if r < 9 then seg(2, R_RN); else rs <= R_RN; end if;
                when R_RN  => num(r + 1, R_RN2);
                when R_RN2 => seg(3, R_RB);
                when R_RB =>
                    p <= 0;
                    if r < nrows then rs <= R_HP_A;
                    elsif r = nrows and status = "00" then rs <= R_CP_A;
                    else seg(15, R_RE);
                    end if;

                -- a scored row: 4 pegs, then black and white markers
                when R_HP_A => rd_addr <= to_unsigned(16 + 8 * r + p, 7); rs <= R_HP_B;
                when R_HP_B => seg(PEG0 + d, R_HP_C);
                when R_HP_C => seg(2, R_HP_N);
                when R_HP_N =>
                    if p = 3 then seg(11, R_BK_A);
                    else p <= p + 1; rs <= R_HP_A;
                    end if;
                when R_BK_A => rd_addr <= to_unsigned(16 + 8 * r + 4, 7); rs <= R_BK_B;
                when R_BK_B => nb <= d; rd_addr <= to_unsigned(16 + 8 * r + 5, 7); rs <= R_BK_C;
                when R_BK_C => nw <= d; rs <= R_BL;
                when R_BL =>
                    if nb > 0 then nb <= nb - 1; seg(12, R_BL); else rs <= R_WH; end if;
                when R_WH =>
                    if nw > 0 then nw <= nw - 1; seg(13, R_WH); else rs <= R_RE; end if;

                -- the row being typed (registers 5..8, 0 = not entered yet)
                when R_CP_A => rd_addr <= to_unsigned(5 + p, 7); rs <= R_CP_B;
                when R_CP_B => seg(PEG0 + d, R_CP_C);
                when R_CP_C => seg(2, R_CP_N);
                when R_CP_N =>
                    if p = 3 then seg(14, R_RE);
                    else p <= p + 1; rs <= R_CP_A;
                    end if;

                when R_RE  => seg(16, R_RNX);
                when R_RNX =>
                    if r = 9 then rs <= R_BOT;
                    else r <= r + 1; rs <= R_ROW;
                    end if;

                when R_BOT =>
                    p <= 0;
                    v <= 1;
                    if status /= "00" then seg(17, R_SP_A); else seg(21, R_CL); end if;
                when R_SP_A => rd_addr <= to_unsigned(9 + p, 7); rs <= R_SP_B;
                when R_SP_B => seg(PEG0 + d, R_SP_C);
                when R_SP_C => seg(2, R_SP_N);
                when R_SP_N =>
                    if p /= 3 then p <= p + 1; rs <= R_SP_A;
                    elsif status = "01" then seg(18, R_CK2);
                    else seg(20, R_TL);
                    end if;
                when R_CK2 => num(nrows, R_CK3);
                when R_CK3 => seg(19, R_TL);

                when R_CL  => chr(48 + v, R_CL2);
                when R_CL2 => seg(22, R_CL3);
                when R_CL3 => seg(PEG0 + v, R_CL4);
                when R_CL4 => seg(3, R_CLN);
                when R_CLN =>
                    if v = 6 then seg(16, R_TL);
                    else v <= v + 1; rs <= R_CL;
                    end if;

                when R_TL => seg(23, R_FL);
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
