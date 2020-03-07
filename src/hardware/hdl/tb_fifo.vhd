-------------------------------------------------------------------------------
-- File Downloaded from http://www.nandland.com
-------------------------------------------------------------------------------
 
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
 
use IEEE.math_real."ceil";
use IEEE.math_real."log2";
 
entity tb_fifo is
end tb_fifo;
 
architecture behave of tb_fifo is
   component fifo is
    generic (
      FIFO_WIDTH : natural := 135;
      FIFO_DEPTH : integer := 16
      );
    port (
  
      rst,wclk,rclk : in std_logic;
   
      -- FIFO Write Interface
      we   : in  std_logic;
      wdata : in  std_logic_vector(FIFO_WIDTH-1 downto 0);
      full    : out std_logic;
      fill_size : out std_logic_vector( integer(ceil(log2(real(FIFO_DEPTH))))-1 downto 0);
   
      -- FIFO Read Interface
      re   : in  std_logic;
      rdata : out  std_logic_vector(FIFO_WIDTH-1 downto 0);
      empty    : out std_logic
      );
  end component fifo;
 
  signal rst : std_logic := '1';
  signal wclk, rclk, re, we, full, empty : std_logic := '0';
  signal wdata : std_logic_vector(134 downto 0);
   
begin
 
  i_fifo : fifo
    generic map (
      FIFO_WIDTH => 135,
      FIFO_DEPTH => 16
      )
    port map (
      rst => rst,
      wclk      => wclk,
      rclk    => rclk,
      wdata => wdata,
      we => we,
      re => re,
      full => full,
      empty => empty
      );
 
 
  rclk <= not rclk after 30 ns;
  wclk <= not wclk after 5 ns;

 
  
  write_to_fifo: process
  begin
    we <= '0';
    wdata <= (others => '0');
    wdata(31 downto 0) <= X"AA55BBFF";
    wait for 100 ns;
    rst <= '0';
    wait for 20 ns;

    while full = '0' loop
        we <= '1';
        wait for 10 ns;
        we <= '0';
        wait for 20 ns;
    end loop;
    wait;
end process;

    read_from_fifo: process
        begin
        re <= '0';
        wait for 180 ns;
        --wait until full = '1';
            
        for i in 0 to 20 loop -- empty = '0' loop
            
            re <= '1';
            wait for 60 ns;
            re <= '0';
            wait for 120 ns;

        end loop;
        wait;


  end process;
   
   
end behave;