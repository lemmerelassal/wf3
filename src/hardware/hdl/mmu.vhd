library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use IEEE.std_logic_unsigned.all;


use IEEE.math_real."ceil";
use IEEE.math_real."log2";

library work;
use work.mylibrary.all;

entity mmu is
  Port (
      rst, clk, slow_clk, we, re: in std_logic;
      rd : in std_logic_vector(6 downto 0);
      instruction, pc, reg_rs1, reg_rs2 : in std_logic_vector(31 downto 0);

      wb_wdata : out std_logic_vector(31 downto 0);
      wb_addr : out std_logic_vector(6 downto 0);
      
      -- Data memory bus
      data_width : out std_logic_vector(1 downto 0); -- "00" -> 1 byte, "01" -> 2 bytes, "10" -> 4 bytes, "11" -> invalid / 8 bytes for RV64
      data_addr, data_wdata : out std_logic_vector(31 downto 0);
      data_rdata : in std_logic_vector(31 downto 0);
      data_re, data_we : out std_logic;
      data_rdy, data_wack : in std_logic;

      initialized, full, empty : out std_logic
  );
end mmu;

architecture behavioural of mmu is
    
    signal fifo_rst, in_fifo_re, in_fifo_empty, wb_fifo_we, wb_fifo_full : std_logic;
    signal in_fifo_wdata, in_fifo_rdata : std_logic_vector(134 downto 0);

    signal state, n_state : integer range 0 to 15 := 0;

    signal wb_fifo_dout, wb_fifo_din : std_logic_vector(38 downto 0);
    signal i_instruction, i_pc, wb_data : std_logic_vector(31 downto 0);
    signal i_opcode : std_logic_vector(6 downto 0);
    signal i_funct3 : std_logic_vector(2 downto 0);


begin
    in_fifo_wdata <= rd & pc & instruction & reg_rs2 & reg_rs1;
    -- wb_addr <= in_fifo_rdata(134 downto 128);


    i_pc <= in_fifo_rdata(127 downto 96);
    i_instruction <= in_fifo_rdata(95 downto 64);
    i_opcode <= i_instruction(6 downto 0);
    i_funct3 <= i_instruction(14 downto 12);

    data_wdata <= in_fifo_rdata(63 downto 32);
    data_addr <= in_fifo_rdata(31 downto 0) + decode_imm(i_instruction);
    data_width <= i_funct3(1 downto 0);

    i_fifo_in: fifo_generator_0
    PORT MAP (
    rst => fifo_rst,
    wr_clk => clk,
    rd_clk => slow_clk,
    din => in_fifo_wdata,
    wr_en => we,
    rd_en => in_fifo_re,
    dout => in_fifo_rdata,
    full => full,
    empty => in_fifo_empty --,
--        wr_rst_busy => ,
--        rd_rst_busy => 
    );


    wb_fifo_din <= in_fifo_rdata(134 downto 128) & wb_data;
    i_wb_fifo : wb_fifo
    PORT MAP (
        rst => fifo_rst,
        wr_clk => slow_clk,
        rd_clk => clk,
        din => wb_fifo_din,
        wr_en => wb_fifo_we,
        rd_en => re,
        dout => wb_fifo_dout,
        full => wb_fifo_full,
        empty => empty
    );


    wb_wdata <= wb_fifo_dout(31 downto 0);
    wb_addr <= wb_fifo_dout(38 downto 32);

    process(rst,slow_clk)
    begin
        if rst = '1' then
            state <= 0;
        elsif rising_edge(slow_clk) then
            state <= n_state;
        end if;
    end process;


    process(rst,clk)
    begin
        if rst = '1' then
            wb_data <= (others => '0');
        elsif rising_edge(clk) then
            wb_data <= data_rdata;
            if(i_funct3(2) = '0') then
                case i_funct3(1 downto 0) is
                    when "00" =>
                        wb_data(31 downto 8) <= (others => data_rdata(7));
        
                    when "01" =>
                        wb_data(31 downto 16) <= (others => data_rdata(15));
        
                    when "11" =>
                        --decode_error <= '1';
        
                    when others =>
        
                end case;
            end if;
        end if;
    end process;

    process(state, in_fifo_empty, data_wack, data_rdy, i_opcode, wb_fifo_full) --, addr_valid)
    begin
        n_state <= state;
        in_fifo_re <= '0';
        wb_fifo_we <= '0';
        data_re <= '0';
        data_we <= '0';
        fifo_rst <= '0';
        initialized <= '1';
        case state is
            -- when 0 to 1 =>
            --     initialized <= '0';
            --     n_state <= state + 1;

            when 0 to 12 =>
                initialized <= '0';
                fifo_rst <= '1';
                n_state <= state + 1;

            when 13 => --FETCH_FROM_FIFO =>
                if in_fifo_empty = '0' then
                    in_fifo_re <= '1';
                    n_state <= 14; --EXECUTE;
                end if;
            when 14 => --EXECUTE =>
                --if addr_valid = '0' then
                --    n_state <= FETCH_FROM_FIFO;
                if i_opcode = I_TYPE_LOAD then
                    data_re <= '1';
                    if data_rdy = '1' then
                        n_state <= 15; --WRITEBACK;
                    end if;
                else
                    data_we <= '1';
                    if data_wack = '1' then
                        n_state <= 13; --FETCH_FROM_FIFO;
                    end if;
                end if;
            when 15 => -- WRITEBACK =>
                data_re <= '1';
                if wb_fifo_full = '0' then
                    wb_fifo_we <= '1';
                    n_state <= 13; --FETCH_FROM_FIFO;
                end if;
            when others =>
                n_state <= 13; --FETCH_FROM_FIFO;
        end case;
    end process;

end behavioural;