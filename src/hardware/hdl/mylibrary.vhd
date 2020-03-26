library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
--use IEEE.std_logic_unsigned.all;
use IEEE.NUMERIC_STD.ALL;
use IEEE.std_logic_unsigned.all;
use IEEE.math_real."ceil";
use IEEE.math_real."log2";

package mylibrary is



    constant NUM_CORES: integer := 2;
    constant entry_point : std_logic_vector(31 downto 0) := X"80010000";
    constant NUM_REGS: integer := 128;
    constant REG_COUNT: integer := 32; -- this is the number of addressable registers in RV32I

    constant R_TYPE         : std_logic_vector(6 downto 0) := "0110011"; -- Register/Register (ADD, ...)
    constant I_TYPE         : std_logic_vector(6 downto 0) := "0010011"; -- Register/Immediate (ADDI, ...)
    constant I_TYPE_LOAD    : std_logic_vector(6 downto 0) := "0000011";
    constant S_TYPE         : std_logic_vector(6 downto 0) := "0100011"; -- Store (SB, SH, SW)
    constant B_TYPE         : std_logic_vector(6 downto 0) := "1100011"; -- Branch
    constant U_TYPE_LUI     : std_logic_vector(6 downto 0) := "0110111"; -- LUI
    constant U_TYPE_AUIPC   : std_logic_vector(6 downto 0) := "0010111"; -- AUIPC
    constant J_TYPE_JAL     : std_logic_vector(6 downto 0) := "1101111"; -- JAL
    constant J_TYPE_JALR    : std_logic_vector(6 downto 0) := "1100111"; -- JALR


    
    type word_t is array (natural range <>) of std_logic_vector(31 downto 0);
    type opcodes_supported_t is array (natural range <>) of std_logic_vector(127 downto 0);
    type lock_t is array (natural range <>) of integer range 0 to NUM_CORES;
    type eu_wb_addr_t is array (natural range <>) of integer range 0 to NUM_REGS-1;
    type rat_idx_t is array(natural range <>) of std_logic_vector(integer(ceil(log2(real(NUM_REGS-1))))-1 downto 0);
    type state_t is (INIT, EXECUTE, FETCH_INSTRUCTION, PANIC);
    type instruction_entry_t is array (natural range <>) of std_logic_vector(162 downto 0);
    type INT_ARRAY is array (natural range <>) of integer;
    type wb_fifo_data_t is array (natural range <>) of std_logic_vector(38 downto 0);
    type mmu_state_t is (MMU_INIT, FETCH_FROM_FIFO, EXECUTE, WRITEBACK);

    type pc_sel_t is (PC_ENTRY_POINT, PC_PLUS_ZERO, PC_PLUS_FOUR, PC_PLUS_IMM, RS1_PLUS_IMM);


    attribute syn_enum_encoding : string;
    attribute syn_enum_encoding of state_t, pc_sel_t : type is "onehot";    


-- MMU

COMPONENT fifo_generator_0
  PORT (
    rst : IN STD_LOGIC;
    wr_clk : IN STD_LOGIC;
    rd_clk : IN STD_LOGIC;
    din : IN STD_LOGIC_VECTOR(134 DOWNTO 0);
    wr_en : IN STD_LOGIC;
    rd_en : IN STD_LOGIC;
    dout : OUT STD_LOGIC_VECTOR(134 DOWNTO 0);
    full : OUT STD_LOGIC;
    empty : OUT STD_LOGIC
  );
END COMPONENT;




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



-- ILA

    component ila_0 PORT (
      clk : in std_logic;
      probe0 : in std_logic_vector(127 downto 0);
      probe1 : in std_logic;
      probe2, probe3, probe4 : in std_logic_vector(31 downto 0);
      probe5 : in std_logic_vector(3 downto 0);
      probe6, probe7, probe8, probe9 : in std_logic;
      probe10: in std_logic_vector(31 downto 0);
      probe11, probe12, probe13, probe14 : in std_logic
    );
    end component;



    COMPONENT wb_fifo
  PORT (
    rst : IN STD_LOGIC;
    wr_clk : IN STD_LOGIC;
    rd_clk : IN STD_LOGIC;
    din : IN STD_LOGIC_VECTOR(38 DOWNTO 0);
    wr_en : IN STD_LOGIC;
    rd_en : IN STD_LOGIC;
    dout : OUT STD_LOGIC_VECTOR(38 DOWNTO 0);
    full : OUT STD_LOGIC;
    empty : OUT STD_LOGIC
  );
END COMPONENT;

--signal wb_fifo_0_rd_en : std_logic := '0';
--signal wb_fifo_0_dout : STD_LOGIC_VECTOR(38 downto 0);

--signal mmu_wb_fifo_din : std_logic_vector(38 downto 0);


-- writeback state machine





    function decode_imm (instruction : std_logic_vector(31 downto 0)) return std_logic_vector;

    function do_enqueue (instruction : std_logic_vector(31 downto 0)) return std_logic;

    function requires_rs1 (instruction : std_logic_vector(31 downto 0)) return std_logic;

    function requires_rs2 (instruction : std_logic_vector(31 downto 0)) return std_logic;

    function requires_writeback
        (instruction : std_logic_vector(31 downto 0)) return std_logic;

    function requires_dispatch (
        instruction : std_logic_vector(31 downto 0)
    ) return std_logic;

    function get_unit_selector_valid (
        instruction: std_logic_vector(31 downto 0);
        eu_busy: std_logic_vector(NUM_CORES downto 0);
        opcodes_supported: opcodes_supported_t(NUM_CORES downto 0)
    ) return std_logic;

    function get_unit_selector (
        instruction: std_logic_vector(31 downto 0);
        eu_busy : std_logic_vector(NUM_CORES downto 0);
        opcodes_supported: opcodes_supported_t(NUM_CORES downto 0)
    ) return integer;

    function ready_for_dispatch (
        instruction : std_logic_vector(31 downto 0);
        rs1_lock_status, rs2_lock_status : std_logic
    ) return std_logic;

    function get_eu_we (
        -- instruction_stable : std_logic;
        instruction : std_logic_vector(31 downto 0);
        rs1_lock_status, rs2_lock_status : std_logic;
        -- register_allocation_table : rat_idx_t(REG_COUNT-1 downto 0);
        -- locks : std_logic_vector(127 downto 0);
        eu_busy : std_logic_vector(NUM_CORES downto 0);
        opcodes_supported: opcodes_supported_t(NUM_CORES downto 0)
    ) return std_logic_vector;

    function get_update_rat (
        -- instruction_stable : std_logic;
        instruction : std_logic_vector(31 downto 0);
        rs1_lock_status, rs2_lock_status : std_logic;
        -- register_allocation_table : rat_idx_t(REG_COUNT-1 downto 0);
        -- locks : std_logic_vector(127 downto 0);
        eu_busy : std_logic_vector(NUM_CORES downto 0);
        opcodes_supported: opcodes_supported_t(NUM_CORES downto 0)
    ) return std_logic;

    function get_next_pc (
        -- instruction_stable : std_logic;
        instruction, pc, reg_rs1, reg_rs2 : std_logic_vector(31 downto 0);
        rs1_lock_status, rs2_lock_status : std_logic;
        eu_busy : std_logic_vector(NUM_CORES downto 0);
        opcodes_supported: opcodes_supported_t(NUM_CORES downto 0)

        ) return pc_sel_t; --std_logic_vector;

    function DoShift (
        value : std_logic_vector(31 downto 0); 
        shamt : integer range 0 to 31;
        arithmetic_shift : boolean; 
        shleft : boolean
    ) return std_logic_vector;

    function is_all(vec : std_logic_vector; val : std_logic) return boolean;
    function is_all_equal(vec : std_logic_vector) return boolean;
    function indexToArray (
        idx, maxidx : integer
    ) return std_logic_vector;

  end mylibrary;


  package body mylibrary is

    function decode_imm (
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


    function do_enqueue (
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

        if (requires_writeback(instruction) = '1') or (opcode = S_TYPE) then
            return '1';
        end if;
        return '0';
        
    end function;


    function requires_rs1 (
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


    function requires_rs2 (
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

    function requires_writeback
        (
        instruction : std_logic_vector(31 downto 0)
    ) return std_logic is
        variable rd : std_logic_vector(4 downto 0);
        variable opcode : std_logic_vector(6 downto 0);
    begin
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


    function get_unit_selector_valid (
        instruction: std_logic_vector(31 downto 0);
        eu_busy: std_logic_vector(NUM_CORES downto 0);
        opcodes_supported: opcodes_supported_t(NUM_CORES downto 0)
    ) return std_logic is
        variable opcode : std_logic_vector(6 downto 0);
    begin
        opcode := instruction(6 downto 0);

        -- if (opcode = S_TYPE) and (mmu_fifo_full = '0') then
        --     return '1';
        -- end if;
        -- if pc = X"800105bc" then
        --     return '1';
        -- end if;

        -- if pc = X"800104e8" then
        --     return '1';
        -- end if;

        -- if pc = X"800104fc" then
        --     return '1';
        -- end if;

        -- if pc = X"80010500" then
        --     return '1';
        -- end if;

        -- if pc = X"80010504" then
        --     return '1';
        -- end if;


        for i in NUM_CORES downto 0 loop
            if opcodes_supported(i)(to_integer(unsigned(opcode))) = '1' then
                if eu_busy(i) = '0' then --(fifo_empty(i) = '1') or (fifo_full(i) = '0') then
                    return '1';
                end if;
            end if;
        end loop;
        return '0';
    end function;

    function get_unit_selector (
        instruction: std_logic_vector(31 downto 0);
        eu_busy : std_logic_vector(NUM_CORES downto 0);
        opcodes_supported: opcodes_supported_t(NUM_CORES downto 0)
    ) return integer is
    begin
        for i in 0 to NUM_CORES loop
            if opcodes_supported(i)(to_integer(unsigned(instruction(6 downto 0)))) = '1' then
                if eu_busy(i) = '0' then
                    return i;
                end if;
            end if;
        end loop;
        return NUM_CORES+1; --minidx;
    end function;

    function ready_for_dispatch (
        instruction : std_logic_vector(31 downto 0);
        rs1_lock_status, rs2_lock_status : std_logic
    ) return std_logic is
        variable rs2 : std_logic_vector(4 downto 0);
        variable opcode : std_logic_vector(6 downto 0);
    begin
        if (((requires_rs1(instruction) = '1') and (rs1_lock_status = '0')) or (requires_rs1(instruction) = '0'))
        and (((requires_rs2(instruction) = '1') and (rs2_lock_status = '0')) or (requires_rs2(instruction) = '0'))
        --and (get_unit_selector_valid(instruction) = '1') 
        then
            return '1';
        end if;
        return '0';
    end function;


    function requires_dispatch (
        instruction : std_logic_vector(31 downto 0)
    ) return std_logic is
        variable opcode : std_logic_vector(6 downto 0);
    begin
        opcode := instruction(6 downto 0);
        if (requires_writeback(instruction) = '1') or (opcode = S_TYPE) then
            return '1';
        end if;
        return '0';
    end function;


    -- we only update rat when:
    -- 1) requires writeback and 2) ready for dispatch
    function get_update_rat (
        -- instruction_stable : std_logic;
        instruction : std_logic_vector(31 downto 0);
        rs1_lock_status, rs2_lock_status : std_logic;
        -- register_allocation_table : rat_idx_t(REG_COUNT-1 downto 0);
        -- locks : std_logic_vector(127 downto 0);
        eu_busy : std_logic_vector(NUM_CORES downto 0);
        opcodes_supported: opcodes_supported_t(NUM_CORES downto 0)
    ) return std_logic is
        variable opcode : std_logic_vector(6 downto 0);
    begin
        -- if instruction_stable = '0' then
        --     return '0';
        -- end if;

        opcode := instruction(6 downto 0);
        if (requires_writeback(instruction) = '1') then -- if it needs to be written back, we need to wait for a free EU
            if is_all(get_eu_we(instruction, rs1_lock_status, rs2_lock_status,
            --register_allocation_table, locks, 
            eu_busy, opcodes_supported),'0') = false then
                return '1';
            end if;
            return '0';
        end if;
        return '0';
    end function;

    function get_eu_we (
        -- instruction_stable : std_logic;
        instruction : std_logic_vector(31 downto 0);
        rs1_lock_status, rs2_lock_status : std_logic;
        -- register_allocation_table : rat_idx_t(REG_COUNT-1 downto 0);
        -- locks : std_logic_vector(127 downto 0);
        eu_busy : std_logic_vector(NUM_CORES downto 0);
        opcodes_supported: opcodes_supported_t(NUM_CORES downto 0)
    ) return std_logic_vector is
        variable temp_eu_we : std_logic_vector(NUM_CORES downto 0) := (others => '0');
        variable funct7 : std_logic_vector(6 downto 0);
        variable funct3 : std_logic_vector(2 downto 0);
        variable rs1,rs2,rd : integer range 0 to 31;
        variable rs1_translated, rs2_translated : integer range 0 to 127;
        variable opcode : std_logic_vector(6 downto 0);

        variable reg_rs1, reg_rs2 : std_logic_vector(31 downto 0);

    begin
        -- if instruction_stable = '0' then
        --     return temp_eu_we;
        -- end if;

        funct7 := instruction(31 downto 25);
        rs2 := to_integer(unsigned(instruction(24 downto 20)));
        rs1 := to_integer(unsigned(instruction(19 downto 15)));
        funct3 := instruction(14 downto 12);
        rd := to_integer(unsigned(instruction(11 downto 7)));
        opcode := instruction(6 downto 0);
        
        -- rs1_translated := to_integer(unsigned(register_allocation_table(rs1)));
        -- rs2_translated := to_integer(unsigned(register_allocation_table(rs2)));

        if (requires_rs1(instruction) = '1') then
            -- if (locks(rs1_translated) = '1') then
            if rs1_lock_status = '1' then
                return temp_eu_we;
            end if;
        end if;

        if (requires_rs2(instruction) = '1') then
            -- if (locks(rs2_translated) = '1') then
            if rs2_lock_status = '1' then
                return temp_eu_we;
            end if;
        end if;

        if (requires_dispatch(instruction) = '0') then
            return temp_eu_we;
        end if;

        for i in 0 to NUM_CORES loop
            if eu_busy(i) = '0' then
                if opcodes_supported(i)(to_integer(unsigned(instruction(6 downto 0)))) = '1' then
                        temp_eu_we(i) := '1';
                        return temp_eu_we;
                end if;
            end if;
        end loop;
        return temp_eu_we; --minidx;
    end function;

    function get_next_pc (
        -- instruction_stable : std_logic;
        instruction, pc, reg_rs1, reg_rs2 : std_logic_vector(31 downto 0);
        rs1_lock_status, rs2_lock_status : std_logic;
        eu_busy : std_logic_vector(NUM_CORES downto 0);
        opcodes_supported: opcodes_supported_t(NUM_CORES downto 0)

        ) return pc_sel_t is --std_logic_vector is
        variable funct7 : std_logic_vector(6 downto 0);
        variable funct3 : std_logic_vector(2 downto 0);
        variable rs1,rs2,rd : integer range 0 to 31;
        variable rs1_translated, rs2_translated : integer range 0 to 127;
        variable opcode : std_logic_vector(6 downto 0);

        -- variable reg_rs1, reg_rs2 : std_logic_vector(31 downto 0);

    begin
        -- type pc_sel_t is (PC_ENTRY_POINT, PC_PLUS_ZERO, PC_PLUS_FOUR, PC_PLUS_IMM, RS1_PLUS_IMM);


        -- if instruction_stable = '0' then
        --     return PC_PLUS_ZERO; --return pc;
        -- end if;

        funct7 := instruction(31 downto 25);
        rs2 := to_integer(unsigned(instruction(24 downto 20)));
        rs1 := to_integer(unsigned(instruction(19 downto 15)));
        funct3 := instruction(14 downto 12);
        rd := to_integer(unsigned(instruction(11 downto 7)));
        opcode := instruction(6 downto 0);
        
        -- rs1_translated := to_integer(unsigned(register_allocation_table(rs1)));
        -- rs2_translated := to_integer(unsigned(register_allocation_table(rs2)));

        if (requires_rs1(instruction) = '1') then
            if rs1_lock_status = '1' then --(locks(rs1_translated) = '1') then
                return PC_PLUS_ZERO; --return pc;
            end if;
        end if;

        if (requires_rs2(instruction) = '1') then
            if rs2_lock_status = '1' then --(locks(rs2_translated) = '1') then
                return PC_PLUS_ZERO; --return pc;
            end if;
        end if;

        if (requires_dispatch(instruction) = '1') then -- if it needs to be dispatched, we need to wait for a free EU
            if is_all(get_eu_we(instruction, rs1_lock_status, rs2_lock_status, --register_allocation_table,locks,
            eu_busy,opcodes_supported),'0') = true then
                return PC_PLUS_ZERO; --return pc;
            end if;
        end if;


        -- reg_rs1 := registers(rs1_translated);
        -- reg_rs2 := registers(rs2_translated);

        case opcode is
            when S_TYPE | I_TYPE_LOAD | U_TYPE_LUI | U_TYPE_AUIPC | R_TYPE | I_TYPE =>
                --if ((to_integer(unsigned(eu_we)) /= 0) and (rd /= 0)) or (rd = 0) then
                    return PC_PLUS_FOUR; --return pc + X"00000004";
                -- else
                --     return PC_PLUS_ZERO; --return pc;
                -- end if;
            when J_TYPE_JAL =>
                -- if ((to_integer(unsigned(eu_we)) /= 0) and (rd /= 0)) or (rd = 0) then
                    return PC_PLUS_IMM; --return pc + decode_imm(instruction);
                -- else
                --     return PC_PLUS_ZERO; --return pc;
                -- end if;
            when J_TYPE_JALR =>
                -- if ((to_integer(unsigned(eu_we)) /= 0) and (rd /= 0)) or (rd = 0) then
                    return RS1_PLUS_IMM; --return (reg_rs1 + decode_imm(instruction)) and X"FFFFFFFE";
                -- else
                --     return PC_PLUS_ZERO; --return pc;
                -- end if;
            when B_TYPE =>
                case funct3 is
                    when "000" => -- BEQ
                        if signed(reg_rs1) = signed(reg_rs2) then
                            return PC_PLUS_IMM; --return pc + decode_imm(instruction);
                        else
                            return PC_PLUS_FOUR; --return pc + X"00000004";
                        end if;
                    when "001" => -- BNE
                        if signed(reg_rs1) /= signed(reg_rs2) then
                            return PC_PLUS_IMM; --return pc + decode_imm(instruction);
                        else
                            return PC_PLUS_FOUR; --return pc + X"00000004";
                        end if;
                    when "100" => -- BLT
                        if signed(reg_rs1) < signed(reg_rs2) then
                            return PC_PLUS_IMM; --return pc + decode_imm(instruction);
                        else
                            return PC_PLUS_FOUR; --return pc + X"00000004";
                        end if;
                    when "101" => -- BGE
                        if signed(reg_rs1) >= signed(reg_rs2) then
                            return PC_PLUS_IMM; --return pc + decode_imm(instruction);
                        else
                            return PC_PLUS_FOUR; --return pc + X"00000004";
                        end if;
                    when "110" => -- BLTU
                        if unsigned(reg_rs1) < unsigned(reg_rs2) then
                            return PC_PLUS_IMM; --return pc + decode_imm(instruction);
                        else
                            return PC_PLUS_FOUR; --return pc + X"00000004";
                        end if;
                    when "111" => -- BGEU
                        if unsigned(reg_rs1) >= unsigned(reg_rs2) then
                            return PC_PLUS_IMM; --return pc + decode_imm(instruction);
                        else
                            return PC_PLUS_FOUR; --return pc + X"00000004";
                        end if;
                    when others =>
                        return PC_ENTRY_POINT; --entry_point; -- error
                end case;
            when others =>
                return PC_ENTRY_POINT; --entry_point; -- error
        end case;
        return PC_PLUS_ZERO; --return pc;
    end function;




    function DoShift (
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

    function is_all(vec : std_logic_vector; val : std_logic) return boolean is
        constant all_bits : std_logic_vector(vec'range) := (others => val);
      begin
        return vec = all_bits;
      end function;

    function is_all_equal(vec : std_logic_vector) return boolean is
    constant all_bits : std_logic_vector(vec'range) := (others => vec(0));
    begin
    return vec = all_bits;
    end function;

    function indexToArray (
        idx, maxidx : integer
    ) return std_logic_vector is
        variable res : std_logic_vector(maxidx downto 0);
    begin
        res := (others => '0');
        res(idx) := '1';
        return res;
    end function;

  end package body;