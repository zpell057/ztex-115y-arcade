-- Shared helpers for the FPGA-rendered arcade (video4): building string ROMs at elaboration
-- time, ANSI/UTF-8 snippets, and the common screen header (tab bar + title box).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package vid_pkg is
    type byte_arr is array(natural range <>) of std_logic_vector(7 downto 0);
    type int_arr  is array(natural range <>) of integer;

    -- emitter job kinds
    constant K_SEG   : std_logic_vector(1 downto 0) := "00";   -- ROM bytes [addr, addr+len)
    constant K_CHR   : std_logic_vector(1 downto 0) := "01";   -- one byte
    constant K_NUM   : std_logic_vector(1 downto 0) := "10";   -- decimal number 0..999
    constant K_FLUSH : std_logic_vector(1 downto 0) := "11";   -- end of frame (PKTEND)

    constant ROM_AW : integer := 12;                            -- ROM address bits (4 KB max)

    constant CRLF : string := character'val(13) & character'val(10);
    constant SGR0 : string := ESC & "[0m";
    constant BOLD : string := ESC & "[1m";
    constant DIM  : string := ESC & "[2m";
    constant NL   : string := ESC & "[K" & CRLF;               -- clear rest of line, new line

    function u8(a, b, c : integer) return string;
    function fg(c : string) return string;                     -- 256-colour foreground
    function rep(s : string; n : natural) return string;
    function to_rom(s : string) return byte_arr;
    function starts(l : int_arr) return int_arr;
    function header(g : integer; title : string; col : string) return string;
    constant FOOTER : string := "  " & DIM & "Tab / F1-F4 switch game (each one runs on its own FPGA)   q quit"
                                & SGR0 & NL & ESC & "[J";
end vid_pkg;

package body vid_pkg is
    function u8(a, b, c : integer) return string is
    begin
        return character'val(a) & character'val(b) & character'val(c);
    end function;

    function fg(c : string) return string is
    begin
        return ESC & "[38;5;" & c & "m";
    end function;

    function rep(s : string; n : natural) return string is
        constant L : integer := s'length;
        variable ss : string(1 to L) := s;
        variable r  : string(1 to L * n);
    begin
        for i in 0 to n - 1 loop
            r(i * L + 1 to (i + 1) * L) := ss;
        end loop;
        return r;
    end function;

    function to_rom(s : string) return byte_arr is
        variable r : byte_arr(0 to s'length - 1);
        variable ss : string(1 to s'length) := s;
    begin
        for i in 0 to s'length - 1 loop
            r(i) := std_logic_vector(to_unsigned(character'pos(ss(i + 1)), 8));
        end loop;
        return r;
    end function;

    function starts(l : int_arr) return int_arr is
        variable r : int_arr(l'range);
        variable a : integer := 0;
    begin
        for i in l'range loop
            r(i) := a;
            a := a + l(i);
        end loop;
        return r;
    end function;

    -- one tab of the tab bar: the active one is drawn inverted in its colour
    function tab(i, g : integer; name, col : string) return string is
    begin
        if i = g then
            return ESC & "[1;7;38;5;" & col & "m " & name & " " & SGR0 & " ";
        else
            return DIM & " " & name & " " & SGR0 & " ";
        end if;
    end function;

    -- ESC[H, tab bar, blank line, title box. Titles must be plain ASCII (box width = length).
    function header(g : integer; title : string; col : string) return string is
        constant DH  : string := u8(226, 149, 144);   -- U+2550 double horizontal
        constant DV  : string := u8(226, 149, 145);   -- U+2551
        constant DTL : string := u8(226, 149, 148);   -- U+2554
        constant DTR : string := u8(226, 149, 151);   -- U+2557
        constant DBL : string := u8(226, 149, 154);   -- U+255A
        constant DBR : string := u8(226, 149, 157);   -- U+255D
    begin
        return ESC & "[H" & "  " & tab(0, g, "F1 Snake", "46") & tab(1, g, "F2 Lights Out", "220")
               & tab(2, g, "F3 Tic-Tac-Toe", "39") & tab(3, g, "F4 Mastermind", "201") & NL
               & NL
               & "  " & BOLD & fg(col) & DTL & rep(DH, title'length + 2) & DTR & NL
               & "  " & DV & " " & title & " " & DV & NL
               & "  " & DBL & rep(DH, title'length + 2) & DBR & SGR0 & NL
               & NL;
    end function;

end vid_pkg;
