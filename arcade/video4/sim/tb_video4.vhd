-- Testbench: FX2 slave FIFO model (always ready) + key port + CS. Writes every byte the FPGA
-- puts into the FIFO to out.txt (one decimal per line; "P" = PKTEND, "C0"/"C1" = CS change,
-- "K<code>" = key sent). Key script and CS switching come from the KEYS generic:
-- Time runs 100x fast here (MS_CYCLES = 300, so "1 ms" = 10 us).
--   '^' = toggle burst mode (keys 5 us apart instead of 400 us)
--   a character = send that key, '~' = deselect for 100 ms then reselect, '.' = idle 20 ms.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity tb_video4 is
    generic (GAME : integer := 0; KEYS : string := "");
end tb_video4;

architecture sim of tb_video4 is
    signal IFCLK : std_logic := '0';
    signal RESET : std_logic := '1';
    signal CS    : std_logic := '1';
    signal pc    : std_logic_vector(7 downto 0) := (others => '0');
    signal fd    : std_logic_vector(7 downto 0);
    signal SLWR, PKTEND, SLOE, SLRD, FA0, FA1 : std_logic;
    signal done  : boolean := false;
    file fout : text open write_mode is "out.txt";
begin
    IFCLK <= not IFCLK after 16666 ps when not done;

    dut: entity work.video4_top generic map (GAME => GAME, MS_CYCLES => 300)
        port map (IFCLK => IFCLK, RESET => RESET, CS => CS, FLAGB => '1', pc => pc, fd => fd, SLWR => SLWR,
                  PKTEND => PKTEND, SLOE => SLOE, SLRD => SLRD, FIFOADR0 => FA0, FIFOADR1 => FA1);

    process(IFCLK)
        variable l : line;
    begin
        if rising_edge(IFCLK) then
            if CS = '1' and SLWR = '0' then
                write(l, to_integer(unsigned(fd))); writeline(fout, l);
            end if;
            if CS = '1' and PKTEND = '0' then
                write(l, string'("P")); writeline(fout, l);
            end if;
        end if;
    end process;

    process
        variable l : line;
        variable tog : std_logic := '0';
        variable fast : boolean := false;
    begin
        wait for 2 us;
        RESET <= '0';
        wait for 800 us;                                   -- 60 ms sel delay + first frame
        for i in KEYS'range loop
            if KEYS(i) = '~' then
                CS <= '0'; write(l, string'("C0")); writeline(fout, l);
                wait for 1 ms;
                CS <= '1'; write(l, string'("C1")); writeline(fout, l);
                wait for 800 us;
            elsif KEYS(i) = '^' then
                fast := not fast;
                if not fast then wait for 10 ms; end if;
            elsif KEYS(i) = '.' then
                wait for 200 us;
            else
                tog := not tog;
                pc <= tog & std_logic_vector(to_unsigned(character'pos(KEYS(i)), 7));
                write(l, string'("K") & integer'image(character'pos(KEYS(i)))); writeline(fout, l);
                if fast then wait for 5 us; else wait for 400 us; end if;
            end if;
        end loop;
        wait for 1 ms;
        done <= true;
        wait;
    end process;
end sim;
