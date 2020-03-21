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
    signal update_pc : std_logic;
    signal state, n_state : state_t;
    signal rs1, rs2, rd : integer range 0 to REG_COUNT-1;


    -- constant opcodes_eu := 
    -- EU
    signal eu_busy: std_logic_vector(NUM_CORES downto 0);
    signal eu_we : std_logic_vector(NUM_CORES downto 0);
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
    signal cti_fast, cti_slow, cto_slow, ctwb_slow, eu_instruction_valid_fast, eu_instruction_valid_slow : std_logic_vector(NUM_CORES-1 downto 0);
    signal eu_rd_fast, eu_rd_slow : rat_idx_t(NUM_CORES-1 downto 0);


    -- RAT
    signal register_allocation_table : rat_idx_t(REG_COUNT-1 downto 0); -- 32 entries containing addresses to 128 registers
    signal rat_index : std_logic_vector(integer(ceil(log2(real(NUM_REGS-1))))-1 downto 0) := (others => '0');
    signal update_rat : std_logic;
    signal locks : std_logic_vector(NUM_REGS-1 downto 0) := (others => '0'); --lock_t(NUM_REGS-1 downto 0) := (others => 0); -- unlocked by default
    signal registers : word_t(NUM_REGS-1 downto 0) := (others => (others => '0'));
    signal rat_index_fifo_din, rat_index_fifo_dout : std_logic_vector(6 downto 0);
    signal rat_index_fifo_wr_en, rat_index_fifo_rd_en, rat_index_fifo_full, rat_index_fifo_empty, rat_index_fifo_initialized : std_logic;
    signal rat_index_state, n_rat_index_state : std_logic_vector(7 downto 0) := (others => '0');


    -- WB FIFO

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
    signal translated_rs1, translated_rs2 : std_logic_vector(integer(ceil(log2(real(NUM_REGS-1))))-1 downto 0);

    signal registerfile_context : word_t(31 downto 0);


    -- MMU
    signal mmu_state, n_mmu_state : mmu_state_t;
    signal mmu_fifo_re, mmu_fifo_empty, mmu_fifo_full, mmu_fifo_we, mmu_wb_we : std_logic;
    signal mmu_fifo_wdata, mmu_fifo_rdata : std_logic_vector(134 downto 0);


    signal mmu_instruction, mmu_pc, imm_mmu : std_logic_vector(31 downto 0);
    signal mmu_opcode : std_logic_vector(6 downto 0);
    signal mmu_funct3 : std_logic_vector(2 downto 0);


    -- disorganized
    signal eu_wb_data: word_t(NUM_CORES downto 0) := (others => (others => '0'));
    signal opcode : std_logic_vector(6 downto 0);
    signal instruction, reg_rs1, reg_rs2 : std_logic_vector(31 downto 0);
    signal rs1_lock_status, rs2_lock_status : std_logic;
    signal funct3 : std_logic_vector(2 downto 0);
    signal set_instruction, awaiting_writeback : std_logic;
    signal selected : std_logic_vector(127 downto 0) := (others => '0');
    signal i_inst_addr: std_logic_vector(31 downto 0);

begin

    -- i_ila_0: ila_0 PORT MAP(
    --     clk => clk,
    --     probe0 => (others => '0'),
    --     probe1 => slow_clk,
    --     probe2 => inst_rdata, probe3 => pc, probe4 => n_pc,
    --     probe5 => (others => '0'), --eu_wb_fifo_we,
    --     probe6 => mmu_fifo_we, probe7 => mmu_fifo_re, probe8 => mmu_fifo_full, probe9 => update_rat,
    --     probe10 => (others => '0'),--data_addr,
    --     probe11 => rst, probe12 => eu_we(0), probe13 => data_rdy, probe14 => data_wack
    -- );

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


    unit_selector_valid <= get_unit_selector_valid(inst_rdata, eu_busy, opcodes_supported);
    rdy_for_dispatch <=  ready_for_dispatch(inst_rdata, rs1_lock_status, rs2_lock_status);
    needs_rs1 <= requires_rs1(inst_rdata);
    needs_rs2 <= requires_rs2(inst_rdata);
    do_writeback <= requires_writeback(inst_rdata);

    inst_addr <= pc; --i_inst_addr;
    
    rs2 <= to_integer(unsigned(inst_rdata(24 downto 20)));
    rs1 <= to_integer(unsigned(inst_rdata(19 downto 15)));
    rd <= to_integer(unsigned(inst_rdata(11 downto 7)));
    opcode <= inst_rdata(6 downto 0);

    funct3 <= inst_rdata(14 downto 12);


    inst_width <= "10";

    process(registers, register_allocation_table)
    begin
        for i in 0 to 31 loop
            registerfile_context(i) <= registers(to_integer(unsigned(register_allocation_table(i))));
        end loop;
    end process;



    fsm: process(eu_we, registers, eu_wb_fifo_full, rat_index_fifo_initialized, fifos_initialized, state, pc, inst_rdata, locks, eu_busy, register_allocation_table)
    begin
        n_state <= state;
        n_pc <= pc;
        set_instruction <= '0';
        inst_re <= '0';
        err <= '0';

        update_rat <= '0';
        -- eu_we <= (others => '0');

        i_inst_addr <= pc;

        update_pc <= '0';
        eu_we <= (others => '0');

        case state is
            when INIT =>
                n_pc <= entry_point;
                i_inst_addr <= entry_point;
                if (rat_index_fifo_initialized = '1') and (is_all(eu_wb_fifo_full,'1') = false) and (fifos_initialized = '1') then
                    n_state <= EXECUTE;
                end if;
            when EXECUTE =>
                -- n_state <= FETCH_INSTRUCTION;
                n_pc <= get_next_pc(inst_rdata, pc,register_allocation_table,locks,registers,eu_busy,opcodes_supported);
                update_rat <= get_update_rat(inst_rdata,register_allocation_table,locks,eu_busy,opcodes_supported);
                eu_we <=  get_eu_we(inst_rdata,register_allocation_table,locks,eu_busy,opcodes_supported);
            when PANIC =>
                err <= '1';
            when others =>
                n_state <= INIT;
        end case;
    end process;

    

    mmu_fifo_we <= eu_we(NUM_CORES);



    translated_rs1 <= register_allocation_table(rs1);
    translated_rs2 <= register_allocation_table(rs2);


-- process(inst_rdata, state, pc)
-- variable funct7 : std_logic_vector(6 downto 0);
-- variable funct3 : std_logic_vector(2 downto 0);
-- variable rs1,rs2,rd : integer range 0 to 31;
-- variable rs1_translated, rs2_translated : integer range 0 to 127;
-- variable opcode : std_logic_vector(6 downto 0);

-- variable reg_rs1, reg_rs2 : std_logic_vector(31 downto 0);
-- begin

--     funct7 := inst_rdata(31 downto 25);
--     rs2 := to_integer(unsigned(inst_rdata(24 downto 20)));
--     rs1 := to_integer(unsigned(inst_rdata(19 downto 15)));
--     funct3 := inst_rdata(14 downto 12);
--     rd := to_integer(unsigned(inst_rdata(11 downto 7)));
--     opcode := inst_rdata(6 downto 0);
    
--     rs1_translated := to_integer(unsigned(register_allocation_table(rs1)));
--     rs2_translated := to_integer(unsigned(register_allocation_table(rs2)));

--     eu_we <= (others => '0');
--     --update_rat <= '0';

--     if pc = X"80010208" then
--         report "hello";
--     end if;


--     if (((use_rs1(inst_rdata) = '1') and (locks(rs1_translated) = '0')) or (use_rs1(inst_rdata) = '0'))
--     and (((use_rs2(inst_rdata) = '1') and (locks(rs2_translated) = '0')) or (use_rs2(inst_rdata) = '0'))
--     -- and (((use_rd(inst_rdata) = '1') and (rd /= 0)) or (opcode = S_TYPE))
--     and state = EXECUTE then
--         for i in 0 to NUM_CORES loop
--             if eu_busy(i) = '0' then
--                 if opcodes_supported(i)(to_integer(unsigned(inst_rdata(6 downto 0)))) = '1' then


--                     eu_we(i) <=  do_enqueue(inst_rdata); --use_rd(inst_rdata); --'1';
--                     --update_rat <= use_rd(inst_rdata);
--                     exit;
--                 end if;
--             end if;
--         end loop;
--     end if;
-- end process;

--update_rat <= '1' when (is_all(eu_we, '0') = false) and (inst_rdata(6 downto 0) /= S_TYPE) else '0';

process(rs1, rs2, rd, register_allocation_table, locks, rat_index_state, update_rat, register_allocation_table,rat_index_fifo_full)
begin

    rs1_lock_status <= '0';
    rs2_lock_status <= '0';
    
    reg_rs1 <= (others => '0');
    reg_rs2 <= (others => '0');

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
            rat_index_fifo_din <= register_allocation_table(rd);
            rat_index_fifo_initialized <= '1';
            rat_index_fifo_rd_en <= update_rat;
            if register_allocation_table(rd) /= 0 then
                rat_index_fifo_wr_en <= update_rat;
            end if;
    end case;

    for i in 0 to NUM_REGS-1 loop
        if locks(i) /= '0' then
            awaiting_writeback <= '1';
        end if;


        if (rs1 /= 0) and (register_allocation_table(rs1) = i) then
            reg_rs1 <= registers(i);
            rs1_lock_status <= locks(i);
        end if;

        if (rs2 /= 0) and (register_allocation_table(rs2) = i) then
            reg_rs2 <= registers(i);
            rs2_lock_status <= locks(i);
        end if;
    end loop;
end process;

process(eu_wb_fifo_empty, wb_state, eu_wb_fifo_empty_r, mmu_wb_fifo_dout, mmu_wb_fifo_empty, mmu_wb_fifo_empty_r)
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
        when 6 to 30 =>
            eu_wb_fifo_rst <= '1';
            n_wb_state <= wb_state + 1;
        when 31 =>
            n_wb_state <= 5;
        when 5 =>
            fifos_initialized <= '1';
            set_eu_wb_fifo_empty_r <= '1';
            if is_all(mmu_wb_fifo_empty & eu_wb_fifo_empty(3 downto 0),'1') = false then
                n_wb_state <= 0;
                eu_wb_fifo_re(3 downto 0) <= not eu_wb_fifo_empty(3 downto 0);
                mmu_wb_fifo_re <= not mmu_wb_fifo_empty;
            end if;
        when 0 to 3 =>
            fifos_initialized <= '1';
            registerfile_wb_we <= not eu_wb_fifo_empty_r(wb_state);
            registerfile_wb_wdata <= eu_wb_fifo_dout(wb_state)(31 downto 0);
            registerfile_wb_waddr <= eu_wb_fifo_dout(wb_state)(38 downto 32);
            n_wb_state <= wb_state + 1;
        when 4 =>
            fifos_initialized <= '1';
            registerfile_wb_we <= not mmu_wb_fifo_empty_r;
            registerfile_wb_wdata <= mmu_wb_fifo_dout(31 downto 0);
            registerfile_wb_waddr <= mmu_wb_fifo_dout(38 downto 32);
            n_wb_state <= wb_state + 1;
        -- when 4 =>
        --     fifos_initialized <= '1';
        --     n_wb_state <= wb_state + 1;
        when others =>
            n_wb_state <= 6;
    end case;
end process;

process(rst, clk)--, use_rd(instruction) = '1' then --update_rat)
begin
    if rst = '1' then
        registers <= (others => (others => '0'));
        rat_index <= (others => '0');
        for i in 0 to REG_COUNT-1 loop
            register_allocation_table(i) <= std_logic_vector(to_unsigned(i, register_allocation_table(i)'length));
            -- register_allocation_table <= (others => (others => '0'));
        end loop;
        
        state <= INIT;
        instruction <= (others => '0');
        pc <= entry_point;
        rat_index_state <= X"20"; --(others => '0');
        locks <= (others => '0');
        eu_wb_fifo_empty_r <= (others => '1');
        mmu_wb_fifo_empty_r <= '1';
        wb_state <= 6;
    elsif rising_edge(clk) then

        if set_eu_wb_fifo_empty_r = '1' then
            eu_wb_fifo_empty_r <=  eu_wb_fifo_empty;
            mmu_wb_fifo_empty_r <= mmu_wb_fifo_empty;
        end if;

        wb_state <= n_wb_state;
      

        rat_index_state <= n_rat_index_state;

        pc <= n_pc;
        -- if update_pc = '1' then --state = FETCH_INSTRUCTION then
        --     pc <= get_next_pc(instruction, pc,register_allocation_table,locks,registers,eu_busy,opcodes_supported);
        -- end if;


        if set_instruction = '1' then
            instruction <= inst_rdata;
        end if;

        state <= n_state;


        if update_rat = '1' then
            register_allocation_table(rd) <= rat_index;
            rat_index <= rat_index_fifo_dout; --rat_index + rat_idx_addone;
        end if;
        --rat_index <= n_rat_index;

        for i in 0 to NUM_REGS-1 loop

            if (update_rat = '1') and (i = to_integer(unsigned(rat_index))) and (locks(i) = '0') then
                locks(i) <= '1';
            end if;

            if (registerfile_wb_we = '1') and (i = to_integer(unsigned(registerfile_wb_waddr))) then
                registers(i) <= registerfile_wb_wdata;
                locks(i) <= '0';
            end if;

        end loop;

    end if;
end process;
    
process(rst,clk)
begin
    if (rst = '1') then
        cti_fast <= (others => '0');
    elsif rising_edge(clk) then
        for i in 0 to NUM_CORES-1 loop
            if eu_we(i) = '1' then
                if cti_fast(i) = cti_slow(i) then
                    cti_fast(i) <= not cti_fast(i);
                end if;
            end if;
        end loop;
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

            --result_r <= (others => (others => '0'));
            eu_wb_data <= (others => (others => '0'));
            --eu_wb_fifo_we <= (others => '0');

            eu_wb_fifo_we_r <= (others => '0');
            eu_wb_fifo_din_r <= (others => (others => '0'));
            mmu_wb_data <= (others => '0');
        elsif rising_edge(slow_clk) then --clk) then --eu_clk(i)) then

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

            for i in 0 to NUM_CORES-1 loop
                -- core_toggle_out(i) <= core_toggle_in(i);
                -- core_toggle_out_r(i) <= core_toggle_out(i);
                --result_r(i) <= result(i);
                eu_wb_data(i) <= eu_result(i);
            end loop;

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

process(mmu_fifo_full, eu_instruction_valid_slow, cti_fast, cti_slow, cto_slow, ctwb_slow) --, result_r) -- all but MMU
begin
    eu_busy(NUM_CORES) <= mmu_fifo_full;

    for i in 0 to NUM_CORES-1 loop
        eu_wb_fifo_we(i) <= '0';
        if  (cto_slow(i) /= ctwb_slow(i)) then --and (eu_instruction_valid_slow(i) = '1') then
            eu_wb_fifo_we(i) <= '1';
        end if;

        eu_busy(i) <= '1';
        if is_all_equal(cti_fast(i) & cti_slow(i) & cto_slow(i) & ctwb_slow(i)) then
            eu_busy(i) <= '0';
        end if;
    end loop;
end process;

i_mmu_wb_fifo : wb_fifo
PORT MAP (
    rst => rst,
    wr_clk => slow_clk,
    rd_clk => clk,
    din => mmu_fifo_rdata(134 downto 128) & mmu_wb_data,--mmu_wb_fifo_din,
    wr_en => mmu_wb_we,
    rd_en => mmu_wb_fifo_re,
    dout => mmu_wb_fifo_dout,
    full => mmu_wb_fifo_full,
    empty => mmu_wb_fifo_empty
    );

gen_wb_fifo: for i in NUM_CORES-1 downto 0 generate
    i_eu_wb_fifo : wb_fifo
    PORT MAP (
        rst => eu_wb_fifo_rst,
        wr_clk => slow_clk,
        rd_clk => clk,
        din => eu_wb_fifo_din_r(i), --eu_wb_addr(i) & eu_wb_data(i),
        wr_en => eu_wb_fifo_we_r(i),
        rd_en => eu_wb_fifo_re(i),
        dout => eu_wb_fifo_dout(i),
        full => eu_wb_fifo_full(i),
        empty => eu_wb_fifo_empty(i)
        );
    end generate gen_wb_fifo;

-- process
-- begin
--     opcodes_supported(NUM_CORES)(to_integer(unsigned(I_TYPE_LOAD))) <= '1';
--     opcodes_supported(NUM_CORES)(to_integer(unsigned(S_TYPE))) <= '1';
    
--     for i in NUM_CORES-1 downto 0 loop
--         opcodes_supported(i)(to_integer(unsigned(R_TYPE))) <= '1';
--         opcodes_supported(i)(to_integer(unsigned(I_TYPE))) <= '1'; 
--         opcodes_supported(i)(to_integer(unsigned(U_TYPE_LUI))) <= '1'; 
--         opcodes_supported(i)(to_integer(unsigned(U_TYPE_AUIPC))) <= '1'; 
--         opcodes_supported(i)(to_integer(unsigned(J_TYPE_JAL))) <= '1'; 
--         opcodes_supported(i)(to_integer(unsigned(J_TYPE_JALR))) <= '1';
--     end loop;
--     -- -- synthesis translate_off
--     wait;
--     -- -- synthesis translate_on
-- end process;

-- EU0 - MMU
mmu_fifo_wdata <= rat_index & pc & inst_rdata & reg_rs2 & reg_rs1;

--eu_instruction_valid(0) <= '1';

    i_fifo_mmu: fifo_generator_0
    PORT MAP (
    rst => rst,
    wr_clk => clk,
    rd_clk => slow_clk,
    din => mmu_fifo_wdata,
    wr_en => mmu_fifo_we,
    rd_en => mmu_fifo_re,
    dout => mmu_fifo_rdata,
    full => mmu_fifo_full,
    empty => mmu_fifo_empty --,
--        wr_rst_busy => ,
--        rd_rst_busy => 
    );


sync_eu0: process(rst,slow_clk)
begin
    if rst = '1' then
        mmu_state <= FETCH_FROM_FIFO;
      elsif rising_edge(slow_clk) then
        mmu_state <= n_mmu_state;
      end if;
end process;

-- to do: wire eu_instruction(0), eu_reg_rs1, eu_reg_rs2 to mmu_fifo_rdata
--eu_reg_rs1(0) <= mmu_fifo_rdata(31 downto 0);
--eu_reg_rs2(0) <= mmu_fifo_rdata(63 downto 32);
--eu_instruction(0) <= mmu_fifo_rdata(95 downto 64);
--eu_pc(0) <= mmu_fifo_rdata(127 downto 96);
--eu_rd(0) <= mmu_fifo_rdata(134 downto 128);

mmu_pc <= mmu_fifo_rdata(127 downto 96);
mmu_instruction <= mmu_fifo_rdata(95 downto 64);
mmu_opcode <= mmu_instruction(6 downto 0);
data_wdata <= mmu_fifo_rdata(63 downto 32);
data_addr <= mmu_fifo_rdata(31 downto 0) + decode_imm(mmu_instruction);
data_width <= mmu_funct3(1 downto 0);
mmu_funct3 <= mmu_instruction(14 downto 12);

imm_mmu <= decode_imm(mmu_instruction);

async_eu0: process(mmu_state, mmu_fifo_empty, data_wack, data_rdy, mmu_opcode) --, addr_valid)
begin



    n_mmu_state <= mmu_state;
    mmu_fifo_re <= '0';
    mmu_wb_we <= '0';
    data_re <= '0';
    data_we <= '0';
    case mmu_state is
        when FETCH_FROM_FIFO =>
            if mmu_fifo_empty = '0' then
                mmu_fifo_re <= '1';
                n_mmu_state <= EXECUTE;
            end if;
        when EXECUTE =>
            --if addr_valid = '0' then
            --    n_mmu_state <= FETCH_FROM_FIFO;
            if mmu_opcode = I_TYPE_LOAD then
                data_re <= '1';
                if data_rdy = '1' then
                    n_mmu_state <= WRITEBACK;
                end if;
            else
                data_we <= '1';
                if data_wack = '1' then
                    n_mmu_state <= FETCH_FROM_FIFO;
                end if;
            end if;
        when WRITEBACK =>
            data_re <= '1';
            mmu_wb_we <= '1';
            n_mmu_state <= FETCH_FROM_FIFO;
        when others =>
            n_mmu_state <= FETCH_FROM_FIFO;
    end case;
end process;

-- EU_0 to EU_(NUM_CORES-1) - regular core
sync_eu_alu: process(rst,clk)
begin
    if rst = '1' then
        for i in 0 to NUM_CORES-1 loop
            eu_reg_rs1_fast(i) <= (others => '0');
            eu_reg_rs2_fast(i) <= (others => '0');
            eu_rd_fast(i) <= (others => '1');
            eu_pc_fast(i) <= (others => '0');
            eu_instruction_fast(i) <= (others => '0');
            eu_instruction_valid_fast(i) <= '0';
        end loop;
    elsif rising_edge(clk) then -- do not change!
        for i in 0 to NUM_CORES-1 loop
            if eu_we(i) = '1' then
                eu_reg_rs1_fast(i) <= reg_rs1;
                eu_reg_rs2_fast(i) <= reg_rs2;
                eu_rd_fast(i) <= rat_index;
                eu_pc_fast(i) <= pc;
                eu_instruction_fast(i) <= inst_rdata;
                eu_instruction_valid_fast(i) <= requires_dispatch(inst_rdata);
            end if;
        end loop;
    end if;
end process;

eu_wb_addr(NUM_CORES) <= mmu_fifo_rdata(134 downto 128);


async_eu_alu: process(eu_instruction_slow, eu_reg_rs1_slow, eu_reg_rs2_slow, eu_wb_data, eu_wb_addr, eu_rd_slow, eu_pc_slow)
    variable funct7 : std_logic_vector(6 downto 0);
    variable funct3 : std_logic_vector(2 downto 0);
    variable rs1,rs2,rd : std_logic_vector(4 downto 0);
    variable opcode : std_logic_vector(6 downto 0);
    variable imm : std_logic_vector(31 downto 0);
begin

        -- if rst = '1' then
        --     eu_result(1) <= (others => '0');
        -- elsif rising_edge(clk) then
            
            --mmu_wb_fifo_din <= mmu_fifo_rdata(134 downto 128) & data_rdata;

            -- eu_wb_fifo_din(NUM_CORES) <=  mmu_fifo_rdata(134 downto 128) & mmu_wb_data; --eu_wb_addr(NUM_CORES) & mmu_wb_data;


            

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