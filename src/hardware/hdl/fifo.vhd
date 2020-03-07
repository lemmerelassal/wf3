library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use IEEE.std_logic_unsigned.all;

use IEEE.math_real."ceil";
use IEEE.math_real."log2";
 
entity fifo is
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
end fifo;
 
architecture behavioural of fifo is
 
  type t_FIFO_DATA is array (0 to FIFO_DEPTH-1) of std_logic_vector(FIFO_WIDTH-1 downto 0);
  signal r_FIFO_DATA : t_FIFO_DATA := (others => (others => '0'));
 
  signal windex, rindex : std_logic_vector(integer(ceil(log2(real(FIFO_DEPTH))))-1 downto 0);
  signal addoperand, zerooperand, oneoperand : std_logic_vector(integer(ceil(log2(real(FIFO_DEPTH))))-1 downto 0);

  signal i_fill_size : std_logic_vector( integer(ceil(log2(real(FIFO_DEPTH))))-1 downto 0);
  signal i_full, i_empty : std_logic;

  signal locks : std_logic_vector(FIFO_DEPTH-1 downto 0) := (others => '0');
  signal readcount, readcount_r,  writecount, writecount_r : std_logic_vector(7 downto 0);

begin

    
    full <= i_full;
    empty <= i_empty;
    fill_size <= i_fill_size;

    addoperand <= (others => '0');
    addoperand(0) <= '1';

    zerooperand <= (others => '0');

    oneoperand <= (others => '1');


    i_empty <= '1' when locks = zerooperand else '0';
    i_full <= '1' when locks = oneoperand else '0';

    process(rst,wclk)
    begin
        if rst = '1' then
            windex <= (others => '0');
        elsif rising_edge(wclk) then
            if  (locks(to_integer(unsigned(windex))) = '0') then
                if (we = '1') then
                    r_FIFO_DATA(to_integer(unsigned(windex))) <= wdata;
                    windex <= windex + addoperand;
                end if;
            end if;
        end if;
    end process;

    process(rst,rclk)
    begin
    if rst = '1' then
        rindex <= (others => '0');
        rdata <= (others => '0');
    elsif rising_edge(rclk) then

        if  (locks(to_integer(unsigned(rindex))) = '1') then
            if (re = '1') then
                rdata <= r_FIFO_DATA(to_integer(unsigned(rindex)));
                rindex <= rindex + addoperand;
            end if;
        end if;
        
    end if;
    end process;


    process(rst, re,we,rindex,windex)
    begin
        if rst = '1' then
            locks <= (others => '0');
        elsif we = '1' then
            locks(to_integer(unsigned(windex))) <= '1';
        elsif re = '1' then
            locks(to_integer(unsigned(rindex))) <= '0';
        end if;
    end process;


end behavioural;