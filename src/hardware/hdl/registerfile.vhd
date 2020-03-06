library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use IEEE.std_logic_unsigned.all;

entity registerFile is
  Port (
    rst, clk : in std_logic;

    awaiting_writeback : out std_logic;

    -- Dispatcher side
    rs1_addr : in std_logic_vector(6 downto 0);
    rs1_dout : out std_logic_vector(31 downto 0);
    rs1_lock_status : out std_logic;

    rs2_addr : in std_logic_vector(6 downto 0);
    rs2_dout : out std_logic_vector(31 downto 0);
    rs2_lock_status : out std_logic;

    rd_addr : in std_logic_vector(6 downto 0);
    rd_new_lock_value : in std_logic_vector(2 downto 0);
    rd_we : in std_logic;

    -- Writeback side
    wb1_addr : in std_logic_vector(6 downto 0);
    wb1_din : in std_logic_vector(31 downto 0);
    wb1_we : in std_logic;

    wb2_addr : in std_logic_vector(6 downto 0);
    wb2_din : in std_logic_vector(31 downto 0);
    wb2_we : in std_logic;

    wb3_addr : in std_logic_vector(6 downto 0);
    wb3_din : in std_logic_vector(31 downto 0);
    wb3_we : in std_logic;

    wb4_addr : in std_logic_vector(6 downto 0);
    wb4_din : in std_logic_vector(31 downto 0);
    wb4_we : in std_logic;

    wb5_addr : in std_logic_vector(6 downto 0);
    wb5_din : in std_logic_vector(31 downto 0);
    wb5_we : in std_logic;

    wb6_addr : in std_logic_vector(6 downto 0);
    wb6_din : in std_logic_vector(31 downto 0);
    wb6_we : in std_logic;

    wb7_addr : in std_logic_vector(6 downto 0);
    wb7_din : in std_logic_vector(31 downto 0);
    wb7_we : in std_logic

  );
end registerFile;

architecture behavioural of registerFile is

    constant NUM_REGS : integer := 128;

    -- Registers
    type registers_t is array (NUM_REGS-1 downto 0) of std_logic_vector(31 downto 0);
    signal registers : registers_t := (others => (others => '0'));

    type lock_t is array (natural range <>) of std_logic_vector(2 downto 0);
    signal locks : lock_t(NUM_REGS-1 downto 0) := (others => (others => '0'));

    --attribute syn_ramstyle : string;
--    attribute syn_ramstyle of registers : signal is "rw_check";


    --attribute noprune: boolean; attribute noprune of data_in_r: signal is true;


begin

    process(rst, clk)
    begin
        if rst = '1' then
            registers <= (others => (others => '0'));
            locks <= (others => (others => '0'));

            rs1_dout <= (others => '0');
            rs2_dout <= (others => '0');
            rs1_lock_status <= '0';
            rs2_lock_status <= '0';
            
        elsif rising_edge(clk) then

            rs1_dout <= (others => '0');
            rs2_dout <= (others => '0');
            awaiting_writeback <= '0';
            rs1_lock_status <= '0';
            rs2_lock_status <= '0';

            for i in 1 to NUM_REGS-1 loop
                if locks(i) /= "000" then
                    awaiting_writeback <= '1';
                end if;


                if (to_integer(unsigned(rs1_addr)) = i) then
                    rs1_dout <= registers(i);
                    if locks(i) /= "000" then
                        rs1_lock_status <= '1';
                    end if;
                end if;

                if (to_integer(unsigned(rs2_addr)) = i) then
                    rs2_dout <= registers(i);
                    if locks(i) /= "000" then
                        rs2_lock_status <= '1';
                    end if;
                end if;


                if (rd_we = '1') and (i = to_integer(unsigned(rd_addr))) and (locks(i) = "000") then
                    locks(i) <= rd_new_lock_value;
                end if;

                if (wb1_we = '1') and (i = to_integer(unsigned(wb1_addr))) and (locks(i) = "001")  then
                    locks(i) <= "000";
                    registers(i) <= wb1_din;
                end if;

                if (wb2_we = '1') and (i = to_integer(unsigned(wb2_addr))) and (locks(i) = "010")  then
                    locks(i) <= "000";
                    registers(i) <= wb2_din;
                end if;

                if (wb3_we = '1') and (i = to_integer(unsigned(wb3_addr))) and (locks(i) = "011")  then
                    locks(i) <= "000";
                    registers(i) <= wb3_din;
                end if;

                if (wb4_we = '1') and (i = to_integer(unsigned(wb4_addr))) and (locks(i) = "100")  then
                    locks(i) <= "000";
                    registers(i) <= wb4_din;
                end if;

                if (wb5_we = '1') and (i = to_integer(unsigned(wb5_addr))) and (locks(i) = "101")  then
                    locks(i) <= "000";
                    registers(i) <= wb5_din;
                end if;

                if (wb6_we = '1') and (i = to_integer(unsigned(wb6_addr))) and (locks(i) = "110")  then
                    locks(i) <= "000";
                    registers(i) <= wb6_din;
                end if;

                if (wb7_we = '1') and (i = to_integer(unsigned(wb7_addr))) and (locks(i) = "111")  then
                    locks(i) <= "000";
                    registers(i) <= wb7_din;
                end if;

            end loop;

        end if;
    end process;



end behavioural;