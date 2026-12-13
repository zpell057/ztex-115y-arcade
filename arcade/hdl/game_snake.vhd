-- Snake on a 24x12 board. The host sends a 't' tick at its chosen speed, so it's real time.
-- Commands: 'w' 'a' 's' 'd' steer (reversing is ignored), 't' advance one step,
--           'N' new game.
-- Registers: 1 'S', 2 width, 3 height, 4/5 head position (lo/hi), 6/7 food position,
--            8/9 length, 10 status (0 play, 1 dead, 2 board full), 11 direction,
--            16..51 occupancy bitmap (bit b of byte j = cell 8*j+b; cell = y*24+x).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity game_snake is
    port (
        clk       : in  std_logic;
        cmd_valid : in  std_logic;
        cmd       : in  unsigned(6 downto 0);
        rnd       : in  unsigned(31 downto 0);
        done      : out std_logic;
        rd_addr   : in  unsigned(6 downto 0);
        rd_data   : out std_logic_vector(7 downto 0)
    );
end game_snake;

architecture rtl of game_snake is
    constant W : integer := 24;
    constant H : integer := 12;
    constant N : integer := W * H;              -- 288 cells

    function pos(x : unsigned(4 downto 0); y : unsigned(3 downto 0)) return unsigned is
        variable yy : unsigned(8 downto 0);
    begin
        yy := resize(y, 9);
        return shift_left(yy, 4) + shift_left(yy, 3) + resize(x, 9);   -- y*24 + x
    end function;

    type ring_t is array(0 to 511) of unsigned(8 downto 0);  -- body positions, tail..head
    signal ring : ring_t;
    signal we    : std_logic := '0';
    signal waddr : unsigned(8 downto 0) := (others => '0');
    signal wdata : unsigned(8 downto 0) := (others => '0');

    signal occ      : std_logic_vector(0 to N-1) := (others => '0');
    signal head_idx : unsigned(8 downto 0) := (others => '0');
    signal tail_idx : unsigned(8 downto 0) := (others => '0');
    signal tailpos  : unsigned(8 downto 0);
    signal hx       : unsigned(4 downto 0) := to_unsigned(12, 5);
    signal hy       : unsigned(3 downto 0) := to_unsigned(6, 4);
    signal food     : unsigned(8 downto 0) := (others => '0');
    signal len      : unsigned(9 downto 0) := (others => '0');
    signal status   : unsigned(1 downto 0) := "01";   -- "dead" until the first 'N'
    signal dir      : unsigned(1 downto 0) := "01";   -- 0 up, 1 right, 2 down, 3 left
    signal req_dir  : unsigned(1 downto 0) := "01";

    type st_t is (IDLE, INIT1, INIT2, INIT3, FOOD_ST);
    signal st : st_t := IDLE;
begin
    -- body RAM: one write port, asynchronous read of the tail
    process(clk)
    begin
        if rising_edge(clk) then
            if we = '1' then
                ring(to_integer(waddr)) <= wdata;
            end if;
        end if;
    end process;
    tailpos <= ring(to_integer(tail_idx));

    process(clk)
        variable c    : integer range 0 to 127;
        variable nd   : unsigned(1 downto 0);
        variable nx   : unsigned(4 downto 0);
        variable ny   : unsigned(3 downto 0);
        variable wall : boolean;
        variable np   : unsigned(8 downto 0);
        variable eat  : boolean;
        variable cand : unsigned(24 downto 0);
    begin
        if rising_edge(clk) then
            done <= '0';
            we   <= '0';
            case st is
                when IDLE =>
                    if cmd_valid = '1' then
                        c := to_integer(cmd);
                        if c = 78 then                                       -- 'N'
                            occ      <= (others => '0');
                            tail_idx <= to_unsigned(0, 9);
                            head_idx <= to_unsigned(2, 9);
                            len      <= to_unsigned(3, 10);
                            hx       <= to_unsigned(12, 5);
                            hy       <= to_unsigned(6, 4);
                            dir      <= "01";
                            req_dir  <= "01";
                            status   <= "00";
                            st       <= INIT1;
                        elsif c = 119 or c = 100 or c = 115 or c = 97 then  -- w d s a
                            if    c = 119 then nd := "00";
                            elsif c = 100 then nd := "01";
                            elsif c = 115 then nd := "10";
                            else               nd := "11";
                            end if;
                            if (nd xor dir) /= "10" then req_dir <= nd; end if;  -- no reversing
                            done <= '1';
                        elsif c = 116 and status = "00" then                 -- 't'
                            nd := req_dir;
                            dir <= nd;
                            nx := hx; ny := hy; wall := false;
                            case nd is
                                when "00"   => if hy = 0     then wall := true; else ny := hy - 1; end if;
                                when "01"   => if hx = W - 1 then wall := true; else nx := hx + 1; end if;
                                when "10"   => if hy = H - 1 then wall := true; else ny := hy + 1; end if;
                                when others => if hx = 0     then wall := true; else nx := hx - 1; end if;
                            end case;
                            np  := pos(nx, ny);
                            eat := (np = food);
                            if wall then
                                status <= "01";
                                done   <= '1';
                            elsif occ(to_integer(np)) = '1' and not (np = tailpos and not eat) then
                                status <= "01";                              -- bit itself
                                done   <= '1';
                            else
                                if not eat then
                                    occ(to_integer(tailpos)) <= '0';
                                    tail_idx <= tail_idx + 1;
                                end if;
                                occ(to_integer(np)) <= '1';
                                we       <= '1';
                                waddr    <= head_idx + 1;
                                wdata    <= np;
                                head_idx <= head_idx + 1;
                                hx <= nx;
                                hy <= ny;
                                if eat then
                                    len <= len + 1;
                                    if len + 1 >= N then
                                        status <= "10";
                                        done   <= '1';
                                    else
                                        st <= FOOD_ST;
                                    end if;
                                else
                                    done <= '1';
                                end if;
                            end if;
                        else
                            done <= '1';
                        end if;
                    end if;
                when INIT1 =>
                    we <= '1'; waddr <= to_unsigned(0, 9); wdata <= to_unsigned(6*W + 10, 9);
                    occ(6*W + 10) <= '1';
                    st <= INIT2;
                when INIT2 =>
                    we <= '1'; waddr <= to_unsigned(1, 9); wdata <= to_unsigned(6*W + 11, 9);
                    occ(6*W + 11) <= '1';
                    st <= INIT3;
                when INIT3 =>
                    we <= '1'; waddr <= to_unsigned(2, 9); wdata <= to_unsigned(6*W + 12, 9);
                    occ(6*W + 12) <= '1';
                    st <= FOOD_ST;
                when FOOD_ST =>                                              -- retry until free
                    cand := rnd(15 downto 0) * to_unsigned(N, 9);
                    if occ(to_integer(cand(24 downto 16))) = '0' then
                        food <= cand(24 downto 16);
                        done <= '1';
                        st   <= IDLE;
                    end if;
            end case;
        end if;
    end process;

    process(rd_addr, hx, hy, food, len, status, dir, occ)
        variable a  : integer range 0 to 127;
        variable hp : unsigned(8 downto 0);
        variable d  : std_logic_vector(7 downto 0);
    begin
        a  := to_integer(rd_addr);
        hp := pos(hx, hy);
        d  := x"00";
        case a is
            when 1      => d := x"53";                                       -- 'S'
            when 2      => d := std_logic_vector(to_unsigned(W, 8));
            when 3      => d := std_logic_vector(to_unsigned(H, 8));
            when 4      => d := std_logic_vector(hp(7 downto 0));
            when 5      => d := "0000000" & hp(8);
            when 6      => d := std_logic_vector(food(7 downto 0));
            when 7      => d := "0000000" & food(8);
            when 8      => d := std_logic_vector(len(7 downto 0));
            when 9      => d := "000000" & std_logic_vector(len(9 downto 8));
            when 10     => d := "000000" & std_logic_vector(status);
            when 11     => d := "000000" & std_logic_vector(dir);
            when others =>
                for j in 0 to N/8 - 1 loop
                    if a = 16 + j then
                        for b in 0 to 7 loop
                            d(b) := occ(8*j + b);
                        end loop;
                    end if;
                end loop;
        end case;
        rd_data <= d;
    end process;
end rtl;
