library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use IEEE.std_logic_unsigned.all;
use IEEE.math_real."ceil";
use IEEE.math_real."log2";

entity cpu is
    generic (
        entry_point : std_logic_vector(31 downto 0) := X"80010000";
        NUM_CORES: integer := 8;
        NUM_REGS: integer := 128;
        REG_COUNT: integer := 32; -- this is the number of addressable registers in RV32I
        FIFO_DEPTH: integer := 1024
        );

  Port (
    rst, clk : in std_logic;

    -- Instruction memory bus
    inst_width : out std_logic_vector(1 downto 0); -- "00" -> 1 byte, "01" -> 2 bytes, "10" -> 4 bytes, "11" -> invalid / 8 bytes for RV64
    inst_addr : out std_logic_vector(31 downto 0);
    inst_rdata : in std_logic_vector(31 downto 0);
    inst_re : out std_logic;
    inst_rdy : in std_logic;


    err : out std_logic
  );
end cpu;

architecture behavioural of cpu is
    constant R_TYPE         : std_logic_vector(6 downto 0) := "0110011"; -- Register/Register (ADD, ...)
    constant I_TYPE         : std_logic_vector(6 downto 0) := "0010011"; -- Register/Immediate (ADDI, ...)
    constant I_TYPE_LOAD    : std_logic_vector(6 downto 0) := "0000011";
    constant S_TYPE         : std_logic_vector(6 downto 0) := "0100011"; -- Store (SB, SH, SW)
    constant B_TYPE         : std_logic_vector(6 downto 0) := "1100011"; -- Branch
    constant U_TYPE_LUI     : std_logic_vector(6 downto 0) := "0110111"; -- LUI
    constant U_TYPE_AUIPC   : std_logic_vector(6 downto 0) := "0010111"; -- AUIPC
    constant J_TYPE_JAL     : std_logic_vector(6 downto 0) := "1101111"; -- JAL
    constant J_TYPE_JALR    : std_logic_vector(6 downto 0) := "1100111"; -- JALR

    type opcodes_supported_t is array (natural range <>) of std_logic_vector(127 downto 0);
    signal opcodes_supported: opcodes_supported_t(NUM_CORES-1 downto 0) := (others => (others => '0'));

    signal fifo_full, fifo_empty, fifo_we : std_logic_vector(NUM_CORES-1 downto 0);
    constant fifo_fill_size_width : integer := integer(ceil(log2(real(FIFO_DEPTH))));
    type fifo_fill_size_t is array (natural range <>) of std_logic_vector(fifo_fill_size_width-1 downto 0);
    signal fifo_fill_size: fifo_fill_size_t(NUM_CORES-1 downto 0);

    signal rf_wb_we : std_logic_vector(NUM_CORES-1 downto 0);

    signal opcode, funct7 : std_logic_vector(6 downto 0);
    signal instruction, n_instruction, reg_rs1, reg_rs2 : std_logic_vector(31 downto 0);

    signal rs1_lock_status, rs2_lock_status, update_rat : std_logic;
    signal pc, n_pc : std_logic_vector(31 downto 0);
    signal rs1, rs2, rd : integer range 0 to REG_COUNT-1;
    signal funct3 : std_logic_vector(2 downto 0);


    

    type state_t is (FETCH_INSTRUCTION, WAIT_UNTIL_RD_UNLOCKED, FETCH_RS1, FETCH_RS2, EXECUTE, WRITEBACK, INCREMENT_PC, PANIC);
    attribute syn_encoding : string; attribute syn_encoding of state_t : type is "one-hot";
    signal state, n_state : state_t;

    signal set_instruction, awaiting_writeback : std_logic;

    
    signal selected : std_logic_vector(127 downto 0) := (others => '0');


    type word_t is array (natural range <>) of std_logic_vector(31 downto 0);
    
    signal i_inst_addr, i_data_wdata, i_data_addr : std_logic_vector(31 downto 0);

    impure function DoShift (
        value : std_logic_vector(31 downto 0); 
        shamt : integer range 0 to 31;
        arithmetic_shift : boolean; 
        shleft : boolean
    ) return std_logic_vector is
        variable result : std_logic_vector(31 downto 0);
        variable appendbit : std_logic;
    begin
        if arithmetic_shift = true then
            appendbit := value(31);
        else
            appendbit := '0';
        end if;

        if shamt > 31 then
            result := (others => appendbit);
            return result;
        elsif shamt = 0 then
            return value;
        end if;

        if shleft = true then
            result := (others => '0');
            result(31 downto shamt) := value(31-shamt downto 0);
        else
            result := (others => appendbit);
            result(31-shamt downto 0) := value(31 downto shamt);
        end if;
        return result;
    end function;


    impure function decode_imm (
        instruction : std_logic_vector(31 downto 0)
    ) return std_logic_vector is
        variable imm : std_logic_vector(31 downto 0);
    begin
        --imm := (others => '0');
        case instruction(6 downto 0) is
            when I_TYPE | I_TYPE_LOAD =>
                -- I-type
                imm(31 downto 11) := (others => instruction(31));
                imm(10 downto 5) := instruction(30 downto 25);
                imm(4 downto 1) := instruction(24 downto 21);
                imm(0) := instruction(20);

            when S_TYPE =>
                -- S-type
                imm(31 downto 11) := (others => instruction(31));
                imm(10 downto 5) := instruction(30 downto 25);
                imm(4 downto 1) := instruction(11 downto 8);
                imm(0) := instruction(7);

            when B_TYPE =>
                -- B-type
                imm(31 downto 12) := (others => instruction(31));
                imm(11) := instruction(7);
                imm(10 downto 5) := instruction(30 downto 25);
                imm(4 downto 1) := instruction(11 downto 8);
                imm(0) := '0';

            when U_TYPE_AUIPC | U_TYPE_LUI =>
                -- U-type
                imm(31) := instruction(31);
                imm(30 downto 20) := instruction(30 downto 20);
                imm(19 downto 12) := instruction(19 downto 12);
                imm(11 downto 0) := (others => '0');

            when J_TYPE_JAL =>
                -- J-type
                imm(31 downto 20) := (others => instruction(31));
                imm(19 downto 12) := instruction(19 downto 12);
                imm(11) := instruction(20);
                imm(10 downto 5) := instruction(30 downto 25);
                imm(4 downto 1) := instruction(24 downto 21);
                imm(0) := '0';
            when J_TYPE_JALR =>
                -- JALR
                imm := (others => '0');
                imm(11 downto 0) := instruction(31 downto 20);
            when others =>
                imm := (others => '0');
        end case;
        return imm;
    end function;

    impure function use_rd (
        instruction : std_logic_vector(31 downto 0)
    ) return std_logic is
        variable funct7 : std_logic_vector(6 downto 0);
        variable funct3 : std_logic_vector(2 downto 0);
        variable rs1,rs2,rd : std_logic_vector(4 downto 0);
        variable opcode : std_logic_vector(6 downto 0);
    begin
        funct7 := instruction(31 downto 25);
        rs2 := instruction(24 downto 20);
        rs1 := instruction(19 downto 15);
        funct3 := instruction(14 downto 12);
        rd := instruction(11 downto 7);
        opcode := instruction(6 downto 0);

        case opcode is
            when I_TYPE_LOAD | I_TYPE | U_TYPE_LUI | U_TYPE_AUIPC | J_TYPE_JAL | J_TYPE_JALR | R_TYPE =>
                if rd = "0000000" then
                    return '0';
                end if;
                return '1';
            when others =>
                return '0';
        end case;
        return '0';
    end function;

    impure function use_rs1 (
        instruction : std_logic_vector(31 downto 0)
    ) return std_logic is
        variable rs1 : std_logic_vector(4 downto 0);
        variable opcode : std_logic_vector(6 downto 0);
    begin
        
        rs1 := instruction(19 downto 15);
        opcode := instruction(6 downto 0);

        case opcode is
            when S_TYPE | I_TYPE_LOAD | I_TYPE | J_TYPE_JALR | B_TYPE | R_TYPE =>
                if rs1 = "0000000" then
                    return '0';
                end if;
                return '1';
            when others =>
                return '0';
        end case;
        return '0';
    end function;

    impure function use_rs2 (
        instruction : std_logic_vector(31 downto 0)
    ) return std_logic is
        variable rs2 : std_logic_vector(4 downto 0);
        variable opcode : std_logic_vector(6 downto 0);
    begin
        
        rs2 := instruction(24 downto 20);
        opcode := instruction(6 downto 0);

        case opcode is
            when S_TYPE | B_TYPE | R_TYPE =>
                if rs2 = "0000000" then
                    return '0';
                end if;
                return '1';
            when others =>
                return '0';
        end case;
        return '0';
    end function;

    impure function ready_for_dispatch (
        instruction : std_logic_vector(31 downto 0);
        rs1_lock_status, rs2_lock_status : std_logic
    ) return std_logic is
        variable rs2 : std_logic_vector(4 downto 0);
        variable opcode : std_logic_vector(6 downto 0);
    begin
        if (((use_rs1(instruction) = '1') and (rs1_lock_status = '1')) or (use_rs1(instruction) = '0'))
        and (((use_rs2(instruction) = '1') and (rs2_lock_status = '1')) or (use_rs2(instruction) = '0')) then
            return '1';
        end if;
        return '0';
    end function;


    impure function get_next_pc (
        instruction, pc, reg_rs1, reg_rs2 : std_logic_vector(31 downto 0);
        rs1_lock_status, rs2_lock_status : std_logic
    ) return std_logic_vector is
        variable funct7 : std_logic_vector(6 downto 0);
        variable funct3 : std_logic_vector(2 downto 0);
        variable rs1,rs2,rd : std_logic_vector(4 downto 0);
        variable opcode : std_logic_vector(6 downto 0);
    begin
        funct7 := instruction(31 downto 25);
        rs2 := instruction(24 downto 20);
        rs1 := instruction(19 downto 15);
        funct3 := instruction(14 downto 12);
        rd := instruction(11 downto 7);
        opcode := instruction(6 downto 0);
        
        if ready_for_dispatch(instruction, rs1_lock_status, rs2_lock_status) = '0' then
            return pc;
        end if;
        

        case opcode is
            when S_TYPE | I_TYPE_LOAD | U_TYPE_LUI | U_TYPE_AUIPC | R_TYPE | I_TYPE =>
                return pc + X"00000004";
            when J_TYPE_JAL =>
                return pc + decode_imm(instruction);
            when J_TYPE_JALR =>
                return (reg_rs1 + decode_imm(instruction)) and X"FFFFFFFE";
            when B_TYPE =>
                case funct3 is
                    when "000" => -- BEQ
                        if signed(reg_rs1) = signed(reg_rs2) then
                            return pc + decode_imm(instruction);
                        end if;
                    when "001" => -- BNE
                        if signed(reg_rs1) /= signed(reg_rs2) then
                            return pc + decode_imm(instruction);
                        end if;
                    when "100" => -- BLT
                        if signed(reg_rs1) < signed(reg_rs2) then
                            return pc + decode_imm(instruction);
                        end if;
                    when "101" => -- BGE
                        if signed(reg_rs1) >= signed(reg_rs2) then
                            return pc + decode_imm(instruction);
                        end if;
                    when "110" => -- BLTU
                        if unsigned(reg_rs1) < unsigned(reg_rs2) then
                            return pc + decode_imm(instruction);
                        end if;
                    when "111" => -- BGEU
                        if unsigned(reg_rs1) >= unsigned(reg_rs2) then
                            return pc + decode_imm(instruction);
                        end if;
                    when others =>
                        return pc; -- error
                end case;
            when others =>
                return pc; -- error
        end case;

    end function;

    impure function get_unit_selector_valid (
        instruction: std_logic_vector(31 downto 0)--;
        --opcodes_supported: opcodes_supported_t(NUM_CORES-1 downto 0)
    ) return std_logic is
    begin
        for i in NUM_CORES-1 downto 0 loop
            if opcodes_supported(i)(to_integer(unsigned(instruction(6 downto 0)))) = '1' then
                if (fifo_empty(i) = '1') or (fifo_full(i) = '0') then
                    return '1';
                end if;
            end if;
        end loop;
        return '0';
    end function;

    impure function get_unit_selector (
        instruction: std_logic_vector(31 downto 0) --;
        --opcodes_supported: opcodes_supported_t(NUM_CORES-1 downto 0)
    ) return integer is
        variable minsize, minidx : integer := 0;
        variable mininitialized : boolean := false;
    begin
        if get_unit_selector_valid(instruction) = '1' then
            for i in 0 to NUM_CORES-1 loop
                if opcodes_supported(i)(to_integer(unsigned(instruction(6 downto 0)))) = '1' then
                    if fifo_empty(i) = '1' then -- take first empty one
                        return i;
                    end if;
                    if fifo_full(i) = '0' then
                        if mininitialized = false then
                            minsize := to_integer(unsigned(fifo_fill_size(i)));
                        elsif to_integer(unsigned(fifo_fill_size(i))) < minsize then -- take the one that's least full
                            minidx := i;
                            minsize := to_integer(unsigned(fifo_fill_size(i)));
                        end if;
                    end if;
                end if;
            end loop;
        end if;
        return minidx;
    end function;

    impure function decode_alu_instruction (
        instruction, reg_rs1, reg_rs2, pc: std_logic_vector(31 downto 0);
        opcodes_supported : std_logic_vector(127 downto 0)
    ) return std_logic_vector is
        variable funct7 : std_logic_vector(6 downto 0);
        variable funct3 : std_logic_vector(2 downto 0);
        variable rs1,rs2,rd : std_logic_vector(4 downto 0);
        variable opcode : std_logic_vector(6 downto 0);
    begin
        if opcodes_supported(to_integer(unsigned(instruction(6 downto 0)))) = '0' then
            return (others => '0');
        end if;

        funct7 := instruction(31 downto 25);
        rs2 := instruction(24 downto 20);
        rs1 := instruction(19 downto 15);
        funct3 := instruction(14 downto 12);
        rd := instruction(11 downto 7);
        opcode := instruction(6 downto 0);

        case opcode is -- opcode
            when R_TYPE =>
                case funct3 is
                    when "000" =>
                        case funct7 is
                            when "0000000" => -- ADD
                                return reg_rs1 + reg_rs2;
        
                            when "0100000" => -- SUB
                                return reg_rs1 - reg_rs2;
        
                            when others =>
                                return (others => '0'); -- decode_error(to_integer(unsigned(R_TYPE))) <= '1';
                        end case;
        
                    when "001" => -- SLL
                        return  DoShift(reg_rs1, to_integer(unsigned(reg_rs2(4 downto 0))), false, true);
                        
                    when "010" => -- SLT
                        if signed(reg_rs1) < signed(reg_rs2) then
                            return X"00000001";
                        else
                            return (others => '0');
                        end if;
        
                    when "011" => -- SLTU
                        if unsigned(reg_rs1) < unsigned(reg_rs2) then
                            return X"00000001";
                        else
                            return (others => '0');
                        end if;
        
                    when "100" => -- XOR
                        return reg_rs1 xor reg_rs2;
        
                    when "101" =>        
                        case funct7 is
                            when "0000000" => -- SRL        
                                return  DoShift(reg_rs1, to_integer(unsigned(reg_rs2(4 downto 0))), false, false);
        
                            when "0100000" => -- SRA
                                return  DoShift(reg_rs1, to_integer(unsigned(reg_rs2(4 downto 0))), true, false);
        
                            when others =>
                                return (others => '0'); -- decode_error(to_integer(unsigned(R_TYPE))) <= '1';
                        end case;
        
                    when "110" => -- OR
                        return reg_rs1 or reg_rs2;
        
                    when "111" => -- AND
                        return reg_rs1 and reg_rs2;
                    when others =>
                        return (others => '0'); -- decode_error(to_integer(unsigned(R_TYPE))) <= '1';
                end case;
            when I_TYPE =>
                case funct3 is
                    when "000" => -- ADDI
                        return reg_rs1 + decode_imm(instruction);

                    when "001" =>
                        case funct7 is
                            when "0000000" => -- SLLI
                                return  DoShift(reg_rs1, to_integer(unsigned(decode_imm(instruction)(4 downto 0))), false, true);

                            when others =>
                                return (others => '0'); -- decode_error(to_integer(unsigned(I_TYPE))) <= '1';
                        end case;
                    when "010" => -- SLTI
                        if signed(reg_rs1) < signed(decode_imm(instruction)) then
                            return X"00000001";
                        else
                            return (others => '0');
                        end if;

                    when "011" => -- SLTIU
                        if unsigned(reg_rs1) < unsigned(decode_imm(instruction)) then
                            return X"00000001";
                        else
                            return (others => '0');
                        end if;

                    when "100" => -- XORI
                        return reg_rs1 xor decode_imm(instruction);

                    when "101" =>
                        case funct7 is
                            when "0000000" => -- SRLI
                                return  DoShift(reg_rs1, to_integer(unsigned(decode_imm(instruction)(4 downto 0))), false, false);

                            when "0100000" => -- SRAI
                                return  DoShift(reg_rs1, to_integer(unsigned(decode_imm(instruction)(4 downto 0))), true, false);

                            when others =>
                                return (others => '0'); -- decode_error(to_integer(unsigned(I_TYPE))) <= '1';
                        end case;
                    when "110" => -- ORI
                        return reg_rs1 or decode_imm(instruction);

                    when "111" => -- ANDI
                        return reg_rs1 and decode_imm(instruction);

                    when others =>
                        return (others => '0'); -- decode_error(to_integer(unsigned(I_TYPE))) <= '1';

                end case;
            when U_TYPE_LUI =>
                return decode_imm(instruction);

            when U_TYPE_AUIPC =>
                return decode_imm(instruction) + pc;

            when J_TYPE_JAL | J_TYPE_JALR =>
                return pc + X"00000004";

            when others =>
                return (others => '0');
        end case;
        return (others => '0');

    end function;


-- New design


    type instruction_entry_t is array (natural range <>) of std_logic_vector(162 downto 0);

    signal enqueue_instruction : std_logic;

-- integrated regfile
-- Registers
type lock_t is array (natural range <>) of integer range 0 to NUM_CORES;
type wb_addr_t is array (natural range <>) of integer range 0 to NUM_REGS-1;

signal registers : word_t(NUM_REGS-1 downto 0) := (others => (others => '0'));
signal locks : lock_t(NUM_REGS-1 downto 0) := (others => 0); -- unlocked by default
signal wb_addr : wb_addr_t(NUM_CORES-1 downto 0) := (others => 0);
signal wb_data : word_t(NUM_CORES-1 downto 0) := (others => (others => '0'));
signal eu_instruction_input, eu_last_instruction_executed : word_t(NUM_CORES-1 downto 0) := (others => (others => '0'));
signal eu_busy, eu_clk, eu_wb_we : std_logic_vector(NUM_CORES-1 downto 0);

type INT_ARRAY is array (integer range 0 to NUM_REGS-1) of integer;
signal eu_new_rd, eu_last_rd : INT_ARRAY(NUM_CORES-1 downto 0);
signal eu_new_rs1, eu_new_rs2, eu_last_rs1, eu_last_rs2, eu_new_pc, eu_last_pc, eu_new_instruction, eu_last_instruction : word_t(NUM_CORES-1 downto 0);
signal eu_new_do_writeback, eu_last_do_writeback : std_logic;

--attribute syn_ramstyle : string;
--    attribute syn_ramstyle of registers : signal is "rw_check";


--attribute noprune: boolean; attribute noprune of data_in_r: signal is true;


--  eu_instruction_input(to_integer(unsigned(opcode))) <= rat_index & rf_rdata_rs1 & rf_rdata_rs2 & pc & instruction;



type register_allocation_entry_t is array (natural range<>) of integer range NUM_REGS-1 downto 0;
signal register_allocation_table : register_allocation_entry_t(REG_COUNT-1 downto 0);
signal rat_index : integer range NUM_REGS-1 downto 0 := 0;


begin




    i_inst_addr <= pc;
    inst_addr <= i_inst_addr;
    
    rs2 <= to_integer(unsigned(instruction(24 downto 20)));
    rs1 <= to_integer(unsigned(instruction(19 downto 15)));
    rd <= to_integer(unsigned(instruction(11 downto 7)));
    opcode <= instruction(6 downto 0);

    inst_width <= "10";


    fsm: process(state, pc, inst_rdy, opcode)
    begin
        n_state <= state;
        n_pc <= pc;
        set_instruction <= '0';
        inst_re <= '0';
        err <= '0';

        update_rat <= '0';


        case state is
            when FETCH_INSTRUCTION =>
                set_instruction <= '1';
                if inst_rdy = '1' then
                    inst_re <= '1';
                    n_state <= EXECUTE;
                end if;
            
            when EXECUTE =>
                n_pc <= get_next_pc(instruction, pc, reg_rs1, reg_rs2, rs1_lock_status, rs2_lock_status);

                if get_unit_selector_valid(instruction) = '1' then
                    enqueue_instruction <= use_rd(instruction);
                    update_rat <= use_rd(instruction);
                    n_state <= FETCH_INSTRUCTION;
                    fifo_we(get_unit_selector(instruction)) <= '1';
                -- elsif decode_error(to_integer(unsigned(opcode))) = '1' then
                --     n_state <= PANIC;
                end if;

            when PANIC =>
                err <= '1';
            when others =>
                n_state <= FETCH_INSTRUCTION;
        end case;
    end process;

    synchronous: process(rst, clk)
    begin
        if rst = '1' then
            state <= FETCH_INSTRUCTION;
            instruction <= (others => '0');
            pc <= entry_point;

            register_allocation_table <= (others => 0);
            rat_index <= 0;

        elsif rising_edge(clk) then

            if update_rat = '1' then
                register_allocation_table(rd) <= rat_index;
                rat_index <= rat_index + 1;
            end if;

            pc <= n_pc;
            if set_instruction = '1' then
                instruction <= inst_rdata;
            end if;

            state <= n_state;

        end if;
    end process;


-- internal registerfile


process(rst, clk)
begin
    if rst = '1' then
        registers <= (others => (others => '0'));
        locks <= (others => 0);

        reg_rs1 <= (others => '0');
        reg_rs2 <= (others => '0');
        rs1_lock_status <= '0';
        rs2_lock_status <= '0';
        
    elsif rising_edge(clk) then

        reg_rs1 <= (others => '0');
        reg_rs2 <= (others => '0');
        awaiting_writeback <= '0';
        rs1_lock_status <= '0';
        rs2_lock_status <= '0';

        for i in 1 to NUM_REGS-1 loop
            if locks(i) /= 0 then
                awaiting_writeback <= '1';
            end if;


            if (register_allocation_table(rs1) = i) then
                reg_rs1 <= registers(i);
                if locks(i) /= 0 then
                    rs1_lock_status <= '1';
                end if;
            end if;

            if (register_allocation_table(rs2) = i) then
                reg_rs2 <= registers(i);
                if locks(i) /= 0 then
                    rs2_lock_status <= '1';
                end if;
            end if;


            if (update_rat = '1')
                and (i = register_allocation_table(rd)) and (locks(i) = 0) then
                locks(i) <= get_unit_selector(instruction);
            end if;


            for j in NUM_CORES-1 downto 0 loop
                if (rf_wb_we(j) = '1') and (i = wb_addr(j)) and (locks(i) = j)  then
                    locks(i) <= 0;
                    registers(i) <= wb_data(j);
                end if;
            end loop;


        end loop;

    end if;
end process;

process
begin
    for i in NUM_CORES-1 downto 0 loop
        case i is
            when 0 =>
                opcodes_supported(i)(to_integer(unsigned(S_TYPE))) <= '1';
                opcodes_supported(i)(to_integer(unsigned(I_TYPE_LOAD))) <= '1';
            when others =>
                opcodes_supported(i)(to_integer(unsigned(R_TYPE))) <= '1';
                opcodes_supported(i)(to_integer(unsigned(I_TYPE))) <= '1'; 
                opcodes_supported(i)(to_integer(unsigned(U_TYPE_LUI))) <= '1'; 
                opcodes_supported(i)(to_integer(unsigned(U_TYPE_AUIPC))) <= '1'; 
                opcodes_supported(i)(to_integer(unsigned(J_TYPE_JAL))) <= '1'; 
                opcodes_supported(i)(to_integer(unsigned(J_TYPE_JALR))) <= '1';
        end case;
    end loop;
end process;
    


end behavioural;