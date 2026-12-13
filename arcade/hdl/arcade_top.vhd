-- ZTEX 1.15y "FPGA Arcade" top level. One game per FPGA, chosen by generic GAME.
--
-- Uses the stock ucecho FX2 firmware: for every byte the host sends, the FX2 writes it
-- to port C (pc) and immediately reads port B (pb) back. On top of that:
--   0x00          separator. Arms the command detector.
--   0x01..0x7F    command. Fires once on a stable 0x00 -> cmd transition while CS=1.
--                 The host repeats the cmd byte as padding, which gives the game time.
--   0x80..0xFF    read request: pb returns register (pc & 0x7F) of the game's map.
--                 Register 0 is a sequence counter that increments when a command finishes.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity arcade_top is
    generic ( GAME : integer := 0 );   -- 0 snake, 1 lights out, 2 tic-tac-toe, 3 mastermind
    port (
        pc  : in  std_logic_vector(7 downto 0);
        pb  : out std_logic_vector(7 downto 0);
        CS  : in  std_logic;
        CLK : in  std_logic
    );
end arcade_top;

architecture rtl of arcade_top is
    signal pc_s1, pc_s2, pc_last : std_logic_vector(7 downto 0) := (others => '1');
    signal cs_s1, cs_s2 : std_logic := '0';
    signal stab_cnt  : unsigned(2 downto 0) := (others => '0');
    signal armed     : std_logic := '0';
    signal cmd_valid : std_logic := '0';
    signal cmd       : unsigned(6 downto 0) := (others => '0');
    signal rnd       : unsigned(31 downto 0) := x"2545F491";
    signal seq       : unsigned(7 downto 0) := (others => '0');
    signal done      : std_logic;
    signal rd_addr   : unsigned(6 downto 0);
    signal game_data : std_logic_vector(7 downto 0);
    signal pb_reg    : std_logic_vector(7 downto 0) := (others => '0');
begin
    pb <= pb_reg when CS = '1' else (others => 'Z');
    rd_addr <= unsigned(pc(6 downto 0));

    -- read path: one register stage, same latency as the ucecho example
    process(CLK)
    begin
        if rising_edge(CLK) then
            if pc(7) = '0' then
                pb_reg <= (others => '0');
            elsif rd_addr = 0 then
                pb_reg <= std_logic_vector(seq);
            else
                pb_reg <= game_data;
            end if;
        end if;
    end process;

    -- xorshift32 random generator, free running. Human timing gives the entropy.
    process(CLK)
        variable x : unsigned(31 downto 0);
    begin
        if rising_edge(CLK) then
            x := rnd;
            x := x xor shift_left(x, 13);
            x := x xor shift_right(x, 17);
            x := x xor shift_left(x, 5);
            rnd <= x;
        end if;
    end process;

    -- command detector: synchronise, require 4 equal samples, act on 0x00 -> cmd
    process(CLK)
    begin
        if rising_edge(CLK) then
            pc_s1 <= pc;  pc_s2 <= pc_s1;
            cs_s1 <= CS;  cs_s2 <= cs_s1;
            cmd_valid <= '0';
            if cs_s2 = '0' then
                armed <= '0';
            end if;
            if pc_s2 /= pc_last then
                pc_last  <= pc_s2;
                stab_cnt <= (others => '0');
            elsif stab_cnt /= 7 then
                stab_cnt <= stab_cnt + 1;
                if stab_cnt = 3 and cs_s2 = '1' then      -- value just became stable
                    if pc_last = x"00" then
                        armed <= '1';
                    else
                        armed <= '0';
                        if armed = '1' and pc_last(7) = '0' then
                            cmd_valid <= '1';
                            cmd <= unsigned(pc_last(6 downto 0));
                        end if;
                    end if;
                end if;
            end if;
            if done = '1' then
                seq <= seq + 1;
            end if;
        end if;
    end process;

    g_snake: if GAME = 0 generate
        u: entity work.game_snake port map (clk => CLK, cmd_valid => cmd_valid, cmd => cmd, rnd => rnd,
                                            done => done, rd_addr => rd_addr, rd_data => game_data);
    end generate;
    g_lights: if GAME = 1 generate
        u: entity work.game_lights port map (clk => CLK, cmd_valid => cmd_valid, cmd => cmd, rnd => rnd,
                                             done => done, rd_addr => rd_addr, rd_data => game_data);
    end generate;
    g_ttt: if GAME = 2 generate
        u: entity work.game_ttt port map (clk => CLK, cmd_valid => cmd_valid, cmd => cmd, rnd => rnd,
                                          done => done, rd_addr => rd_addr, rd_data => game_data);
    end generate;
    g_mm: if GAME = 3 generate
        u: entity work.game_mastermind port map (clk => CLK, cmd_valid => cmd_valid, cmd => cmd, rnd => rnd,
                                                 done => done, rd_addr => rd_addr, rd_data => game_data);
    end generate;
end rtl;
