-- Lights Out 5x5. Pressing a cell toggles it and its 4 neighbours. Turn all lights off.
-- Commands: 1..25 press cell (row*5+col+1), 'N' new random puzzle (always solvable,
--           because it's built by applying random presses to a dark board).
-- Registers: 1 'L', 2..5 lights bits 0..24 (LSB first), 6 moves, 7 solved flag.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity game_lights is
    port (
        clk       : in  std_logic;
        cmd_valid : in  std_logic;
        cmd       : in  unsigned(6 downto 0);
        rnd       : in  unsigned(31 downto 0);
        done      : out std_logic;
        rd_addr   : in  unsigned(6 downto 0);
        rd_data   : out std_logic_vector(7 downto 0)
    );
end game_lights;

architecture rtl of game_lights is
    type mask_arr is array(0 to 24) of std_logic_vector(24 downto 0);

    function make_masks return mask_arr is
        variable m : mask_arr;
        variable i : integer;
    begin
        for r in 0 to 4 loop
            for c in 0 to 4 loop
                i := r*5 + c;
                m(i) := (others => '0');
                m(i)(i) := '1';
                if r > 0 then m(i)(i-5) := '1'; end if;
                if r < 4 then m(i)(i+5) := '1'; end if;
                if c > 0 then m(i)(i-1) := '1'; end if;
                if c < 4 then m(i)(i+1) := '1'; end if;
            end loop;
        end loop;
        return m;
    end function;

    constant MASKS : mask_arr := make_masks;
    constant DARK  : std_logic_vector(24 downto 0) := (others => '0');

    type st_t is (IDLE, GEN, CHECK);
    signal st       : st_t := IDLE;
    signal lights   : std_logic_vector(24 downto 0) := "0010001110111110111000100";  -- a diamond
    signal moves    : unsigned(7 downto 0) := (others => '0');
    signal won      : std_logic := '0';
    signal gen_i    : integer range 0 to 24 := 0;
    signal gen_bits : std_logic_vector(24 downto 0) := (others => '0');
begin
    process(clk)
        variable c  : integer range 0 to 127;
        variable nl : std_logic_vector(24 downto 0);
    begin
        if rising_edge(clk) then
            done <= '0';
            case st is
                when IDLE =>
                    if cmd_valid = '1' then
                        c := to_integer(cmd);
                        if c >= 1 and c <= 25 then
                            if won = '0' then
                                nl := lights xor MASKS(c-1);
                                lights <= nl;
                                moves  <= moves + 1;
                                if nl = DARK then won <= '1'; end if;
                            end if;
                            done <= '1';
                        elsif c = 78 then                -- 'N'
                            lights   <= DARK;
                            moves    <= (others => '0');
                            won      <= '0';
                            gen_bits <= std_logic_vector(rnd(24 downto 0));
                            gen_i    <= 0;
                            st       <= GEN;
                        else
                            done <= '1';
                        end if;
                    end if;
                when GEN =>
                    if gen_bits(gen_i) = '1' then
                        lights <= lights xor MASKS(gen_i);
                    end if;
                    if gen_i = 24 then st <= CHECK; else gen_i <= gen_i + 1; end if;
                when CHECK =>
                    if lights = DARK then                -- unlucky: nothing to solve, roll again
                        gen_bits <= std_logic_vector(rnd(31 downto 7));
                        gen_i    <= 0;
                        st       <= GEN;
                    else
                        done <= '1';
                        st   <= IDLE;
                    end if;
            end case;
        end if;
    end process;

    process(rd_addr, lights, moves, won)
    begin
        case to_integer(rd_addr) is
            when 1      => rd_data <= x"4C";                       -- 'L'
            when 2      => rd_data <= lights(7 downto 0);
            when 3      => rd_data <= lights(15 downto 8);
            when 4      => rd_data <= lights(23 downto 16);
            when 5      => rd_data <= "0000000" & lights(24);
            when 6      => rd_data <= std_logic_vector(moves);
            when 7      => rd_data <= "0000000" & won;
            when others => rd_data <= x"00";
        end case;
    end process;
end rtl;
