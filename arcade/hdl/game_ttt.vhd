-- Tic-Tac-Toe: you are X, the FPGA is O.
-- AI priority: win > block > centre > random free corner > random free cell.
-- (It isn't perfect: a corner/opposite-corner fork beats it.)
-- Commands: '1'..'9' play cell (1 = top-left, row-major), 'N' new game (you start),
--           'F' new game (FPGA starts).
-- Registers: 1 'T', 2..10 cells (0 empty, 1 X, 2 O), 11 status (0 play, 1 X won,
--            2 O won, 3 draw), 12 last FPGA move (1..9, 0 none), 13 your wins,
--            14 FPGA wins, 15 draws, 16 illegal-move flag.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity game_ttt is
    port (
        clk       : in  std_logic;
        cmd_valid : in  std_logic;
        cmd       : in  unsigned(6 downto 0);
        rnd       : in  unsigned(31 downto 0);
        done      : out std_logic;
        rd_addr   : in  unsigned(6 downto 0);
        rd_data   : out std_logic_vector(7 downto 0)
    );
end game_ttt;

architecture rtl of game_ttt is
    type board_t is array(0 to 8) of unsigned(1 downto 0);
    type line_t  is array(0 to 2) of integer range 0 to 8;
    type lines_t is array(0 to 7) of line_t;
    constant LINES : lines_t := ((0,1,2), (3,4,5), (6,7,8), (0,3,6), (1,4,7), (2,5,8), (0,4,8), (2,4,6));
    constant E : unsigned(1 downto 0) := "00";
    constant X : unsigned(1 downto 0) := "01";
    constant O : unsigned(1 downto 0) := "10";

    function winner(b : board_t) return unsigned is
        variable w : unsigned(1 downto 0) := E;
    begin
        for l in 0 to 7 loop
            if b(LINES(l)(0)) /= E and b(LINES(l)(0)) = b(LINES(l)(1)) and b(LINES(l)(1)) = b(LINES(l)(2)) then
                w := b(LINES(l)(0));
            end if;
        end loop;
        return w;
    end function;

    function is_full(b : board_t) return boolean is
        variable f : boolean := true;
    begin
        for i in 0 to 8 loop
            if b(i) = E then f := false; end if;
        end loop;
        return f;
    end function;

    -- would placing 'who' on 'cell' complete a line?
    function completes(b : board_t; cell : integer; who : unsigned(1 downto 0)) return boolean is
        variable r   : boolean := false;
        variable cnt : integer range 0 to 3;
    begin
        for l in 0 to 7 loop
            if LINES(l)(0) = cell or LINES(l)(1) = cell or LINES(l)(2) = cell then
                cnt := 0;
                for k in 0 to 2 loop
                    if LINES(l)(k) /= cell and b(LINES(l)(k)) = who then cnt := cnt + 1; end if;
                end loop;
                if cnt = 2 then r := true; end if;
            end if;
        end loop;
        return r;
    end function;

    -- lowest flagged index >= start, else lowest flagged index overall; 9 = none
    function pick(f : std_logic_vector(0 to 8); start : integer range 0 to 8) return integer is
        variable r : integer range 0 to 9 := 9;
    begin
        for i in 8 downto 0 loop
            if f(i) = '1' and i < start then r := i; end if;
        end loop;
        for i in 8 downto 0 loop
            if f(i) = '1' and i >= start then r := i; end if;
        end loop;
        return r;
    end function;

    type st_t is (IDLE, AFTER_X, AI_MOVE, AFTER_O);
    signal st      : st_t := IDLE;
    signal board   : board_t := (others => E);
    signal status  : unsigned(1 downto 0) := "00";
    signal last    : unsigned(3 downto 0) := (others => '0');
    signal xwins, owins, draws : unsigned(7 downto 0) := (others => '0');
    signal illegal : std_logic := '0';
    signal ai_cell : integer range 0 to 8;
begin
    -- combinational AI
    process(board, rnd)
        variable fwin, fblk, fcor, ffree : std_logic_vector(0 to 8);
        variable start : integer range 0 to 8;
        variable m     : integer range 0 to 9;
    begin
        for i in 0 to 8 loop
            ffree(i) := '0'; fwin(i) := '0'; fblk(i) := '0'; fcor(i) := '0';
            if board(i) = E then
                ffree(i) := '1';
                if completes(board, i, O) then fwin(i) := '1'; end if;
                if completes(board, i, X) then fblk(i) := '1'; end if;
                if i = 0 or i = 2 or i = 6 or i = 8 then fcor(i) := '1'; end if;
            end if;
        end loop;
        start := to_integer(shift_right(rnd(7 downto 0) * to_unsigned(9, 4), 8));
        m := pick(fwin, start);
        if m = 9 then m := pick(fblk, start); end if;
        if m = 9 and ffree(4) = '1' then m := 4; end if;
        if m = 9 then m := pick(fcor, start); end if;
        if m = 9 then m := pick(ffree, start); end if;
        if m = 9 then m := 0; end if;                 -- board full; never used
        ai_cell <= m;
    end process;

    process(clk)
        variable c : integer range 0 to 127;
        variable i : integer range 0 to 8;
        variable w : unsigned(1 downto 0);
    begin
        if rising_edge(clk) then
            done <= '0';
            case st is
                when IDLE =>
                    if cmd_valid = '1' then
                        c := to_integer(cmd);
                        if c = 78 or c = 70 then              -- 'N' / 'F'
                            board   <= (others => E);
                            status  <= "00";
                            last    <= (others => '0');
                            illegal <= '0';
                            if c = 70 then st <= AI_MOVE; else done <= '1'; end if;
                        elsif c >= 49 and c <= 57 then        -- '1'..'9'
                            i := c - 49;
                            if status = "00" and board(i) = E then
                                board(i) <= X;
                                illegal  <= '0';
                                st <= AFTER_X;
                            else
                                illegal <= '1';
                                done <= '1';
                            end if;
                        else
                            done <= '1';
                        end if;
                    end if;
                when AFTER_X =>
                    w := winner(board);
                    if w = X then
                        status <= "01"; xwins <= xwins + 1; done <= '1'; st <= IDLE;
                    elsif is_full(board) then
                        status <= "11"; draws <= draws + 1; done <= '1'; st <= IDLE;
                    else
                        st <= AI_MOVE;
                    end if;
                when AI_MOVE =>
                    board(ai_cell) <= O;
                    last <= to_unsigned(ai_cell + 1, 4);
                    st <= AFTER_O;
                when AFTER_O =>
                    w := winner(board);
                    if w = O then
                        status <= "10"; owins <= owins + 1;
                    elsif is_full(board) then
                        status <= "11"; draws <= draws + 1;
                    end if;
                    done <= '1';
                    st <= IDLE;
            end case;
        end if;
    end process;

    process(rd_addr, board, status, last, xwins, owins, draws, illegal)
        variable a : integer range 0 to 127;
    begin
        a := to_integer(rd_addr);
        rd_data <= x"00";
        if a = 1 then
            rd_data <= x"54";                                  -- 'T'
        elsif a >= 2 and a <= 10 then
            for k in 0 to 8 loop
                if a = k + 2 then rd_data <= "000000" & std_logic_vector(board(k)); end if;
            end loop;
        elsif a = 11 then rd_data <= "000000" & std_logic_vector(status);
        elsif a = 12 then rd_data <= "0000" & std_logic_vector(last);
        elsif a = 13 then rd_data <= std_logic_vector(xwins);
        elsif a = 14 then rd_data <= std_logic_vector(owins);
        elsif a = 15 then rd_data <= std_logic_vector(draws);
        elsif a = 16 then rd_data <= "0000000" & illegal;
        end if;
    end process;
end rtl;
