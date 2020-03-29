library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use IEEE.std_logic_unsigned.all;


use IEEE.math_real."ceil";
use IEEE.math_real."log2";

library work;
use work.mylibrary.all;

entity alu is
  Port (
      rst, clk, slow_clk, we, re: in std_logic;
      rd : in std_logic_vector(6 downto 0);
      instruction, pc, reg_rs1, reg_rs2 : in std_logic_vector(31 downto 0);

      wb_wdata : out std_logic_vector(31 downto 0);
      wb_addr : out std_logic_vector(6 downto 0);

      initialized, full, empty : out std_logic
  );
end alu;

architecture behavioural of alu is
    signal result, pc_fast, reg_rs1_fast, reg_rs2_fast, instruction_fast, pc_slow, reg_rs1_slow, reg_rs2_slow, instruction_slow : std_logic_vector(31 downto 0);
    signal instruction_valid_fast, ctwb_fast, cti_fast, instruction_valid_slow, ctwb_slow, cti_slow, cto_slow : std_logic;
    signal rd_fast, rd_slow : std_logic_vector(6 downto 0);

begin

    wb_addr <= rd_slow;


    process(rst,clk)
    begin
        if rst = '1' then
            reg_rs1_fast <= (others => '0');
            reg_rs2_fast <= (others => '0');
            rd_fast <= (others => '1');
            pc_fast <= (others => '0');
            instruction_fast <= (others => '0');
            instruction_valid_fast <= '0';
            ctwb_fast <= '0';
            cti_fast <= '0';
        elsif rising_edge(clk) then
            if re = '1' then
                ctwb_fast <= ctwb_slow;
            end if;

            if we = '1' then
                reg_rs1_fast <= reg_rs1;
                reg_rs2_fast <= reg_rs2;
                rd_fast <= rd;
                pc_fast <= pc;
                instruction_fast <= instruction;
                instruction_valid_fast <= '1';
                if cti_fast = cti_slow then
                    cti_fast <= not cti_fast;
                end if;
            end if;
        end if;
    end process;


    process(rst,slow_clk)
    begin
    
        if (rst = '1') then

            cti_slow <= '0';
            cto_slow <= '0';
            ctwb_slow <= '0';
            instruction_valid_slow <= '0';
            reg_rs1_slow <= (others => '0');
            reg_rs2_slow <= (others => '0');
            rd_slow <= (others => '0');
            pc_slow <= (others => '0');
            instruction_slow <= (others => '0');
            wb_wdata <= (others => '0');

        elsif rising_edge(slow_clk) then

            cti_slow <= cti_fast;
            cto_slow <= cti_slow;
            ctwb_slow <= cto_slow;
            reg_rs1_slow <= reg_rs1_fast;
            reg_rs2_slow <= reg_rs2_fast;
            rd_slow <= rd_fast;
            pc_slow <= pc_fast;
            instruction_slow <= instruction_fast;
            instruction_valid_slow <= instruction_valid_fast;
            wb_wdata <= result;

        end if;
    end process;


    process(cti_fast, cti_slow, cto_slow, ctwb_slow, ctwb_fast, we)
    begin
        empty <= '1';
        if (ctwb_slow /= ctwb_fast) then
            empty <= '0';
        end if;

        full <= '1';
        if is_all_equal(cti_fast & cti_slow & cto_slow & ctwb_slow & ctwb_fast) and (we = '0') then
            full <= '0';
        end if;
    end process;


    process(instruction_slow, reg_rs1_slow, reg_rs2_slow, rd_slow, pc_slow)
        variable funct7 : std_logic_vector(6 downto 0);
        variable funct3 : std_logic_vector(2 downto 0);
        variable rs1,rs2,rd : std_logic_vector(4 downto 0);
        variable opcode : std_logic_vector(6 downto 0);
        variable imm : std_logic_vector(31 downto 0);
    begin
            
        funct7 := instruction_slow(31 downto 25);
        rs2 := instruction_slow(24 downto 20);
        rs1 := instruction_slow(19 downto 15);
        funct3 := instruction_slow(14 downto 12);
        rd := instruction_slow(11 downto 7);
        opcode := instruction_slow(6 downto 0);
        imm := decode_imm(instruction_slow);


        case opcode is
            when R_TYPE =>
            --     result <= decode_r_type(funct3, funct7, reg_rs1_slow, reg_rs2_slow);
            case funct3 is
                when "000" =>
                    case funct7 is
                        when "0000000" => -- ADD
                            result <= reg_rs1_slow + reg_rs2_slow;
    
                        when "0100000" => -- SUB
                            result <= reg_rs1_slow - reg_rs2_slow;
    
                        when others =>
                            result <= bad_instr_result; -- decode_error(to_integer(unsigned(R_TYPE))) <= '1';
                    end case;
    
                when "001" => -- SLL
                    result <=  DoShift(reg_rs1_slow, to_integer(unsigned(reg_rs2_slow(4 downto 0))), false, true);
                    
                when "010" => -- SLT
                    if signed(reg_rs1_slow) < signed(reg_rs2_slow) then
                        result <= X"00000001";
                    else
                        result <= (others => '0');
                    end if;
    
                when "011" => -- SLTU
                    if unsigned(reg_rs1_slow) < unsigned(reg_rs2_slow) then
                        result <= X"00000001";
                    else
                        result <= (others => '0');
                    end if;
    
                when "100" => -- XOR
                    result <= reg_rs1_slow xor reg_rs2_slow;
    
                when "101" =>        
                    case funct7 is
                        when "0000000" => -- SRL        
                            result <=  DoShift(reg_rs1_slow, to_integer(unsigned(reg_rs2_slow(4 downto 0))), false, false);
    
                        when "0100000" => -- SRA
                            result <=  DoShift(reg_rs1_slow, to_integer(unsigned(reg_rs2_slow(4 downto 0))), true, false);
    
                        when others =>
                            result <= bad_instr_result; -- decode_error(to_integer(unsigned(R_TYPE))) <= '1';
                    end case;
    
                when "110" => -- OR
                    result <= reg_rs1_slow or reg_rs2_slow;
    
                when "111" => -- AND
                    result <= reg_rs1_slow and reg_rs2_slow;
                when others =>
                    result <= bad_instr_result; -- decode_error(to_integer(unsigned(R_TYPE))) <= '1';
            end case;
            when I_TYPE =>
                --result <= decode_i_type(funct3, funct7, reg_rs1_slow, decode_imm(instruction_slow));
                case funct3 is
                    when "000" => -- ADDI
                        result <= reg_rs1_slow + imm;
            
                    when "001" =>
                        case funct7 is
                            when "0000000" => -- SLLI
                                result <=  DoShift(reg_rs1_slow, to_integer(unsigned(imm(4 downto 0))), false, true);
            
                            when others =>
                                result <= bad_instr_result; -- decode_error(to_integer(unsigned(I_TYPE))) <= '1';
                        end case;
                    when "010" => -- SLTI
                        if signed(reg_rs1_slow) < signed(imm) then
                            result <= X"00000001";
                        else
                            result <= (others => '0');
                        end if;
            
                    when "011" => -- SLTIU
                        if unsigned(reg_rs1_slow) < unsigned(imm) then
                            result <= X"00000001";
                        else
                            result <= (others => '0');
                        end if;
            
                    when "100" => -- XORI
                        result <= reg_rs1_slow xor imm;
            
                    when "101" =>
                        case funct7 is
                            when "0000000" => -- SRLI
                                result <=  DoShift(reg_rs1_slow, to_integer(unsigned(imm(4 downto 0))), false, false);
            
                            when "0100000" => -- SRAI
                                result <=  DoShift(reg_rs1_slow, to_integer(unsigned(imm(4 downto 0))), true, false);
            
                            when others =>
                                result <= bad_instr_result; -- decode_error(to_integer(unsigned(I_TYPE))) <= '1';
                        end case;
                    when "110" => -- ORI
                        result <= reg_rs1_slow or imm;
            
                    when "111" => -- ANDI
                        result <= reg_rs1_slow and imm;
            
                    when others =>
                        result <= bad_instr_result; -- decode_error(to_integer(unsigned(I_TYPE))) <= '1';
            
                end case;

            when U_TYPE_LUI =>
                result <= decode_imm(instruction_slow);

            when U_TYPE_AUIPC =>
                result <= decode_imm(instruction_slow) + pc_slow;

            when J_TYPE_JAL | J_TYPE_JALR =>
                result <= pc_slow + X"00000004";
            when others =>
                result <= bad_instr_result;
        end case;
    end process;


end behavioural;