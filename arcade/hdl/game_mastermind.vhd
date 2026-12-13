-- Mastermind: the FPGA picks a secret code of 4 pegs from 6 colours (repeats allowed).
-- You get 10 guesses. Each one is scored with black (right colour, right place) and
-- white (right colour, wrong place).
-- Commands: '1'..'6' add a peg (the 4th peg submits the guess), 8 backspace,
--           'C' clear the current guess, 'N' new game.
-- Registers: 1 'M', 2 guesses made, 3 status (0 play, 1 won, 2 lost), 4 pegs entered,
--            5..8 current pegs (1..6, 0 empty), 9..12 secret (only shown after the game ends),
--            16+8*row: pegs 0..3 (1..6), +4 black, +5 white   (rows 0..9).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity game_mastermind is
    port (
        clk       : in  std_logic;
        cmd_valid : in  std_logic;
        cmd       : in  unsigned(6 downto 0);
        rnd       : in  unsigned(31 downto 0);
        done      : out std_logic;
        rd_addr   : in  unsigned(6 downto 0);
        rd_data   : out std_logic_vector(7 downto 0)
    );
end game_mastermind;

architecture rtl of game_mastermind is
    type pegs_t is array(0 to 3) of unsigned(2 downto 0);   -- colours 0..5
    type hist_t is array(0 to 9) of pegs_t;
    type cnt_t  is array(0 to 9) of unsigned(2 downto 0);

    type st_t is (IDLE, SCORE);
    signal st     : st_t := IDLE;
    signal secret : pegs_t := ("000", "001", "010", "011");
    signal guess  : pegs_t := (others => "000");
    signal plen   : integer range 0 to 4 := 0;
    signal nrows  : integer range 0 to 10 := 0;
    signal status : unsigned(1 downto 0) := "00";
    signal hist   : hist_t := (others => (others => "000"));
    signal hblack : cnt_t := (others => "000");
    signal hwhite : cnt_t := (others => "000");
begin
    process(clk)
        variable c      : integer range 0 to 127;
        variable b, t   : integer range 0 to 4;
        variable cg, cs : integer range 0 to 4;
    begin
        if rising_edge(clk) then
            done <= '0';
            case st is
                when IDLE =>
                    if cmd_valid = '1' then
                        c := to_integer(cmd);
                        if c = 78 then                                    -- 'N'
                            for k in 0 to 3 loop                          -- (byte * 6) >> 8 = 0..5
                                secret(k) <= resize(shift_right(rnd(8*k+7 downto 8*k) * to_unsigned(6, 3), 8), 3);
                            end loop;
                            nrows  <= 0;
                            status <= "00";
                            plen   <= 0;
                            done   <= '1';
                        elsif c >= 49 and c <= 54 then                    -- '1'..'6'
                            if status = "00" and plen < 4 then
                                guess(plen) <= to_unsigned(c - 49, 3);
                                if plen = 3 then
                                    plen <= 4;
                                    st   <= SCORE;
                                else
                                    plen <= plen + 1;
                                    done <= '1';
                                end if;
                            else
                                done <= '1';
                            end if;
                        elsif c = 8 or c = 127 then                       -- backspace
                            if plen > 0 then plen <= plen - 1; end if;
                            done <= '1';
                        elsif c = 67 then                                 -- 'C'
                            plen <= 0;
                            done <= '1';
                        else
                            done <= '1';
                        end if;
                    end if;
                when SCORE =>
                    b := 0;
                    for i in 0 to 3 loop
                        if guess(i) = secret(i) then b := b + 1; end if;
                    end loop;
                    t := 0;
                    for col in 0 to 5 loop
                        cg := 0; cs := 0;
                        for i in 0 to 3 loop
                            if guess(i)  = col then cg := cg + 1; end if;
                            if secret(i) = col then cs := cs + 1; end if;
                        end loop;
                        if cg < cs then t := t + cg; else t := t + cs; end if;
                    end loop;
                    hist(nrows)   <= guess;
                    hblack(nrows) <= to_unsigned(b, 3);
                    hwhite(nrows) <= to_unsigned(t - b, 3);
                    nrows <= nrows + 1;
                    plen  <= 0;
                    if b = 4 then
                        status <= "01";
                    elsif nrows = 9 then
                        status <= "10";
                    end if;
                    done <= '1';
                    st   <= IDLE;
            end case;
        end if;
    end process;

    process(rd_addr, secret, guess, plen, nrows, status, hist, hblack, hwhite)
        variable a : integer range 0 to 127;
        variable k : integer range 0 to 7;
    begin
        a := to_integer(rd_addr);
        k := to_integer(rd_addr(2 downto 0));
        rd_data <= x"00";
        if a = 1 then
            rd_data <= x"4D";                                             -- 'M'
        elsif a = 2 then rd_data <= std_logic_vector(to_unsigned(nrows, 8));
        elsif a = 3 then rd_data <= "000000" & std_logic_vector(status);
        elsif a = 4 then rd_data <= std_logic_vector(to_unsigned(plen, 8));
        elsif a >= 5 and a <= 8 then
            for p in 0 to 3 loop
                if a = 5 + p and p < plen then
                    rd_data <= "00000" & std_logic_vector(guess(p) + 1);
                end if;
            end loop;
        elsif a >= 9 and a <= 12 then
            for p in 0 to 3 loop
                if a = 9 + p and status /= "00" then
                    rd_data <= "00000" & std_logic_vector(secret(p) + 1);
                end if;
            end loop;
        elsif a >= 16 and a < 96 then
            for r in 0 to 9 loop
                if to_integer(rd_addr(6 downto 3)) = r + 2 and r < nrows then
                    if k < 4 then
                        for p in 0 to 3 loop
                            if k = p then rd_data <= "00000" & std_logic_vector(hist(r)(p) + 1); end if;
                        end loop;
                    elsif k = 4 then
                        rd_data <= "00000" & std_logic_vector(hblack(r));
                    elsif k = 5 then
                        rd_data <= "00000" & std_logic_vector(hwhite(r));
                    end if;
                end if;
            end loop;
        end if;
    end process;
end rtl;
