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


    -- DISPATCHER



    signal state, n_state : state_t;
    signal rs1, rs2, rd : integer range 0 to REG_COUNT-1;
    --signal n_pc_sel : pc_sel_t := PC_ENTRY_POINT;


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

    --signal eu_result, eu_reg_rs1_fast, eu_reg_rs1_slow, eu_reg_rs2_fast, eu_reg_rs2_slow, eu_pc_fast, eu_pc_slow, eu_instruction_fast, eu_instruction_slow : word_t(NUM_CORES-1 downto 0);
    --signal cti_fast, cti_slow, cto_slow, ctwb_slow, ctwb_fast, eu_instruction_valid_fast, eu_instruction_valid_slow : std_logic_vector(NUM_CORES-1 downto 0);
    --signal eu_rd_fast, eu_rd_slow : rat_idx_t(NUM_CORES-1 downto 0);


    -- RAT
    signal rat_index, rat_index_r : std_logic_vector(integer(ceil(log2(real(NUM_REGS-1))))-1 downto 0) := (others => '0');
    signal update_rat, rat_index_fifo_initialized : std_logic;
    

    -- WB FIFO

    signal wb_state, n_wb_state : integer range 0 to 31 := NUM_CORES+2; --6;


    signal eu_wb_addr: rat_idx_t(NUM_CORES-1 downto 0) := (others => (others => '0'));

    --signal mmu_wb_data : std_logic_vector(31 downto 0);

    --signal eu_wb_fifo_we, eu_wb_fifo_we_r : std_logic_vector(NUM_CORES-1 downto 0);
    --signal eu_wb_fifo_din, eu_wb_fifo_din_r : wb_fifo_data_t(NUM_CORES-1 downto 0);
    --signal mmu_wb_fifo_dout : std_logic_vector(38 downto 0);
    signal mmu_wb_fifo_empty, mmu_wb_fifo_empty_r, mmu_wb_fifo_re : std_logic;


    signal registerfile_wb_waddr: std_logic_vector(integer(ceil(log2(real(NUM_REGS-1))))-1 downto 0);
    signal registerfile_wb_we : std_logic;
    signal registerfile_wb_wdata : std_logic_vector(31 downto 0);
    signal set_eu_wb_fifo_empty_r, eu_wb_fifo_rst : std_logic;
    signal eu_wb_fifo_empty, eu_wb_fifo_re, eu_wb_fifo_full : std_logic_vector(NUM_CORES-1 downto 0);
    signal eu_wb_fifo_empty_r, alu_empty, alu_full: std_logic_vector(NUM_CORES-1 downto 0);

    -- -- Debug
    signal needs_rs1, needs_rs2, do_writeback : std_logic;

    -- MMU
    signal mmu_initialized, mmu_full, mmu_empty : std_logic;

    signal mmu_wb_wdata : std_logic_vector(31 downto 0);
    signal mmu_wb_addr : std_logic_vector(6 downto 0);


    --signal mmu_wb_fifo_din : std_logic_vector(38 downto 0);
    --signal mmu_state, n_mmu_state : mmu_state_t;
    --signal mmu_fifo_re, mmu_fifo_empty, mmu_fifo_full, mmu_fifo_we, mmu_wb_we : std_logic;
    --signal mmu_fifo_wdata, mmu_fifo_rdata : std_logic_vector(134 downto 0);
    signal i_data_wdata : std_logic_vector(31 downto 0);


    --signal mmu_instruction, mmu_pc, imm_mmu : std_logic_vector(31 downto 0);
    --signal mmu_opcode : std_logic_vector(6 downto 0);
    --signal mmu_funct3 : std_logic_vector(2 downto 0);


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

    --signal clk_reset_done, slow_clk_reset_done : std_logic;

    signal set_instruction, set_registers : std_logic;

    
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

      COMPONENT alu is
        Port (
            rst, clk, slow_clk, we, re: in std_logic;
            rd : in std_logic_vector(6 downto 0);
            instruction, pc, reg_rs1, reg_rs2 : in std_logic_vector(31 downto 0);
      
            wb_wdata : out std_logic_vector(31 downto 0);
            wb_addr : out std_logic_vector(6 downto 0);
      
            initialized, full, empty : out std_logic
        );
      END COMPONENT;

begin

    -- process(n_pc_sel, reg_rs1, pc, instruction) --, register_allocation_table, registers)
    -- begin
    --     case n_pc_sel is
    --         when PC_ENTRY_POINT =>
    --             n_pc <= entry_point;
    --         when PC_PLUS_FOUR =>
    --             n_pc <= pc + X"00000004";
    --         when PC_PLUS_IMM =>
    --             n_pc <= pc + decode_imm(instruction);
    --         when RS1_PLUS_IMM =>
    --             n_pc <= (reg_rs1 + decode_imm(instruction)) and X"FFFFFFFE";
    --         when others => --PC_PLUS_ZERO =>
    --             n_pc <= pc;
    --     end case;
    -- end process;


    i_ila_0 : ila_0
    PORT MAP (
        clk => clk,
    
    
    
        probe0 => i_inst_addr, 
        probe1 => pc, 
        probe2 => n_pc, 
        probe3 => instruction, 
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
        instruction => instruction, 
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


    needs_rs1 <= requires_rs1(instruction);
    needs_rs2 <= requires_rs2(instruction);
    do_writeback <= requires_writeback(instruction);

    inst_addr <= i_inst_addr;

    --i_data_wdata <= mmu_fifo_rdata(63 downto 32);
    
    rs2 <= to_integer(unsigned(instruction(24 downto 20)));
    rs1 <= to_integer(unsigned(instruction(19 downto 15)));
    rd <= to_integer(unsigned(instruction(11 downto 7)));
    opcode <= instruction(6 downto 0);

    funct3 <= instruction(14 downto 12);


    inst_width <= "10";




    fsm: process(mmu_initialized, eu_wb_fifo_full, rat_index_fifo_initialized, fifos_initialized, state, pc, instruction, eu_busy, rs1_lock_status, rs2_lock_status, n_pc) --, locks, register_allocation_table, registers)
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

        set_instruction <= '0';
        set_registers <= '0';

        case state is
            when INIT =>
                -- n_pc_sel <= PC_ENTRY_POINT;
                -- n_pc <= entry_point;
                i_inst_addr <= entry_point;
                if (mmu_initialized = '1') and (rat_index_fifo_initialized = '1') and (is_all(eu_wb_fifo_full,'1') = false) and (fifos_initialized = '1') then
                    n_state <= FETCH_INSTRUCTION;
                    -- update_pc <= '1';
                end if;

            when FETCH_INSTRUCTION =>
                set_instruction <= '1';
                n_state <= FETCH_REGS;
            when FETCH_REGS =>
                set_registers <= '1';
                if (((requires_rs1(instruction) = '1') and (rs1_lock_status = '0')) or (requires_rs1(instruction) = '0'))
                and (((requires_rs2(instruction) = '1') and (rs2_lock_status = '0')) or (requires_rs2(instruction) = '0'))
                then
                    n_state <= EXECUTE;
                end if;
            when EXECUTE =>


                --and
                
                if (((requires_dispatch(instruction) = '1') and is_all(get_eu_we(instruction, rs1_lock_status, rs2_lock_status, eu_busy,opcodes_supported),'0') = false) or (requires_dispatch(instruction) = '0'))

                then
                    -- n_pc_sel <= get_next_pc(instruction_r, pc,reg_rs1,reg_rs2,rs1_lock_status,rs2_lock_status,eu_busy,opcodes_supported);
                    update_pc <= '1';
                    update_rat <= get_update_rat(instruction,rs1_lock_status,rs2_lock_status,eu_busy,opcodes_supported);
                    eu_we <=  get_eu_we(instruction,rs1_lock_status,rs2_lock_status,eu_busy,opcodes_supported);
                    -- i_inst_addr <= n_pc;
                    n_state <= FETCH_INSTRUCTION;

                else
                    report "hello";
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


    
process(eu_wb_fifo_empty, wb_state, eu_wb_fifo_empty_r, mmu_wb_fifo_empty, mmu_wb_fifo_empty_r, eu_wb_data, mmu_wb_wdata, mmu_wb_addr, alu_empty)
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
                eu_wb_fifo_re(NUM_CORES-1 downto 0) <= not alu_empty(NUM_CORES-1 downto 0);
                mmu_wb_fifo_re <= not mmu_wb_fifo_empty;
            end if;
        -- when 0 to 3 =>
        when 0 to NUM_CORES-1 =>
            fifos_initialized <= '1';
            registerfile_wb_we <= not eu_wb_fifo_empty_r(wb_state);
            registerfile_wb_wdata <= eu_wb_data(wb_state); --eu_wb_fifo_dout(wb_state)(31 downto 0);
            registerfile_wb_waddr <= eu_wb_addr(wb_state); --eu_wb_fifo_dout(wb_state)(38 downto 32);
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
            pc_r <= entry_point;
            eu_we_r <= (others => '0');
            rat_index_r <= (others => '0');
            inst_rdata_r <= (others => '0');
            reg_rs2_r <= (others => '0');
            reg_rs1_r <= (others => '0');
            
            
            state <= INIT;
            instruction <= (others => '0');
            pc <= entry_point;
            
            eu_wb_fifo_empty_r <= (others => '1');
            mmu_wb_fifo_empty_r <= '1';
            wb_state <= NUM_CORES+2;
        else
        -- elsif rising_edge(clk) then


            pc_r <= pc;
            eu_we_r <= eu_we;
            inst_rdata_r <= inst_rdata;

            if set_registers = '1' then
                reg_rs2_r <= reg_rs2;
                reg_rs1_r <= reg_rs1;
                rat_index_r <= rat_index;
            end if;

            wb_state <= n_wb_state;
            -- rat_index_state <= n_rat_index_state;

            if update_pc = '1' then
                pc <= n_pc;
            end if;

            if set_instruction = '1' then
                instruction <= inst_rdata;
            end if;

            state <= n_state;


            if set_eu_wb_fifo_empty_r = '1' then
                eu_wb_fifo_empty_r <=  alu_empty;
                mmu_wb_fifo_empty_r <= mmu_empty;
            end if;

        end if;
    end if;
end process;


i_mmu: mmu
    PORT MAP (
        rst => rst, clk => clk, slow_clk => slow_clk, we => eu_we_r(NUM_CORES), re => mmu_wb_fifo_re,
        rd => rat_index_r, instruction => instruction, pc => pc_r, reg_rs1 => reg_rs1_r, reg_rs2 => reg_rs2_r,
  
        wb_wdata => mmu_wb_wdata,
        wb_addr => mmu_wb_addr,
        
        -- Data memory bus
        data_width => data_width,
        data_addr => i_data_addr, data_wdata => i_data_wdata,
        data_rdata => data_rdata,
        data_re => data_re, data_we => data_we,
        data_rdy => data_rdy, data_wack => data_wack,
  
        initialized => mmu_initialized, full => mmu_full, empty => mmu_wb_fifo_empty
    );

    data_addr <= i_data_addr;
    data_wdata <= i_data_wdata;

    gen_alu:
    for i in 0 to NUM_CORES-1 generate

        alu_i: alu PORT MAP (
            rst => rst, clk => clk, slow_clk => slow_clk, we => eu_we_r(i), re => eu_wb_fifo_re(i),
            rd => rat_index_r, instruction => instruction, pc => pc_r, reg_rs1 => reg_rs1_r, reg_rs2 => reg_rs2_r,
    
            wb_wdata => eu_wb_data(i),
            wb_addr => eu_wb_addr(i),
    
            full => alu_full(i), empty => alu_empty(i)
        );
    end generate;

    eu_busy(NUM_CORES) <= mmu_full or eu_we_r(NUM_CORES);
    eu_busy(NUM_CORES-1 downto 0) <= alu_full or eu_we_r(NUM_CORES-1 downto 0);

end behavioural;