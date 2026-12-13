-- Shared machinery of the FPGA-rendered arcade (one game per FPGA, all four share the FX2 bus).
--   * reset synchroniser and xorshift random generator
--   * CS handling: sel_ok goes high 60 ms after this FPGA is selected, and redraw pulses then.
--     The 60 ms let the host flush whatever the previously selected FPGA left behind.
--   * key decoder (port C: bit 7 toggles once per key). The toggle is tracked all the time, but
--     keys are only taken while sel_ok = 1, because the keys reach all four FPGAs. Keys go into a
--     16-entry FIFO and are handed to the game one at a time (key_valid pulse) while it says
--     key_rdy, so fast typing during a frame isn't lost. The FIFO is emptied on deselect.
--   * millisecond tick
--   * emitter: runs one job at a time for the game's renderer (ROM segment, single byte, decimal
--     number, end of frame) and reports e_done. The game provides the ROM (rom_addr -> rom_data).
--   * FIFO writer: FX2 slave FIFO master (8 bit, max one byte per 4 IFCLKs, PKTEND per frame).
--     While not "synced" it accepts and discards bytes, so a deselected FPGA never stalls. It
--     syncs at the start of a frame once sel_ok = 1, so the host only ever sees whole frames.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.vid_pkg.all;

entity vid_core is
    generic (MS_CYCLES : integer := 30000);   -- IFCLK cycles per millisecond (smaller in simulation)
    port (
        -- FX2 side
        IFCLK    : in  std_logic;
        RESET    : in  std_logic;
        CS       : in  std_logic;
        FLAGB    : in  std_logic;
        pc       : in  std_logic_vector(7 downto 0);
        fd       : out std_logic_vector(7 downto 0);
        SLWR     : out std_logic;
        PKTEND   : out std_logic;
        SLOE     : out std_logic;
        SLRD     : out std_logic;
        FIFOADR0 : out std_logic;
        FIFOADR1 : out std_logic;
        -- game side
        rst       : out std_logic;
        rnd       : out unsigned(31 downto 0);
        sel_ok    : out std_logic;
        redraw    : out std_logic;
        key_valid : out std_logic;
        key_code  : out unsigned(6 downto 0);
        key_rdy   : in  std_logic;
        ms_tick   : out std_logic;
        e_go      : in  std_logic;
        e_kind    : in  std_logic_vector(1 downto 0);
        e_addr    : in  integer range 0 to 2**ROM_AW - 1;
        e_len     : in  integer range 0 to 2**ROM_AW - 1;
        e_val     : in  unsigned(9 downto 0);
        e_done    : out std_logic;
        rom_addr  : out integer range 0 to 2**ROM_AW - 1;
        rom_data  : in  std_logic_vector(7 downto 0)
    );
end vid_core;

architecture rtl of vid_core is
    signal rst_s1, rst_i : std_logic := '1';
    signal rnd_i : unsigned(31 downto 0) := x"2545F491";

    -- selection
    signal cs_s1, sel : std_logic := '0';
    signal sel_cnt    : integer range 0 to 60 := 0;
    signal sel_ok_i   : std_logic := '0';

    -- keys / time
    signal pc_s1, pc_s2, pc_last : std_logic_vector(7 downto 0) := (others => '0');
    signal stab    : unsigned(2 downto 0) := (others => '0');
    signal key_tog : std_logic := '0';
    type kq_t is array(0 to 15) of unsigned(6 downto 0);
    signal kq      : kq_t;
    signal kq_w, kq_r : unsigned(3 downto 0) := (others => '0');
    signal kq_n    : integer range 0 to 16 := 0;
    signal k_hold  : integer range 0 to 3 := 0;
    signal ms_cnt  : integer range 0 to MS_CYCLES - 1 := 0;
    signal ms_i    : std_logic := '0';

    -- writer
    signal flagb_r : std_logic := '0';
    signal wr_req, wr_ack, fl_req, fl_ack : std_logic := '0';
    signal wr_byte, fd_r : std_logic_vector(7 downto 0) := (others => '0');
    signal slwr_r, pktend_r : std_logic := '1';
    signal wgap    : unsigned(1 downto 0) := "11";
    signal pkt_cnt : unsigned(8 downto 0) := (others => '0');
    signal synced, in_frame : std_logic := '0';

    -- emitter
    type es_t is (E_IDLE, E_SEG, E_NUM, E_NUM_T, E_NUM_E, E_CHR, E_CHR_W, E_FLUSH);
    signal es : es_t := E_IDLE;
    signal em_ptr, em_end : integer range 0 to 2**ROM_AW := 0;
    signal nv     : unsigned(9 downto 0) := (others => '0');
    signal nh, nt : unsigned(3 downto 0) := (others => '0');
    signal n_i    : integer range 0 to 3 := 0;
    signal ch     : std_logic_vector(7 downto 0) := (others => '0');
    signal in_num : std_logic := '0';
begin
    ------------------------------------------------------------------ pins
    fd       <= fd_r     when CS = '1' else (others => 'Z');
    SLWR     <= slwr_r   when CS = '1' else 'Z';
    PKTEND   <= pktend_r when CS = '1' else 'Z';
    SLOE     <= '1'      when CS = '1' else 'Z';
    SLRD     <= '1'      when CS = '1' else 'Z';
    FIFOADR0 <= '0'      when CS = '1' else 'Z';
    FIFOADR1 <= '0'      when CS = '1' else 'Z';

    rst       <= rst_i;
    rnd       <= rnd_i;
    sel_ok    <= sel_ok_i;
    ms_tick   <= ms_i;
    rom_addr  <= em_ptr when em_ptr < 2**ROM_AW else 0;

    ------------------------------------------------------------------ reset, random, selection, keys, time
    process(IFCLK)
        variable x32 : unsigned(31 downto 0);
        variable push, pop : boolean;
    begin
        if rising_edge(IFCLK) then
            rst_s1 <= RESET;
            rst_i  <= rst_s1;
            x32 := rnd_i;
            x32 := x32 xor shift_left(x32, 13);
            x32 := x32 xor shift_right(x32, 17);
            x32 := x32 xor shift_left(x32, 5);
            rnd_i <= x32;

            -- millisecond tick
            ms_i <= '0';
            if ms_cnt = MS_CYCLES - 1 then
                ms_cnt <= 0;
                ms_i   <= '1';
            else
                ms_cnt <= ms_cnt + 1;
            end if;

            -- selection: sel_ok 60 ms after CS went high
            cs_s1  <= CS;
            sel    <= cs_s1;
            redraw <= '0';
            if sel = '0' then
                sel_cnt  <= 0;
                sel_ok_i <= '0';
            elsif sel_ok_i = '0' and ms_i = '1' then
                if sel_cnt = 60 then
                    sel_ok_i <= '1';
                    redraw   <= '1';
                else
                    sel_cnt <= sel_cnt + 1;
                end if;
            end if;

            -- key port: one event per stable change of the toggle bit -> FIFO
            key_valid <= '0';
            pc_s1 <= pc;
            pc_s2 <= pc_s1;
            push := false;
            if pc_s2 /= pc_last then
                pc_last <= pc_s2;
                stab    <= (others => '0');
            elsif stab /= 7 then
                stab <= stab + 1;
                if stab = 3 and pc_last(7) /= key_tog then
                    key_tog <= pc_last(7);
                    if sel_ok_i = '1' and kq_n /= 16 then push := true; end if;
                end if;
            end if;
            -- FIFO -> game, one key at a time; k_hold gives the game time to drop key_rdy
            pop := false;
            if k_hold /= 0 then
                k_hold <= k_hold - 1;
            elsif kq_n /= 0 and key_rdy = '1' then
                pop := true;
                key_valid <= '1';
                key_code  <= kq(to_integer(kq_r));
                kq_r   <= kq_r + 1;
                k_hold <= 3;
            end if;
            if push then
                kq(to_integer(kq_w)) <= unsigned(pc_last(6 downto 0));
                kq_w <= kq_w + 1;
            end if;
            if push and not pop then kq_n <= kq_n + 1;
            elsif pop and not push then kq_n <= kq_n - 1;
            end if;
            if sel_ok_i = '0' then                      -- not ours (any more): forget queued keys
                kq_n <= 0;
                kq_r <= kq_w;
            end if;

            if rst_i = '1' then
                sel_cnt  <= 0;
                sel_ok_i <= '0';
                key_tog  <= '0';
                kq_n     <= 0;
                kq_r     <= kq_w;
                k_hold   <= 0;
            end if;
        end if;
    end process;

    ------------------------------------------------------------------ writer
    process(IFCLK)
    begin
        if rising_edge(IFCLK) then
            flagb_r  <= FLAGB;
            slwr_r   <= '1';
            pktend_r <= '1';
            wr_ack   <= '0';
            fl_ack   <= '0';
            if synced = '0' then                          -- discard, never stall
                pkt_cnt <= (others => '0');
                wgap    <= "11";
                if wr_ack = '0' and fl_ack = '0' then
                    if wr_req = '1' then wr_ack <= '1';
                    elsif fl_req = '1' then fl_ack <= '1';
                    end if;
                end if;
            elsif wgap /= 0 then
                wgap <= wgap - 1;
            elsif wr_req = '1' then
                if flagb_r = '1' then                     -- FIFO not full
                    fd_r    <= wr_byte;
                    slwr_r  <= '0';
                    wr_ack  <= '1';
                    wgap    <= "11";
                    pkt_cnt <= pkt_cnt + 1;               -- wraps at 512 like AUTOIN
                end if;
            elsif fl_req = '1' then
                if pkt_cnt /= 0 then
                    pktend_r <= '0';                      -- commit the short packet
                    pkt_cnt  <= (others => '0');
                end if;
                fl_ack <= '1';
                wgap   <= "11";
            end if;
            if rst_i = '1' then
                wgap    <= "11";
                pkt_cnt <= (others => '0');
            end if;
        end if;
    end process;

    ------------------------------------------------------------------ emitter
    -- wr_req/fl_req are held until the matching ack; the next request is only raised after the
    -- ack was seen, and the ack is a one-cycle pulse, so each byte is written exactly once.
    process(IFCLK)
    begin
        if rising_edge(IFCLK) then
            e_done <= '0';
            if sel = '0' or sel_ok_i = '0' then
                synced <= '0';
            end if;
            case es is
                when E_IDLE =>
                    if e_go = '1' then
                        if e_kind /= K_FLUSH and in_frame = '0' then      -- first job of a frame
                            in_frame <= '1';
                            if sel_ok_i = '1' and sel = '1' then synced <= '1'; end if;
                        end if;
                        case e_kind is
                            when K_SEG =>
                                em_ptr <= e_addr;
                                em_end <= e_addr + e_len;
                                es <= E_SEG;
                            when K_CHR =>
                                ch <= std_logic_vector(e_val(7 downto 0));
                                in_num <= '0';
                                es <= E_CHR;
                            when K_NUM =>
                                nv <= e_val; nh <= (others => '0'); nt <= (others => '0');
                                es <= E_NUM;
                            when others =>
                                fl_req <= '1';
                                es <= E_FLUSH;
                        end case;
                    end if;

                when E_SEG =>                                 -- send ROM(em_ptr .. em_end-1)
                    if wr_req = '0' then
                        if em_ptr = em_end then
                            e_done <= '1';
                            es <= E_IDLE;
                        else
                            wr_byte <= rom_data;
                            wr_req  <= '1';
                            em_ptr  <= em_ptr + 1;
                        end if;
                    elsif wr_ack = '1' then
                        wr_req <= '0';
                    end if;

                when E_NUM =>                                 -- decimal digits by subtraction
                    if nv >= 100 then nv <= nv - 100; nh <= nh + 1;
                    else es <= E_NUM_T;
                    end if;
                when E_NUM_T =>
                    if nv >= 10 then nv <= nv - 10; nt <= nt + 1;
                    else n_i <= 0; in_num <= '1'; es <= E_NUM_E;
                    end if;
                when E_NUM_E =>
                    case n_i is
                        when 0 =>
                            n_i <= 1;
                            if nh /= 0 then ch <= "0011" & std_logic_vector(nh); es <= E_CHR; end if;
                        when 1 =>
                            n_i <= 2;
                            if nh /= 0 or nt /= 0 then ch <= "0011" & std_logic_vector(nt); es <= E_CHR; end if;
                        when 2 =>
                            n_i <= 3;
                            ch <= "0011" & std_logic_vector(nv(3 downto 0)); es <= E_CHR;
                        when others =>
                            e_done <= '1';
                            es <= E_IDLE;
                    end case;

                when E_CHR =>
                    wr_byte <= ch;
                    wr_req  <= '1';
                    es <= E_CHR_W;
                when E_CHR_W =>
                    if wr_ack = '1' then
                        wr_req <= '0';
                        if in_num = '1' then
                            es <= E_NUM_E;
                        else
                            e_done <= '1';
                            es <= E_IDLE;
                        end if;
                    end if;

                when E_FLUSH =>
                    if fl_ack = '1' then
                        fl_req   <= '0';
                        in_frame <= '0';
                        e_done   <= '1';
                        es <= E_IDLE;
                    end if;
            end case;

            if rst_i = '1' then
                es       <= E_IDLE;
                wr_req   <= '0';
                fl_req   <= '0';
                in_frame <= '0';
                synced   <= '0';
            end if;
        end if;
    end process;
end rtl;
