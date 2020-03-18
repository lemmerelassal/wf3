library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
--use IEEE.std_logic_unsigned.all;
use IEEE.NUMERIC_STD.ALL;
use IEEE.std_logic_unsigned.all;


package mylibrary is
    constant NUM_CORES: integer := 4;
    constant entry_point : std_logic_vector(31 downto 0) := X"80010000";
    constant NUM_REGS: integer := 128;
    constant REG_COUNT: integer := 32; -- this is the number of addressable registers in RV32I
    constant FIFO_DEPTH: integer := 1024;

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

    impure function decode_imm (instruction : std_logic_vector(31 downto 0)) return std_logic_vector;

    impure function do_enqueue (instruction : std_logic_vector(31 downto 0)) return std_logic;

    impure function use_rs1 (instruction : std_logic_vector(31 downto 0)) return std_logic;

    impure function use_rs2 (instruction : std_logic_vector(31 downto 0)) return std_logic;

    impure function use_rd (instruction : std_logic_vector(31 downto 0)) return std_logic;

    impure function get_unit_selector_valid (
        instruction: std_logic_vector(31 downto 0);
        fifo_full: std_logic_vector(NUM_CORES-1 downto 0)
    ) return std_logic;

    impure function ready_for_dispatch (
        instruction : std_logic_vector(31 downto 0);
        rs1_lock_status, rs2_lock_status : std_logic
    ) return std_logic;


    impure function get_next_pc (instruction, pc, reg_rs1, reg_rs2 : std_logic_vector(31 downto 0)) return std_logic_vector;

    impure function get_unit_selector (
        instruction: std_logic_vector(31 downto 0);
        fifo_full : std_logic_vector(NUM_CORES-1 downto 0) --;
        --opcodes_supported: opcodes_supported_t(NUM_CORES-1 downto 0)
    ) return integer;


    impure function DoShift (
        value : std_logic_vector(31 downto 0); 
        shamt : integer range 0 to 31;
        arithmetic_shift : boolean; 
        shleft : boolean
    ) return std_logic_vector;

    function is_all(vec : std_logic_vector; val : std_logic) return boolean;
     
  end mylibrary;


  package body mylibrary is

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


    impure function do_enqueue (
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
            when S_TYPE | I_TYPE_LOAD | I_TYPE | U_TYPE_LUI | U_TYPE_AUIPC | J_TYPE_JAL | J_TYPE_JALR | R_TYPE =>
                if (rd = "0000000") and (opcode /= S_TYPE) then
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

    impure function use_rd (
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


    impure function get_unit_selector_valid (
        instruction: std_logic_vector(31 downto 0);
        fifo_full: std_logic_vector(NUM_CORES-1 downto 0) --;
        --opcodes_supported: opcodes_supported_t(NUM_CORES-1 downto 0)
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


        for i in NUM_CORES-1 downto 0 loop
            if opcodes_supported(i)(to_integer(unsigned(opcode))) = '1' then
                if fifo_full(i) = '0' then --(fifo_empty(i) = '1') or (fifo_full(i) = '0') then
                    return '1';
                end if;
            end if;
        end loop;
        return '0';
    end function;

    impure function ready_for_dispatch (
        instruction : std_logic_vector(31 downto 0);
        rs1_lock_status, rs2_lock_status : std_logic
    ) return std_logic is
        variable rs2 : std_logic_vector(4 downto 0);
        variable opcode : std_logic_vector(6 downto 0);
    begin
        if (((use_rs1(instruction) = '1') and (rs1_lock_status = '0')) or (use_rs1(instruction) = '0'))
        and (((use_rs2(instruction) = '1') and (rs2_lock_status = '0')) or (use_rs2(instruction) = '0'))
        --and (get_unit_selector_valid(instruction) = '1') 
        then
            return '1';
        end if;
        return '0';
    end function;


    impure function get_next_pc (
        instruction, pc, reg_rs1, reg_rs2 : std_logic_vector(31 downto 0)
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
                        else
                            return pc + X"00000004";
                        end if;
                    when "001" => -- BNE
                        if signed(reg_rs1) /= signed(reg_rs2) then
                            return pc + decode_imm(instruction);
                        else
                            return pc + X"00000004";
                        end if;
                    when "100" => -- BLT
                        if signed(reg_rs1) < signed(reg_rs2) then
                            return pc + decode_imm(instruction);
                        else
                            return pc + X"00000004";
                        end if;
                    when "101" => -- BGE
                        if signed(reg_rs1) >= signed(reg_rs2) then
                            return pc + decode_imm(instruction);
                        else
                            return pc + X"00000004";
                        end if;
                    when "110" => -- BLTU
                        if unsigned(reg_rs1) < unsigned(reg_rs2) then
                            return pc + decode_imm(instruction);
                        else
                            return pc + X"00000004";
                        end if;
                    when "111" => -- BGEU
                        if unsigned(reg_rs1) >= unsigned(reg_rs2) then
                            return pc + decode_imm(instruction);
                        else
                            return pc + X"00000004";
                        end if;
                    when others =>
                        return entry_point; -- error
                end case;
            when others =>
                return entry_point; -- error
        end case;
        return pc;
    end function;


    impure function get_unit_selector (
        instruction: std_logic_vector(31 downto 0);
        fifo_full : std_logic_vector(NUM_CORES-1 downto 0) --;
        --opcodes_supported: opcodes_supported_t(NUM_CORES-1 downto 0)
    ) return integer is
        variable minsize, minidx : integer := 0;
        variable mininitialized : boolean := false;
    begin
        --if get_unit_selector_valid(instruction, fifo_full) = '1' then
            for i in 0 to NUM_CORES-1 loop
                if opcodes_supported(i)(to_integer(unsigned(instruction(6 downto 0)))) = '1' then
                    if fifo_full(i) = '0' then
                        return i;
                    end if;

                    -- if fifo_empty(i) = '1' then -- take first empty one
                    --     return i;
                    -- end if;
                    -- if fifo_full(i) = '0' then
                    --     if mininitialized = false then
                    --         minsize := to_integer(unsigned(fifo_fill_size(i)));
                    --     elsif to_integer(unsigned(fifo_fill_size(i))) < minsize then -- take the one that's least full
                    --         minidx := i;
                    --         minsize := to_integer(unsigned(fifo_fill_size(i)));
                    --     end if;
                    -- end if;
                end if;
            end loop;
        --end if;
        return NUM_CORES; --minidx;
    end function;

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

    function is_all(vec : std_logic_vector; val : std_logic) return boolean is
        constant all_bits : std_logic_vector(vec'range) := (others => val);
      begin
        return vec = all_bits;
      end function;

  end package body;