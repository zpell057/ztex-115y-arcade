-- FPGA-rendered arcade for the ZTEX 1.15y: each of the four FPGAs runs one game and renders it as
-- ANSI/UTF-8 terminal text into the FX2 slave FIFO when it is selected (CS). The bitstream for a
-- given FPGA is built with GAME = 0 Snake, 1 Lights Out, 2 Tic-Tac-Toe, 3 Mastermind.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.vid_pkg.all;

entity video4_top is
    generic (GAME : integer := 0; MS_CYCLES : integer := 30000);
    port (
        IFCLK    : in  std_logic;
        RESET    : in  std_logic;                       -- PA7, high = reset
        CS       : in  std_logic;
        FLAGB    : in  std_logic;                       -- EP2 full flag, low = full
        pc       : in  std_logic_vector(7 downto 0);    -- key port
        fd       : out std_logic_vector(7 downto 0);
        SLWR     : out std_logic;
        PKTEND   : out std_logic;
        SLOE     : out std_logic;
        SLRD     : out std_logic;
        FIFOADR0 : out std_logic;
        FIFOADR1 : out std_logic
    );
end video4_top;

architecture rtl of video4_top is
    signal rst, sel_ok, redraw, key_valid, key_rdy, ms_tick, e_go, e_done : std_logic;
    signal rnd      : unsigned(31 downto 0);
    signal key_code : unsigned(6 downto 0);
    signal e_kind   : std_logic_vector(1 downto 0);
    signal e_addr, e_len, rom_addr : integer range 0 to 2**ROM_AW - 1;
    signal e_val    : unsigned(9 downto 0);
    signal rom_data : std_logic_vector(7 downto 0);
begin
    core: entity work.vid_core generic map (MS_CYCLES => MS_CYCLES) port map (
        IFCLK => IFCLK, RESET => RESET, CS => CS, FLAGB => FLAGB, pc => pc, fd => fd, SLWR => SLWR,
        PKTEND => PKTEND, SLOE => SLOE, SLRD => SLRD, FIFOADR0 => FIFOADR0, FIFOADR1 => FIFOADR1,
        rst => rst, rnd => rnd, sel_ok => sel_ok, redraw => redraw, key_valid => key_valid,
        key_code => key_code, key_rdy => key_rdy, ms_tick => ms_tick, e_go => e_go, e_kind => e_kind, e_addr => e_addr,
        e_len => e_len, e_val => e_val, e_done => e_done, rom_addr => rom_addr, rom_data => rom_data);

    g0: if GAME = 0 generate
        g: entity work.vg_snake port map (clk => IFCLK, rst => rst, rnd => rnd, sel_ok => sel_ok, redraw => redraw,
            key_valid => key_valid, key_code => key_code, key_rdy => key_rdy, ms_tick => ms_tick, e_go => e_go, e_kind => e_kind,
            e_addr => e_addr, e_len => e_len, e_val => e_val, e_done => e_done, rom_addr => rom_addr, rom_data => rom_data);
    end generate;
    g1: if GAME = 1 generate
        g: entity work.vg_lights port map (clk => IFCLK, rst => rst, rnd => rnd, sel_ok => sel_ok, redraw => redraw,
            key_valid => key_valid, key_code => key_code, key_rdy => key_rdy, ms_tick => ms_tick, e_go => e_go, e_kind => e_kind,
            e_addr => e_addr, e_len => e_len, e_val => e_val, e_done => e_done, rom_addr => rom_addr, rom_data => rom_data);
    end generate;
    g2: if GAME = 2 generate
        g: entity work.vg_ttt port map (clk => IFCLK, rst => rst, rnd => rnd, sel_ok => sel_ok, redraw => redraw,
            key_valid => key_valid, key_code => key_code, key_rdy => key_rdy, ms_tick => ms_tick, e_go => e_go, e_kind => e_kind,
            e_addr => e_addr, e_len => e_len, e_val => e_val, e_done => e_done, rom_addr => rom_addr, rom_data => rom_data);
    end generate;
    g3: if GAME = 3 generate
        g: entity work.vg_mastermind port map (clk => IFCLK, rst => rst, rnd => rnd, sel_ok => sel_ok, redraw => redraw,
            key_valid => key_valid, key_code => key_code, key_rdy => key_rdy, ms_tick => ms_tick, e_go => e_go, e_kind => e_kind,
            e_addr => e_addr, e_len => e_len, e_val => e_val, e_done => e_done, rom_addr => rom_addr, rom_data => rom_data);
    end generate;
end rtl;
