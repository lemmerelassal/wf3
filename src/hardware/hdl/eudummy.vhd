library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use IEEE.std_logic_unsigned.all;

use IEEE.math_real."ceil";
use IEEE.math_real."log2";
 
entity eudummy is
  port (
        rst, fastclk, slowclk, we : in std_logic;
        wdata : in std_logic_vector(31 downto 0);
        execution_done, wb_we : out std_logic;
        wb_wdata : out std_logic_vector(31 downto 0)
    );
end eudummy;
 
architecture behavioural of eudummy is
 
    signal somebit_fast, somebit_slow, somebit_slow_r : std_logic;
    signal result, result_r : std_logic_vector(31 downto 0);
begin
    process(rst,fastclk)
    begin
        if (rst = '1') then
            somebit_fast <= '0';
        elsif rising_edge(fastclk) then
            if we = '1' then
                if somebit_fast = somebit_slow then
                    somebit_fast <= not somebit_fast;
                end if;
            end if;
        end if;
    end process;

    process(rst,slowclk)
    begin
        if (rst = '1') then
            somebit_slow_r <= '0';
            somebit_slow <= '0';
            result_r <= (others => '0');
        elsif rising_edge(slowclk) then
            somebit_slow <= somebit_fast;
            somebit_slow_r <= somebit_slow;
            result_r <= result;
        end if;
    end process;

    result <= wdata xor X"AA55AA55";


    wb_we <= '1' when somebit_slow /= somebit_slow_r else '0';
    execution_done <= '1' when somebit_fast = somebit_slow else '0';
    wb_wdata <= result_r;
    
end behavioural;