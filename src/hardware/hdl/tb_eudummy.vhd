-------------------------------------------------------------------------------
-- File Downloaded from http://www.nandland.com
-------------------------------------------------------------------------------
 
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
 
use IEEE.math_real."ceil";
use IEEE.math_real."log2";
 
entity tb_eudummy is
end tb_eudummy;
 
architecture behave of tb_eudummy is
    component eudummy is
        port (
      
              rst, fastclk, slowclk, we : in std_logic;
              wdata : in std_logic_vector(31 downto 0);
              execution_done : out std_logic
          );
      end component eudummy;
 
  signal rst : std_logic := '1';
  signal fastclk, slowclk, we : std_logic := '0';
  signal wdata : std_logic_vector(31 downto 0) := (others => '0');
   
begin
 
    fastclk <= not fastclk after 5 ns;
    slowclk <= not slowclk after 50 ns;

  i_eudummy : eudummy
    port map (
      fastclk => fastclk,
      slowclk => slowclk,
      rst => rst,
      we => we,
      wdata => wdata
      );
 
 

 
  
    sim: process
    begin
        wait for 50 ns;
        rst <= '0';
        wait for 40 ns;
        we <= '1';
        wait for 10 ns;
        we <= '0';
        wait for 70 ns;
        wdata <= X"00AA00AA";
        we <= '1';
        wait for 10 ns;
        we <= '0';
        wait;
    end process;

   
   
end behave;