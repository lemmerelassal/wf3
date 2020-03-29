library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use IEEE.std_logic_unsigned.all;


use IEEE.math_real."ceil";
use IEEE.math_real."log2";

library work;
use work.mylibrary.all;

entity pccalc is
  Port (
      instruction, pc, reg_rs1, reg_rs2 : in std_logic_vector(31 downto 0);
      n_pc : out std_logic_vector(31 downto 0)
  );
end pccalc;

architecture behavioural of pccalc is

    type word_t is array (natural range <>) of std_logic_vector(31 downto 0);
    signal next_pc : word_t(127 downto 0);
    signal imm_b, imm_j, imm_jalr : std_logic_vector(31 downto 0);

begin


    n_pc <= next_pc(to_integer(unsigned(instruction(6 downto 0))));
    
    decode_store: process(pc, reg_rs1, reg_rs2, instruction, imm_b, imm_jalr, imm_j)
    begin
        next_pc <= (others => pc);

        next_pc(to_integer(unsigned(S_TYPE))) <= pc + X"00000004";
        next_pc(to_integer(unsigned(I_TYPE_LOAD))) <= pc + X"00000004";
        next_pc(to_integer(unsigned(U_TYPE_LUI))) <= pc + X"00000004";
        next_pc(to_integer(unsigned(U_TYPE_AUIPC))) <= pc + X"00000004";

        imm_j(31 downto 20) <= (others => instruction(31));
        imm_j(19 downto 12) <= instruction(19 downto 12);
        imm_j(11) <= instruction(20);
        imm_j(10 downto 5) <= instruction(30 downto 25);
        imm_j(4 downto 1) <= instruction(24 downto 21);
        imm_j(0) <= '0';
        next_pc(to_integer(unsigned(J_TYPE_JAL))) <= pc + decode_imm(instruction); --imm_j;

        imm_jalr <= (others => '0');
        imm_jalr(11 downto 0) <= instruction(31 downto 20);
        next_pc(to_integer(unsigned(J_TYPE_JALR))) <= (decode_imm(instruction) + reg_rs1) and X"FFFFFFFE"; --(imm_jalr + reg_rs1) and X"FFFFFFFE";

        next_pc(to_integer(unsigned(R_TYPE))) <= pc + X"00000004";
        next_pc(to_integer(unsigned(I_TYPE))) <= pc + X"00000004";


        imm_b(31 downto 12) <= (others => instruction(31));
        imm_b(11) <= instruction(7);
        imm_b(10 downto 5) <= instruction(30 downto 25);
        imm_b(4 downto 1) <= instruction(11 downto 8);
        imm_b(0) <= '0';

        next_pc(to_integer(unsigned(B_TYPE))) <= pc + X"00000004";
        case instruction(14 downto 12) is
            when "000" => -- BEQ
                if signed(reg_rs1) = signed(reg_rs2) then
                    next_pc(to_integer(unsigned(B_TYPE))) <= pc + imm_b;
                end if;
            when "001" => -- BNE
                if signed(reg_rs1) /= signed(reg_rs2) then
                    next_pc(to_integer(unsigned(B_TYPE))) <= pc + imm_b;
                end if;
            when "100" => -- BLT
                if signed(reg_rs1) < signed(reg_rs2) then
                    next_pc(to_integer(unsigned(B_TYPE))) <= pc + imm_b;
                end if;
            when "101" => -- BGE
                if signed(reg_rs1) >= signed(reg_rs2) then
                    next_pc(to_integer(unsigned(B_TYPE))) <= pc + imm_b;
                end if;
            when "110" => -- BLTU
                if unsigned(reg_rs1) < unsigned(reg_rs2) then
                    next_pc(to_integer(unsigned(B_TYPE))) <= pc + imm_b;
                end if;
            when "111" => -- BGEU
                if unsigned(reg_rs1) >= unsigned(reg_rs2) then
                    next_pc(to_integer(unsigned(B_TYPE))) <= pc + imm_b;
                end if;
            when others =>
        end case;
    end process;

end behavioural;