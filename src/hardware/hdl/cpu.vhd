library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use IEEE.std_logic_unsigned.all;
use IEEE.math_real."ceil";
use IEEE.math_real."log2";
use ieee.std_logic_textio.all; -- for reporting

library work;
use work.mylibrary.all;

entity cpu is
  Port (
    rst, clk, slow_clk : in std_logic;

    -- Instruction memory bus
    inst_width : out std_logic_vector(1 downto 0); -- "00" -> 1 byte, "01" -> 2 bytes, "10" -> 4 bytes, "11" -> invalid / 8 bytes for RV64
    inst_addr : out std_logic_vector(31 downto 0);
    inst_rdata : in std_logic_vector(31 downto 0);
    inst_re : out std_logic;
    inst_rdy : in std_logic;

    -- Data memory bus
    data_width : out std_logic_vector(1 downto 0); -- "00" -> 1 byte, "01" -> 2 bytes, "10" -> 4 bytes, "11" -> invalid / 8 bytes for RV64
    data_addr, data_wdata : out std_logic_vector(31 downto 0);
    data_rdata : in std_logic_vector(31 downto 0);
    data_re, data_we : out std_logic;
    data_rdy, data_wack : in std_logic;

    err : out std_logic
  );
end cpu;

architecture behavioural of cpu is

    constant bad_instr_result : std_logic_vector(31 downto 0) := X"DEADBEEF";

    -- DISPATCHER



    signal state, n_state : state_t;
    signal rs1, rs2, rd : integer range 0 to REG_COUNT-1;
    signal n_pc_sel : pc_sel_t := PC_ENTRY_POINT;


    -- constant opcodes_eu := 
    -- EU
    signal eu_busy: std_logic_vector(NUM_CORES downto 0);
    signal eu_we, eu_we_r : std_logic_vector(NUM_CORES downto 0);
    constant opcodes_supported: opcodes_supported_t(NUM_CORES downto 0) := (
        NUM_CORES => (
            indexToArray(to_integer(unsigned(I_TYPE_LOAD)), 127) or indexToArray(to_integer(unsigned(S_TYPE)),127)
            -- to_integer(unsigned(I_TYPE_LOAD)) => '1', to_integer(unsigned(S_TYPE)) => '1' --,
            -- others => '0'
            ),
        NUM_CORES-1 downto 0 => (
            indexToArray(to_integer(unsigned(R_TYPE)),127) or
            indexToArray(to_integer(unsigned(I_TYPE)),127) or
            indexToArray(to_integer(unsigned(U_TYPE_LUI)),127) or
            indexToArray(to_integer(unsigned(U_TYPE_AUIPC)),127) or
            indexToArray(to_integer(unsigned(J_TYPE_JAL)),127) or
            indexToArray(to_integer(unsigned(J_TYPE_JALR)),127) --,
            --others => '0'
        ));
        
    signal pc, n_pc : std_logic_vector(31 downto 0);

    signal eu_result, eu_reg_rs1_fast, eu_reg_rs1_slow, eu_reg_rs2_fast, eu_reg_rs2_slow, eu_pc_fast, eu_pc_slow, eu_instruction_fast, eu_instruction_slow : word_t(NUM_CORES-1 downto 0);
    signal cti_fast, cti_slow, cto_slow, ctwb_slow, ctwb_fast, eu_instruction_valid_fast, eu_instruction_valid_slow : std_logic_vector(NUM_CORES-1 downto 0);
    signal eu_rd_fast, eu_rd_slow : rat_idx_t(NUM_CORES-1 downto 0);


    -- RAT
    signal rat_index, rat_index_r : std_logic_vector(integer(ceil(log2(real(NUM_REGS-1))))-1 downto 0) := (others => '0');
    signal update_rat, rat_index_fifo_initialized : std_logic;
    

    -- WB FIFO

    signal wb_state, n_wb_state : integer range 0 to 31 := NUM_CORES+2; --6;


    signal eu_wb_addr: rat_idx_t(NUM_CORES downto 0) := (others => (others => '0'));

    signal mmu_wb_data : std_logic_vector(31 downto 0);

    signal eu_wb_fifo_we, eu_wb_fifo_we_r : std_logic_vector(NUM_CORES-1 downto 0);
    signal eu_wb_fifo_din, eu_wb_fifo_din_r, eu_wb_fifo_dout : wb_fifo_data_t(NUM_CORES-1 downto 0);
    signal mmu_wb_fifo_dout : std_logic_vector(38 downto 0);
    signal mmu_wb_fifo_empty, mmu_wb_fifo_empty_r, mmu_wb_fifo_re, mmu_wb_fifo_full : std_logic;


    signal registerfile_wb_waddr: std_logic_vector(integer(ceil(log2(real(NUM_REGS-1))))-1 downto 0);
    signal registerfile_wb_we : std_logic;
    signal registerfile_wb_wdata : std_logic_vector(31 downto 0);
    signal set_eu_wb_fifo_empty_r, eu_wb_fifo_rst : std_logic;
    signal eu_wb_fifo_empty, eu_wb_fifo_re, eu_wb_fifo_full : std_logic_vector(NUM_CORES-1 downto 0);
    signal eu_wb_fifo_empty_r : std_logic_vector(NUM_CORES-1 downto 0);

    -- -- Debug
    signal needs_rs1, needs_rs2, do_writeback : std_logic;

    -- MMU
    signal mmu_initialized, mmu_full, mmu_empty : std_logic;

    signal mmu_wb_wdata : std_logic_vector(31 downto 0);
    signal mmu_wb_addr : std_logic_vector(6 downto 0);


    signal mmu_wb_fifo_din : std_logic_vector(38 downto 0);
    signal mmu_state, n_mmu_state : mmu_state_t;
    signal mmu_fifo_re, mmu_fifo_empty, mmu_fifo_full, mmu_fifo_we, mmu_wb_we : std_logic;
    signal mmu_fifo_wdata, mmu_fifo_rdata : std_logic_vector(134 downto 0);
    signal i_data_wdata : std_logic_vector(31 downto 0);


    signal mmu_instruction, mmu_pc, imm_mmu : std_logic_vector(31 downto 0);
    signal mmu_opcode : std_logic_vector(6 downto 0);
    signal mmu_funct3 : std_logic_vector(2 downto 0);


    -- disorganized
    signal eu_wb_data: word_t(NUM_CORES-1 downto 0) := (others => (others => '0'));
    signal opcode : std_logic_vector(6 downto 0);
    signal instruction, reg_rs1, reg_rs1_r, reg_rs2, reg_rs2_r : std_logic_vector(31 downto 0);
    signal rs1_lock_status, rs2_lock_status : std_logic;
    signal funct3 : std_logic_vector(2 downto 0);
    signal awaiting_writeback : std_logic;
    signal selected : std_logic_vector(127 downto 0) := (others => '0');
    signal i_inst_addr: std_logic_vector(31 downto 0);
    signal fifos_initialized : std_logic;
    signal update_pc : std_logic;

    signal pc_r, inst_rdata_r : std_logic_vector(31 downto 0);


    signal i_data_addr : std_logic_vector(31 downto 0);

    signal clk_reset_done, slow_clk_reset_done : std_logic;

    
COMPONENT registerfile is
    Port (
      rst, clk : in std_logic;
  
      -- Dispatcher side
      rs1_addr : in integer range 0 to REG_COUNT-1;
      rs1_dout : out std_logic_vector(31 downto 0);
      rs1_lock_status : out std_logic;
  
      rs2_addr : in integer range 0 to REG_COUNT-1;
      rs2_dout : out std_logic_vector(31 downto 0);
      rs2_lock_status : out std_logic;
  
      rd_addr : in integer range 0 to REG_COUNT-1;
      rd_vaddr : out std_logic_vector(integer(ceil(log2(real(NUM_REGS-1))))-1 downto 0);
      rd_update : in std_logic;
  
      awaiting_writeback : out std_logic;
  
      -- Writeback side
      wb_addr : in integer range 0 to NUM_REGS-1;
      wb_din : in std_logic_vector(31 downto 0);
      wb_we : in std_logic;

      rat_index_fifo_initialized : out std_logic
  
    );
    END COMPONENT;

    COMPONENT pccalc is
        Port (
            instruction, pc, reg_rs1, reg_rs2 : in std_logic_vector(31 downto 0);
            n_pc : out std_logic_vector(31 downto 0)
        );
      END COMPONENT;


      COMPONENT mmu is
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
      END COMPONENT;

begin

    -- process(n_pc_sel, reg_rs1, pc, inst_rdata) --, register_allocation_table, registers)
    -- begin
    --     case n_pc_sel is
    --         when PC_ENTRY_POINT =>
    --             n_pc <= entry_point;
    --         when PC_PLUS_FOUR =>
    --             n_pc <= pc + X"00000004";
    --         when PC_PLUS_IMM =>
    --             n_pc <= pc + decode_imm(inst_rdata);
    --         when RS1_PLUS_IMM =>
    --             n_pc <= (reg_rs1 + decode_imm(inst_rdata)) and X"FFFFFFFE";
    --         when others => --PC_PLUS_ZERO =>
    --             n_pc <= pc;
    --     end case;
    -- end process;

    i_data_addr <=  mmu_fifo_rdata(31 downto 0) + decode_imm(mmu_instruction);

    i_ila_0 : ila_0
    PORT MAP (
        clk => clk,
    
    
    
        probe0 => i_inst_addr, 
        probe1 => pc, 
        probe2 => n_pc, 
        probe3 => inst_rdata, 
        probe4 => inst_rdata_r, 
        probe5 => (others => rs1_lock_status), 
        probe6 => (others => rs2_lock_status), 
        probe7 => eu_we, 
        probe8 => i_data_addr, 
        probe9 => data_rdata, 
        probe10 => i_data_wdata, 
        probe11 => (others => data_wack),
        probe12 => (others => data_rdy)
    );

    i_pccalc: pccalc
    PORT MAP (
        instruction => inst_rdata_r, 
        pc => pc, 
        reg_rs1 => reg_rs1, 
        reg_rs2 => reg_rs2,
        n_pc => n_pc
    );
    
    i_registerfile: registerfile
    PORT MAP (
      rst => rst, clk => clk,
  
      -- Dispatcher side
      rs1_addr => rs1,
      rs1_dout => reg_rs1,
      rs1_lock_status => rs1_lock_status,
  
      rs2_addr => rs2,
      rs2_dout => reg_rs2,
      rs2_lock_status => rs2_lock_status,
  
      rd_addr => rd,
      rd_vaddr => rat_index,
      rd_update => update_rat,
  
      awaiting_writeback => awaiting_writeback,
  
      -- Writeback side
      wb_addr => to_integer(unsigned(registerfile_wb_waddr)),
      wb_din => registerfile_wb_wdata,
      wb_we => registerfile_wb_we,

      rat_index_fifo_initialized => rat_index_fifo_initialized
  
    );


    needs_rs1 <= requires_rs1(inst_rdata_r);
    needs_rs2 <= requires_rs2(inst_rdata_r);
    do_writeback <= requires_writeback(inst_rdata_r);

    inst_addr <= i_inst_addr;

    i_data_wdata <= mmu_fifo_rdata(63 downto 32);
    
    rs2 <= to_integer(unsigned(inst_rdata_r(24 downto 20)));
    rs1 <= to_integer(unsigned(inst_rdata_r(19 downto 15)));
    rd <= to_integer(unsigned(inst_rdata_r(11 downto 7)));
    opcode <= inst_rdata_r(6 downto 0);

    funct3 <= inst_rdata_r(14 downto 12);


    inst_width <= "10";




    fsm: process(mmu_initialized, eu_wb_fifo_full, rat_index_fifo_initialized, fifos_initialized, state, pc, inst_rdata_r, eu_busy, reg_rs1, reg_rs2, rs1_lock_status, rs2_lock_status, n_pc) --, locks, register_allocation_table, registers)
    -- variable n_pc_sel : pc_sel_t; --std_logic_vector(31 downto 0);
    begin
        n_state <= state;
        -- n_pc_sel <= PC_PLUS_ZERO;
        -- n_pc <= pc;
        inst_re <= '0';
        err <= '0';

        update_rat <= '0';
        i_inst_addr <= pc;

        eu_we <= (others => '0');
        update_pc <= '0';

        case state is
            when INIT =>
                -- n_pc_sel <= PC_ENTRY_POINT;
                -- n_pc <= entry_point;
                i_inst_addr <= entry_point;
                if (mmu_initialized = '1') and (rat_index_fifo_initialized = '1') and (is_all(eu_wb_fifo_full,'1') = false) and (fifos_initialized = '1') then
                    n_state <= EXECUTE;
                    -- update_pc <= '1';
                end if;
            when EXECUTE =>

                if (((requires_rs1(inst_rdata) = '1') and (rs1_lock_status = '0')) or (requires_rs1(inst_rdata) = '0'))
                and (((requires_rs2(inst_rdata) = '1') and (rs2_lock_status = '0')) or (requires_rs2(inst_rdata) = '0'))
                and (((requires_dispatch(inst_rdata) = '1') and is_all(get_eu_we(inst_rdata, rs1_lock_status, rs2_lock_status, eu_busy,opcodes_supported),'0') = false) or (requires_dispatch(inst_rdata) = '0'))

                then
                    -- n_pc_sel <= get_next_pc(inst_rdata_r, pc,reg_rs1,reg_rs2,rs1_lock_status,rs2_lock_status,eu_busy,opcodes_supported);
                    update_pc <= '1';
                    update_rat <= get_update_rat(inst_rdata_r,rs1_lock_status,rs2_lock_status,eu_busy,opcodes_supported);
                    eu_we <=  get_eu_we(inst_rdata_r,rs1_lock_status,rs2_lock_status,eu_busy,opcodes_supported);
                    i_inst_addr <= n_pc;
                    -- n_state <= FETCH_INSTRUCTION;
                end if;

            -- when EXTRA_CYCLE =>
            --     n_state <= FETCH_INSTRUCTION;


            -- when FETCH_INSTRUCTION =>
            --     i_inst_addr <= n_pc;
            --     update_pc <= '1';
            --     n_state <= EXECUTE;

            when PANIC =>
                err <= '1';
            when others =>
                n_state <= INIT;
        end case;
    end process;

    

    -- mmu_fifo_we <= eu_we_r(NUM_CORES);



    
process(eu_wb_fifo_empty, wb_state, eu_wb_fifo_empty_r, mmu_wb_fifo_dout, mmu_wb_fifo_empty, mmu_wb_fifo_empty_r, eu_wb_fifo_dout, eu_rd_slow, eu_wb_data, mmu_wb_wdata, mmu_wb_addr)
begin
    set_eu_wb_fifo_empty_r <= '0';
    registerfile_wb_we <= '0';
    registerfile_wb_wdata <= (others => '0');
    registerfile_wb_waddr <= (others => '0');
    eu_wb_fifo_rst <= '0';
    eu_wb_fifo_re <= (others => '0');
    mmu_wb_fifo_re <= '0';

    fifos_initialized <= '0';

    n_wb_state <= wb_state;

    case wb_state is
        -- when 6 to 30 =>
        when NUM_CORES+2 to NUM_CORES+26 =>
            eu_wb_fifo_rst <= '1';
            n_wb_state <= wb_state + 1;
        -- when 31 =>
        when NUM_CORES+27 =>
            -- n_wb_state <= 5;
            n_wb_state <= NUM_CORES+1;
        -- when 5 =>
        when NUM_CORES+1 =>
            fifos_initialized <= '1';
            set_eu_wb_fifo_empty_r <= '1';
            if is_all(mmu_wb_fifo_empty & eu_wb_fifo_empty(NUM_CORES-1 downto 0),'1') = false then
                n_wb_state <= 0;
                eu_wb_fifo_re(NUM_CORES-1 downto 0) <= not eu_wb_fifo_empty(NUM_CORES-1 downto 0);
                mmu_wb_fifo_re <= not mmu_wb_fifo_empty;
            end if;
        -- when 0 to 3 =>
        when 0 to NUM_CORES-1 =>
            fifos_initialized <= '1';
            registerfile_wb_we <= not eu_wb_fifo_empty_r(wb_state);
            registerfile_wb_wdata <= eu_wb_data(wb_state); --eu_wb_fifo_dout(wb_state)(31 downto 0);
            registerfile_wb_waddr <= eu_rd_slow(wb_state); --eu_wb_fifo_dout(wb_state)(38 downto 32);
            n_wb_state <= wb_state + 1;
        -- when 4 =>
        when NUM_CORES =>
            fifos_initialized <= '1';
            registerfile_wb_we <= not mmu_wb_fifo_empty_r;
            registerfile_wb_wdata <= mmu_wb_wdata; --mmu_wb_fifo_dout(31 downto 0);
            registerfile_wb_waddr <= mmu_wb_addr; --mmu_wb_fifo_dout(38 downto 32);
            n_wb_state <= wb_state + 1;
        -- when 4 =>
        --     fifos_initialized <= '1';
        --     n_wb_state <= wb_state + 1;
        when others =>
            -- n_wb_state <= 6;
            n_wb_state <= NUM_CORES+2;
    end case;
end process;



process(rst, clk)--, use_rd(instruction) = '1' then --update_rat)
begin
    if rising_edge(clk) then

        if rst = '1' then

            for i in 0 to NUM_CORES-1 loop
                eu_reg_rs1_fast(i) <= (others => '0');
                eu_reg_rs2_fast(i) <= (others => '0');
                eu_rd_fast(i) <= (others => '1');
                eu_pc_fast(i) <= (others => '0');
                eu_instruction_fast(i) <= (others => '0');
                eu_instruction_valid_fast(i) <= '0';
            end loop;
            ctwb_fast <= (others => '0');
            cti_fast <= (others => '0');
            pc_r <= entry_point;
            eu_we_r <= (others => '0');
            rat_index_r <= (others => '0');
            inst_rdata_r <= (others => '0');
            reg_rs2_r <= (others => '0');
            reg_rs1_r <= (others => '0');

            -- registers <= (others => (others => '0'));
            -- rat_index <= (others => '0');
            -- for i in 0 to REG_COUNT-1 loop
            --     register_allocation_table(i) <= std_logic_vector(to_unsigned(i, register_allocation_table(i)'length));
            --     -- register_allocation_table <= (others => (others => '0'));
            -- end loop;
            
            state <= INIT;
            instruction <= (others => '0');
            pc <= entry_point;
            -- rat_index_state <= X"20"; --(others => '0');
            -- locks <= (others => '0');
            eu_wb_fifo_empty_r <= (others => '1');
            mmu_wb_fifo_empty_r <= '1';
            wb_state <= NUM_CORES+2;
        else
        -- elsif rising_edge(clk) then

            for i in 0 to NUM_CORES-1 loop

                if eu_wb_fifo_re(i) = '1' then
                    ctwb_fast(i) <= ctwb_slow(i);
                end if;

                if eu_we_r(i) = '1' then
                    eu_reg_rs1_fast(i) <= reg_rs1_r;
                    eu_reg_rs2_fast(i) <= reg_rs2_r;
                    eu_rd_fast(i) <= rat_index_r;
                    eu_pc_fast(i) <= pc_r;
                    eu_instruction_fast(i) <= inst_rdata_r;
                    eu_instruction_valid_fast(i) <= requires_dispatch(inst_rdata_r);
                    if cti_fast(i) = cti_slow(i) then
                        cti_fast(i) <= not cti_fast(i);
                    end if;
                end if;
            end loop;

            pc_r <= pc;
            eu_we_r <= eu_we;
            rat_index_r <= rat_index;
            inst_rdata_r <= inst_rdata;
            reg_rs2_r <= reg_rs2;
            reg_rs1_r <= reg_rs1;        
            wb_state <= n_wb_state;
            -- rat_index_state <= n_rat_index_state;

            if update_pc = '1' then
                pc <= n_pc;
            end if;

            state <= n_state;


            if set_eu_wb_fifo_empty_r = '1' then
                eu_wb_fifo_empty_r <=  eu_wb_fifo_empty;
                mmu_wb_fifo_empty_r <= mmu_empty;
            end if;



        end if;
    end if;
end process;

process(rst,slow_clk) --clk)--,eu_clk)
begin
    
        if (rst = '1') then

            cti_slow <= (others => '0');
            cto_slow <= (others => '0');
            ctwb_slow <= (others => '0');


            eu_reg_rs1_slow <= (others => (others => '0'));
            eu_reg_rs2_slow <= (others => (others => '0'));
            eu_rd_slow <= (others => (others => '0'));
            eu_pc_slow <= (others => (others => '0'));
            eu_instruction_slow <= (others => (others => '0'));
            eu_instruction_valid_slow <= (others => '0');
            eu_wb_data <= (others => (others => '0'));
            eu_wb_fifo_we_r <= (others => '0');
            eu_wb_fifo_din_r <= (others => (others => '0'));
            mmu_wb_data <= (others => '0');
            mmu_state <= FETCH_FROM_FIFO;
        elsif rising_edge(slow_clk) then
            mmu_state <= n_mmu_state;
            eu_wb_fifo_we_r <= eu_wb_fifo_we;
            eu_wb_fifo_din_r <= eu_wb_fifo_din;

            cti_slow <= cti_fast;
            cto_slow <= cti_slow;
            ctwb_slow <= cto_slow;


            eu_reg_rs1_slow <= eu_reg_rs1_fast;
            eu_reg_rs2_slow <= eu_reg_rs2_fast;
            eu_rd_slow <= eu_rd_fast;
            eu_pc_slow <= eu_pc_fast;
            eu_instruction_slow <= eu_instruction_fast;
            eu_instruction_valid_slow <= eu_instruction_valid_fast;
            eu_wb_data <= eu_result;

            mmu_wb_data <= data_rdata;
            if(mmu_funct3(2) = '0') then
                case mmu_funct3(1 downto 0) is
                    when "00" =>
                        mmu_wb_data(31 downto 8) <= (others => data_rdata(7));
        
                    when "01" =>
                        mmu_wb_data(31 downto 16) <= (others => data_rdata(15));
        
                    when "11" =>
                        --decode_error <= '1';
        
                    when others =>
        
                end case;
            end if;


        end if;
end process;

process(mmu_full, cti_fast, cti_slow, cto_slow, ctwb_slow, eu_we_r, ctwb_fast) --, result_r) -- all but MMU
begin
    eu_busy(NUM_CORES) <= mmu_full;

    for i in 0 to NUM_CORES-1 loop

        eu_wb_fifo_empty(i) <= '1';
        if (ctwb_slow(i) /= ctwb_fast(i)) then
            eu_wb_fifo_empty(i) <= '0';
        end if;

        eu_wb_fifo_we(i) <= '0';
        if  (cto_slow(i) /= ctwb_slow(i)) then --and (eu_instruction_valid_slow(i) = '1') then
            eu_wb_fifo_we(i) <= '1';
        end if;

        eu_busy(i) <= '1';
        if is_all_equal(cti_fast(i) & cti_slow(i) & cto_slow(i) & ctwb_slow(i) & ctwb_fast(i)) and (eu_we_r(i) = '0') then
            eu_busy(i) <= '0';
        end if;
    end loop;
end process;

-- mmu_wb_fifo_din <= mmu_fifo_rdata(134 downto 128) & mmu_wb_data;
-- i_mmu_wb_fifo : wb_fifo
-- PORT MAP (
--     rst => rst,
--     wr_clk => slow_clk,
--     rd_clk => clk,
--     din => mmu_wb_fifo_din,
--     wr_en => mmu_wb_we,
--     rd_en => mmu_wb_fifo_re,
--     dout => mmu_wb_fifo_dout,
--     full => mmu_wb_fifo_full,
--     empty => mmu_wb_fifo_empty
--     );

-- -- gen_wb_fifo: for i in NUM_CORES-1 downto 0 generate
-- --     i_eu_wb_fifo : wb_fifo
-- --     PORT MAP (
-- --         rst => eu_wb_fifo_rst,
-- --         wr_clk => slow_clk,
-- --         rd_clk => clk,
-- --         din => eu_wb_fifo_din_r(i), --eu_wb_addr(i) & eu_wb_data(i),
-- --         wr_en => eu_wb_fifo_we_r(i),
-- --         rd_en => eu_wb_fifo_re(i),
-- --         dout => eu_wb_fifo_dout(i),
-- --         full => eu_wb_fifo_full(i),
-- --         empty => eu_wb_fifo_empty(i)
-- --         );
-- --     end generate gen_wb_fifo;

-- -- EU0 - MMU
-- mmu_fifo_wdata <= rat_index_r & pc_r & inst_rdata_r & reg_rs2_r & reg_rs1_r;

-- --eu_instruction_valid(0) <= '1';

--     i_fifo_mmu: fifo_generator_0
--     PORT MAP (
--     rst => eu_wb_fifo_rst,
--     wr_clk => clk,
--     rd_clk => slow_clk,
--     din => mmu_fifo_wdata,
--     wr_en => mmu_fifo_we,
--     rd_en => mmu_fifo_re,
--     dout => mmu_fifo_rdata,
--     full => mmu_fifo_full,
--     empty => mmu_fifo_empty --,
-- --        wr_rst_busy => ,
-- --        rd_rst_busy => 
--     );

-- mmu_pc <= mmu_fifo_rdata(127 downto 96);
-- mmu_instruction <= mmu_fifo_rdata(95 downto 64);
-- mmu_opcode <= mmu_instruction(6 downto 0);
-- data_wdata <= mmu_fifo_rdata(63 downto 32);
-- data_addr <= mmu_fifo_rdata(31 downto 0) + decode_imm(mmu_instruction);
-- data_width <= mmu_funct3(1 downto 0);
-- mmu_funct3 <= mmu_instruction(14 downto 12);

-- imm_mmu <= decode_imm(mmu_instruction);

-- async_eu0: process(mmu_state, mmu_fifo_empty, data_wack, data_rdy, mmu_opcode, fifos_initialized) --, addr_valid)
-- begin
--     n_mmu_state <= mmu_state;
--     mmu_fifo_re <= '0';
--     mmu_wb_we <= '0';
--     data_re <= '0';
--     data_we <= '0';
--     case mmu_state is
--         when MMU_INIT =>
--             if fifos_initialized = '1' then
--                 n_mmu_state <= FETCH_FROM_FIFO;
--             end if;
--         when FETCH_FROM_FIFO =>
--             if mmu_fifo_empty = '0' then
--                 mmu_fifo_re <= '1';
--                 n_mmu_state <= EXECUTE;
--             end if;
--         when EXECUTE =>
--             --if addr_valid = '0' then
--             --    n_mmu_state <= FETCH_FROM_FIFO;
--             if mmu_opcode = I_TYPE_LOAD then
--                 data_re <= '1';
--                 if data_rdy = '1' then
--                     n_mmu_state <= WRITEBACK;
--                 end if;
--             else
--                 data_we <= '1';
--                 if data_wack = '1' then
--                     n_mmu_state <= FETCH_FROM_FIFO;
--                 end if;
--             end if;
--         when WRITEBACK =>
--             data_re <= '1';
--             mmu_wb_we <= '1';
--             n_mmu_state <= FETCH_FROM_FIFO;
--         when others =>
--             n_mmu_state <= FETCH_FROM_FIFO;
--     end case;
-- end process;

-- eu_wb_addr(NUM_CORES) <= mmu_fifo_rdata(134 downto 128);


-- mmu_fifo_wdata <= rat_index_r & pc_r & inst_rdata_r & reg_rs2_r & reg_rs1_r;

i_mmu: mmu
    PORT MAP (
        rst => rst, clk => clk, slow_clk => slow_clk, we => eu_we_r(NUM_CORES), re => mmu_wb_fifo_re,
        rd => rat_index_r, instruction => inst_rdata_r, pc => pc_r, reg_rs1 => reg_rs1_r, reg_rs2 => reg_rs2_r,
  
        wb_wdata => mmu_wb_wdata,
        wb_addr => mmu_wb_addr,
        
        -- Data memory bus
        data_width => data_width,
        data_addr => data_addr, data_wdata => data_wdata,
        data_rdata => data_rdata,
        data_re => data_re, data_we => data_we,
        data_rdy => data_rdy, data_wack => data_wack,
  
        initialized => mmu_initialized, full => mmu_full, empty => mmu_wb_fifo_empty
    );


async_eu_alu: process(eu_instruction_slow, eu_reg_rs1_slow, eu_reg_rs2_slow, eu_wb_data, eu_wb_addr, eu_rd_slow, eu_pc_slow)
    variable funct7 : std_logic_vector(6 downto 0);
    variable funct3 : std_logic_vector(2 downto 0);
    variable rs1,rs2,rd : std_logic_vector(4 downto 0);
    variable opcode : std_logic_vector(6 downto 0);
    variable imm : std_logic_vector(31 downto 0);
begin
            

    for i in 0 to NUM_CORES-1 loop

        eu_wb_fifo_din(i) <=  eu_wb_addr(i) & eu_wb_data(i);


        funct7 := eu_instruction_slow(i)(31 downto 25);
        rs2 := eu_instruction_slow(i)(24 downto 20);
        rs1 := eu_instruction_slow(i)(19 downto 15);
        funct3 := eu_instruction_slow(i)(14 downto 12);
        rd := eu_instruction_slow(i)(11 downto 7);
        opcode := eu_instruction_slow(i)(6 downto 0);
        imm := decode_imm(eu_instruction_slow(i));

            eu_wb_addr(i) <= eu_rd_slow(i);

            case opcode is
                when R_TYPE =>
                --     eu_result(i) <= decode_r_type(funct3, funct7, eu_reg_rs1_slow(i), eu_reg_rs2_slow(i));
                case funct3 is
                    when "000" =>
                        case funct7 is
                            when "0000000" => -- ADD
                                eu_result(i) <= eu_reg_rs1_slow(i) + eu_reg_rs2_slow(i);
        
                            when "0100000" => -- SUB
                                eu_result(i) <= eu_reg_rs1_slow(i) - eu_reg_rs2_slow(i);
        
                            when others =>
                                eu_result(i) <= bad_instr_result; -- decode_error(to_integer(unsigned(R_TYPE))) <= '1';
                        end case;
        
                    when "001" => -- SLL
                        eu_result(i) <=  DoShift(eu_reg_rs1_slow(i), to_integer(unsigned(eu_reg_rs2_slow(i)(4 downto 0))), false, true);
                        
                    when "010" => -- SLT
                        if signed(eu_reg_rs1_slow(i)) < signed(eu_reg_rs2_slow(i)) then
                            eu_result(i) <= X"00000001";
                        else
                            eu_result(i) <= (others => '0');
                        end if;
        
                    when "011" => -- SLTU
                        if unsigned(eu_reg_rs1_slow(i)) < unsigned(eu_reg_rs2_slow(i)) then
                            eu_result(i) <= X"00000001";
                        else
                            eu_result(i) <= (others => '0');
                        end if;
        
                    when "100" => -- XOR
                        eu_result(i) <= eu_reg_rs1_slow(i) xor eu_reg_rs2_slow(i);
        
                    when "101" =>        
                        case funct7 is
                            when "0000000" => -- SRL        
                                eu_result(i) <=  DoShift(eu_reg_rs1_slow(i), to_integer(unsigned(eu_reg_rs2_slow(i)(4 downto 0))), false, false);
        
                            when "0100000" => -- SRA
                                eu_result(i) <=  DoShift(eu_reg_rs1_slow(i), to_integer(unsigned(eu_reg_rs2_slow(i)(4 downto 0))), true, false);
        
                            when others =>
                                eu_result(i) <= bad_instr_result; -- decode_error(to_integer(unsigned(R_TYPE))) <= '1';
                        end case;
        
                    when "110" => -- OR
                        eu_result(i) <= eu_reg_rs1_slow(i) or eu_reg_rs2_slow(i);
        
                    when "111" => -- AND
                        eu_result(i) <= eu_reg_rs1_slow(i) and eu_reg_rs2_slow(i);
                    when others =>
                        eu_result(i) <= bad_instr_result; -- decode_error(to_integer(unsigned(R_TYPE))) <= '1';
                end case;
                when I_TYPE =>
                    --eu_result(i) <= decode_i_type(funct3, funct7, eu_reg_rs1_slow(i), decode_imm(eu_instruction_slow(i)));
                    case funct3 is
                        when "000" => -- ADDI
                            eu_result(i) <= eu_reg_rs1_slow(i) + imm;
                
                        when "001" =>
                            case funct7 is
                                when "0000000" => -- SLLI
                                    eu_result(i) <=  DoShift(eu_reg_rs1_slow(i), to_integer(unsigned(imm(4 downto 0))), false, true);
                
                                when others =>
                                    eu_result(i) <= bad_instr_result; -- decode_error(to_integer(unsigned(I_TYPE))) <= '1';
                            end case;
                        when "010" => -- SLTI
                            if signed(eu_reg_rs1_slow(i)) < signed(imm) then
                                eu_result(i) <= X"00000001";
                            else
                                eu_result(i) <= (others => '0');
                            end if;
                
                        when "011" => -- SLTIU
                            if unsigned(eu_reg_rs1_slow(i)) < unsigned(imm) then
                                eu_result(i) <= X"00000001";
                            else
                                eu_result(i) <= (others => '0');
                            end if;
                
                        when "100" => -- XORI
                            eu_result(i) <= eu_reg_rs1_slow(i) xor imm;
                
                        when "101" =>
                            case funct7 is
                                when "0000000" => -- SRLI
                                    eu_result(i) <=  DoShift(eu_reg_rs1_slow(i), to_integer(unsigned(imm(4 downto 0))), false, false);
                
                                when "0100000" => -- SRAI
                                    eu_result(i) <=  DoShift(eu_reg_rs1_slow(i), to_integer(unsigned(imm(4 downto 0))), true, false);
                
                                when others =>
                                    eu_result(i) <= bad_instr_result; -- decode_error(to_integer(unsigned(I_TYPE))) <= '1';
                            end case;
                        when "110" => -- ORI
                            eu_result(i) <= eu_reg_rs1_slow(i) or imm;
                
                        when "111" => -- ANDI
                            eu_result(i) <= eu_reg_rs1_slow(i) and imm;
                
                        when others =>
                            eu_result(i) <= bad_instr_result; -- decode_error(to_integer(unsigned(I_TYPE))) <= '1';
                
                    end case;

                when U_TYPE_LUI =>
                    eu_result(i) <= decode_imm(eu_instruction_slow(i));
    
                when U_TYPE_AUIPC =>
                    eu_result(i) <= decode_imm(eu_instruction_slow(i)) + eu_pc_slow(i);
    
                when J_TYPE_JAL | J_TYPE_JALR =>
                    eu_result(i) <= eu_pc_slow(i) + X"00000004";
                when others =>
                    eu_result(i) <= bad_instr_result;
            end case;


            --eu_result(i) <= decode_alu_instruction (eu_instruction_slow(i), eu_reg_rs1_slow(i), eu_reg_rs2_slow(i), eu_pc_slow(i), opcodes_supported(i));
        -- end if;
    end loop;
end process;



end behavioural;