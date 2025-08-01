library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use IEEE.std_logic_unsigned.all;


use IEEE.math_real."ceil";
use IEEE.math_real."log2";

library work;
use work.mylibrary.all;

entity registerfile is
  Port (
    rst, clk : in std_logic;

    instruction : in std_logic_vector(31 downto 0);

    -- Dispatcher side
    -- rs1_addr : in integer range 0 to REG_COUNT-1;
    rs1_dout : out std_logic_vector(31 downto 0);
    rs1_lock_status : out std_logic;

    -- rs2_addr : in integer range 0 to REG_COUNT-1;
    rs2_dout : out std_logic_vector(31 downto 0);
    rs2_lock_status : out std_logic;

    -- rd_addr : in integer range 0 to REG_COUNT-1;
    rd_vaddr : out std_logic_vector(integer(ceil(log2(real(NUM_REGS-1))))-1 downto 0);
    rd_update : in std_logic;

    awaiting_writeback : out std_logic;

    -- Writeback side
    wb_addr : in integer range 0 to NUM_REGS-1;
    wb_din : in std_logic_vector(31 downto 0);
    wb_we : in std_logic;

    rat_index_fifo_initialized : out std_logic

  );
end registerfile;

architecture behavioural of registerfile is

    COMPONENT rat_index_fifo
    PORT (
      clk : IN STD_LOGIC;
      rst : IN STD_LOGIC;
      din : IN STD_LOGIC_VECTOR(6 DOWNTO 0);
      wr_en : IN STD_LOGIC;
      rd_en : IN STD_LOGIC;
      dout : OUT STD_LOGIC_VECTOR(6 DOWNTO 0);
      full : OUT STD_LOGIC;
      empty : OUT STD_LOGIC
    );
  END COMPONENT;

    constant NUM_REGS : integer := 128;

    -- Registers
    type register_t is array (NUM_REGS-1 downto 0) of std_logic_vector(31 downto 0);
    signal registers : register_t := (others => (others => '0'));

    signal register_allocation_table : rat_idx_t(REG_COUNT-1 downto 0); -- 32 entries containing addresses to 128 registers
    signal rat_index, rat_index_r : std_logic_vector(integer(ceil(log2(real(NUM_REGS-1))))-1 downto 0) := (others => '0');
    signal locks : std_logic_vector(NUM_REGS-1 downto 0) := (others => '0'); --lock_t(NUM_REGS-1 downto 0) := (others => 0); -- unlocked by default
    signal rat_index_fifo_din, rat_index_fifo_dout : std_logic_vector(6 downto 0);
    signal rat_index_fifo_wr_en, rat_index_fifo_rd_en, rat_index_fifo_full, rat_index_fifo_empty: std_logic;
    signal rat_index_state, n_rat_index_state : std_logic_vector(7 downto 0) := (others => '0');

    signal rs1_addr, rs2_addr, rd_addr : integer range 0 to REG_COUNT-1;
begin

    rd_vaddr <= rat_index;

    rs2_addr <= to_integer(unsigned(instruction(24 downto 20)));
    rs1_addr <= to_integer(unsigned(instruction(19 downto 15)));
    rd_addr <= to_integer(unsigned(instruction(11 downto 7)));

    i_rat_index_fifo : rat_index_fifo
    PORT MAP (
      clk => clk,
      rst => rst,
      din => rat_index_fifo_din,
      wr_en => rat_index_fifo_wr_en,
      rd_en => rat_index_fifo_rd_en,
      dout => rat_index_fifo_dout,
      full => rat_index_fifo_full,
      empty => rat_index_fifo_empty
    );

    process(rst,clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                rat_index_state <= (others => '0'); -- X"20"; 
                registers <= (others => (others => '0'));
                rat_index <= (others => '0');
                register_allocation_table <= (others => (others => '0'));
                -- for i in 0 to REG_COUNT-1 loop
                --     register_allocation_table(i) <= std_logic_vector(to_unsigned(i, register_allocation_table(i)'length));
                --     -- register_allocation_table <= (others => (others => '0'));
                -- end loop;
                locks <= (others => '0');

            else --elsif rising_edge(clk) then
                rat_index_state <= n_rat_index_state;
                if rd_update = '1' then
                    register_allocation_table(rd_addr) <= rat_index;
                    rat_index <= rat_index_fifo_dout;
                end if;


                for i in 0 to NUM_REGS-1 loop

                    if (rd_update = '1') and (i = to_integer(unsigned(rat_index))) and (locks(i) = '0') then
                        locks(i) <= '1';
                    end if;

                    if (wb_we = '1') and (i = wb_addr) then
                        registers(i) <= wb_din;
                        locks(i) <= '0';
                    end if;

                end loop;

            end if;
        end if;
    end process;



    process(rd_addr, rs1_addr, rs2_addr, register_allocation_table, locks, rat_index_state, rd_update, register_allocation_table,rat_index_fifo_full)
    begin

        rs1_lock_status <= '0';
        rs2_lock_status <= '0';
        
        rs1_dout <= (others => '0');
        rs2_dout <= (others => '0');

        awaiting_writeback <= '0';

        n_rat_index_state <= rat_index_state;
        rat_index_fifo_initialized <= '0';
        rat_index_fifo_rd_en <= '0';
        rat_index_fifo_wr_en <= '0';
        rat_index_fifo_din <= (others => '0');

        case to_integer(unsigned(rat_index_state)) is
            when 0 to 127 =>
                rat_index_fifo_din <= rat_index_state(6 downto 0);

                if rat_index_fifo_full = '0' then
                    rat_index_fifo_wr_en <= '1';
                    n_rat_index_state <= rat_index_state + X"01";
                end if;
            when 128 =>
                rat_index_fifo_initialized <= '1';
                rat_index_fifo_rd_en <= '1';
                n_rat_index_state <= X"81";
            when others =>
                rat_index_fifo_din <= register_allocation_table(rd_addr);
                rat_index_fifo_initialized <= '1';
                rat_index_fifo_rd_en <= rd_update;
                if register_allocation_table(rd_addr) /= 0 then
                    rat_index_fifo_wr_en <= rd_update;
                end if;
        end case;

        for i in 0 to NUM_REGS-1 loop
            if locks(i) /= '0' then
                awaiting_writeback <= '1';
            end if;

            if (rs1_addr /= 0) and (register_allocation_table(rs1_addr) = i) then
                rs1_dout <= registers(i);
                rs1_lock_status <= locks(i);
            end if;

            if (rs2_addr /= 0) and (register_allocation_table(rs2_addr) = i) then
                rs2_dout <= registers(i);
                rs2_lock_status <= locks(i);
            end if;
        end loop;
    end process;

end behavioural;