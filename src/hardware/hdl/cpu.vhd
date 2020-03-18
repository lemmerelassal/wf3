library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use IEEE.std_logic_unsigned.all;
use IEEE.math_real."ceil";
use IEEE.math_real."log2";
use ieee.std_logic_textio.all; -- for reporting

entity cpu is
    generic (
        entry_point : std_logic_vector(31 downto 0) := X"80010000";
        NUM_CORES: integer := 4;
        NUM_REGS: integer := 128;
        REG_COUNT: integer := 32; -- this is the number of addressable registers in RV32I
        FIFO_DEPTH: integer := 1024
        );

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

    signal eu_fifo_full, eu_fifo_we : std_logic_vector(NUM_CORES-1 downto 0);

    signal eu_wb_we, eu_wb_we_r0, eu_wb_we_r1, eu_wb_we_final : std_logic_vector(NUM_CORES downto 0);

    signal opcode : std_logic_vector(6 downto 0);
    signal instruction, reg_rs1, reg_rs2 : std_logic_vector(31 downto 0);

    signal rs1_lock_status, rs2_lock_status, update_rat : std_logic;
    signal pc, n_pc : std_logic_vector(31 downto 0);
    signal rs1, rs2, rd : integer range 0 to REG_COUNT-1;
    signal funct3 : std_logic_vector(2 downto 0);


    

    type state_t is (INIT, EXECUTE, EXTRA_CYCLE, PANIC);
    attribute syn_enum_encoding : string; attribute syn_enum_encoding of state_t : type is "onehot";
    signal state, n_state : state_t;

    signal set_instruction, awaiting_writeback : std_logic;

    
    signal selected : std_logic_vector(127 downto 0) := (others => '0');


    type word_t is array (natural range <>) of std_logic_vector(31 downto 0);
    
    signal i_inst_addr: std_logic_vector(31 downto 0);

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




-- New design


    type instruction_entry_t is array (natural range <>) of std_logic_vector(162 downto 0);


-- integrated regfile
-- Registers
type lock_t is array (natural range <>) of integer range 0 to NUM_CORES;
type eu_wb_addr_t is array (natural range <>) of integer range 0 to NUM_REGS-1;

signal registers : word_t(NUM_REGS-1 downto 0) := (others => (others => '0'));
signal locks : std_logic_vector(NUM_REGS-1 downto 0) := (others => '0'); --lock_t(NUM_REGS-1 downto 0) := (others => 0); -- unlocked by default
signal eu_wb_data: word_t(NUM_CORES downto 0) := (others => (others => '0'));
signal eu_clk: std_logic_vector(NUM_CORES-1 downto 0);

type INT_ARRAY is array (natural range <>) of integer;
type rat_idx_t is array(natural range <>) of std_logic_vector(integer(ceil(log2(real(NUM_REGS-1))))-1 downto 0);
signal eu_wb_addr, eu_wb_addr_r : rat_idx_t(NUM_CORES downto 0) := (others => (others => '0'));


signal eu_rd : rat_idx_t(NUM_CORES-1 downto 0);
signal rat_index : std_logic_vector(integer(ceil(log2(real(NUM_REGS-1))))-1 downto 0) := (others => '0');

signal eu_result, eu_reg_rs1, eu_reg_rs2, eu_pc, eu_instruction : word_t(NUM_CORES-1 downto 0);

signal eu_wb_data_r : word_t(NUM_CORES downto 0);
signal eu_instruction_valid : std_logic_vector(NUM_CORES-1 downto 0);

--attribute syn_ramstyle : string;
--    attribute syn_ramstyle of registers : signal is "rw_check";


--attribute noprune: boolean; attribute noprune of data_in_r: signal is true;


--  eu_instruction_input(to_integer(unsigned(opcode))) <= rat_index & rf_rdata_rs1 & rf_rdata_rs2 & pc & instruction;


signal translated_rs1, translated_rs2 : std_logic_vector(integer(ceil(log2(real(NUM_REGS-1))))-1 downto 0);

signal register_allocation_table : rat_idx_t(REG_COUNT-1 downto 0); -- 32 entries containing addresses to 128 registers

signal core_toggle_in, core_toggle_out, core_toggle_out_r : std_logic_vector(NUM_CORES-1 downto 0);

signal requires_rs1, requires_rs2, do_writeback : std_logic;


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

type mmu_state_t is (FETCH_FROM_FIFO, EXECUTE, WRITEBACK);
signal mmu_state, n_mmu_state : mmu_state_t;
signal mmu_fifo_re, mmu_fifo_empty, mmu_fifo_full, mmu_fifo_we, mmu_wb_we : std_logic;
signal mmu_fifo_wdata, mmu_fifo_rdata : std_logic_vector(134 downto 0);

signal rdy_for_dispatch, unit_selector_valid : std_logic;

signal mmu_instruction, mmu_pc, imm_mmu : std_logic_vector(31 downto 0);
signal mmu_opcode : std_logic_vector(6 downto 0);
signal mmu_funct3 : std_logic_vector(2 downto 0);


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

signal rat_index_fifo_din, rat_index_fifo_dout : std_logic_vector(6 downto 0);
signal rat_index_fifo_wr_en, rat_index_fifo_rd_en, rat_index_fifo_full, rat_index_fifo_empty, rat_index_fifo_initialized : std_logic;

signal rat_index_state, n_rat_index_state : std_logic_vector(7 downto 0) := (others => '0');

-- ILA

    component ila_0 PORT (
      clk : in std_logic;
      probe0 : in std_logic_vector(127 downto 0);
      probe1 : in std_logic;
      probe2, probe3, probe4 : in std_logic_vector(31 downto 0);
      probe5 : in std_logic_vector(NUM_CORES-1 downto 0);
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

signal wb_fifo_0_rd_en : std_logic := '0';
signal wb_fifo_0_dout : STD_LOGIC_VECTOR(38 downto 0);

type wb_fifo_data_t is array (natural range <>) of std_logic_vector(38 downto 0);
signal eu_wb_fifo_empty, eu_wb_fifo_re, eu_wb_fifo_full : std_logic_vector(NUM_CORES downto 0);
signal eu_wb_fifo_din, eu_wb_fifo_dout : wb_fifo_data_t(NUM_CORES downto 0);
signal mmu_wb_fifo_din : std_logic_vector(38 downto 0);


function is_all(vec : std_logic_vector; val : std_logic) return boolean is
    constant all_bits : std_logic_vector(vec'range) := (others => val);
  begin
    return vec = all_bits;
  end function;

-- writeback state machine

-- type wb_state_t is (IDLE, EXECUTE, WRITEBACK);
signal wb_state, n_wb_state : integer range 0 to 31 := 6;

signal set_eu_wb_fifo_empty_r, eu_wb_fifo_rst : std_logic;
signal eu_wb_fifo_empty_r : std_logic_vector(NUM_CORES downto 0);
signal registerfile_wb_waddr: std_logic_vector(integer(ceil(log2(real(NUM_REGS-1))))-1 downto 0);
signal registerfile_wb_we : std_logic;
signal registerfile_wb_wdata : std_logic_vector(31 downto 0);
signal fifos_initialized : std_logic;

begin

    i_ila_0: ila_0 PORT MAP(
        clk => clk,
        probe0 => (others => '0'),
        probe1 => slow_clk,
        probe2 => inst_rdata, probe3 => pc, probe4 => n_pc,
        probe5 => (others => '0'), --eu_wb_we,
        probe6 => mmu_fifo_we, probe7 => mmu_fifo_re, probe8 => mmu_fifo_full, probe9 => update_rat,
        probe10 => (others => '0'),--data_addr,
        probe11 => rst, probe12 => eu_fifo_we(0), probe13 => data_rdy, probe14 => data_wack
    );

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


    unit_selector_valid <= get_unit_selector_valid(inst_rdata, eu_fifo_full);
    rdy_for_dispatch <=  ready_for_dispatch(inst_rdata, rs1_lock_status, rs2_lock_status);
    requires_rs1 <= use_rs1(inst_rdata);
    requires_rs2 <= use_rs2(inst_rdata);
    do_writeback <= use_rd(inst_rdata);

    inst_addr <= pc; --i_inst_addr;
    
    rs2 <= to_integer(unsigned(inst_rdata(24 downto 20)));
    rs1 <= to_integer(unsigned(inst_rdata(19 downto 15)));
    rd <= to_integer(unsigned(inst_rdata(11 downto 7)));
    opcode <= inst_rdata(6 downto 0);

    funct3 <= inst_rdata(14 downto 12);


    inst_width <= "10";


    fsm: process(rat_index_fifo_initialized, fifos_initialized, state, pc, opcode, rs1_lock_status, rs2_lock_status, reg_rs1,reg_rs2, inst_rdata, do_writeback, locks, mmu_fifo_full, eu_fifo_full, funct3)
    begin
        n_state <= state;
        n_pc <= pc;
        set_instruction <= '0';
        inst_re <= '0';
        err <= '0';

        update_rat <= '0';
        eu_fifo_we <= (others => '0');

        i_inst_addr <= pc;
        mmu_fifo_we <= '0';


        case state is
            when INIT =>
                n_pc <= entry_point;
                i_inst_addr <= entry_point;
                if (rat_index_fifo_initialized = '1') and (is_all(eu_wb_fifo_full,'1') = false) and (fifos_initialized = '1') then
                    n_state <= EXECUTE;
                end if;
            when EXECUTE =>
                if ((locks(to_integer(unsigned(register_allocation_table(rd)))) = '0') and (do_writeback = '1')) or (do_writeback = '0') then
                    case opcode is
                        when S_TYPE | I_TYPE_LOAD =>
                            -- requirements:
                            -- 1) reg_rs1
                            -- 2) reg_rs2
                            if (mmu_fifo_full = '0') and (ready_for_dispatch(inst_rdata, rs1_lock_status, rs2_lock_status) = '1') then
                                mmu_fifo_we <= '1';
                                n_pc <= pc + X"00000004";
                                i_inst_addr <= pc + X"00000004";
                                update_rat <= do_writeback;
                            end if;

                        when U_TYPE_LUI | U_TYPE_AUIPC | R_TYPE | I_TYPE =>
                            -- requirements:
                            -- 1) free execution unit
                            -- 2) reg_rs1
                            -- 3) optional reg_rs2
                            if (ready_for_dispatch(inst_rdata, rs1_lock_status, rs2_lock_status) = '1') and (get_unit_selector_valid(inst_rdata, eu_fifo_full) = '1') then
                                eu_fifo_we(get_unit_selector(inst_rdata, eu_fifo_full)) <= do_writeback; --do_enqueue(inst_rdata);
                                n_pc <= pc + X"00000004";
                                i_inst_addr <= pc + X"00000004";
                                update_rat <= do_writeback;
                            end if;

                        when J_TYPE_JAL =>
                            -- requirements:
                            -- 1) free execution unit
                            -- 2) extra cycle
                            if (get_unit_selector_valid(inst_rdata, eu_fifo_full) = '1') then
                                eu_fifo_we(get_unit_selector(inst_rdata, eu_fifo_full)) <= do_writeback; --do_enqueue(inst_rdata);
                                n_pc <= pc + decode_imm(inst_rdata);
                                i_inst_addr <= pc + decode_imm(inst_rdata);
                                n_state <= EXTRA_CYCLE;
                                update_rat <= do_writeback;
                            end if;

                        when J_TYPE_JALR =>
                            -- requirements:
                            -- 1) reg_rs1
                            -- 2) free execution unit
                            -- 3) extra cycle
                            if (ready_for_dispatch(inst_rdata, rs1_lock_status, rs2_lock_status) = '1') and (get_unit_selector_valid(inst_rdata, eu_fifo_full) = '1') then
                                eu_fifo_we(get_unit_selector(inst_rdata, eu_fifo_full)) <= do_writeback; --do_enqueue(inst_rdata);
                                n_pc <= (reg_rs1 + decode_imm(inst_rdata)) and X"FFFFFFFE";
                                i_inst_addr <= (reg_rs1 + decode_imm(inst_rdata)) and X"FFFFFFFE";
                                n_state <= EXTRA_CYCLE;
                                update_rat <= do_writeback;
                            end if;

                        when B_TYPE =>
                            -- requirements:
                            -- 1) reg_rs1
                            -- 2) reg_rs2
                            -- 3) extra cycle
                            if (ready_for_dispatch(inst_rdata, rs1_lock_status, rs2_lock_status) = '1') then
                                n_pc <= pc + X"00000004";
                                i_inst_addr <= pc + X"00000004";
                                n_state <= EXTRA_CYCLE;

                                case funct3 is
                                    when "000" => -- BEQ
                                        if signed(reg_rs1) = signed(reg_rs2) then
                                            n_pc <= pc + decode_imm(inst_rdata);
                                            i_inst_addr <= pc + decode_imm(inst_rdata);
                                        end if;
                                    when "001" => -- BNE
                                        if signed(reg_rs1) /= signed(reg_rs2) then
                                            n_pc <= pc + decode_imm(inst_rdata);
                                            i_inst_addr <= pc + decode_imm(inst_rdata);
                                        end if;
                                    when "100" => -- BLT
                                        if signed(reg_rs1) < signed(reg_rs2) then
                                            n_pc <= pc + decode_imm(inst_rdata);
                                            i_inst_addr <= pc + decode_imm(inst_rdata);
                                        end if;
                                    when "101" => -- BGE
                                        if signed(reg_rs1) >= signed(reg_rs2) then
                                            n_pc <= pc + decode_imm(inst_rdata);
                                            i_inst_addr <= pc + decode_imm(inst_rdata);
                                        end if;
                                    when "110" => -- BLTU
                                        if unsigned(reg_rs1) < unsigned(reg_rs2) then
                                            n_pc <= pc + decode_imm(inst_rdata);
                                            i_inst_addr <= pc + decode_imm(inst_rdata);
                                        end if;
                                    when "111" => -- BGEU
                                        if unsigned(reg_rs1) >= unsigned(reg_rs2) then
                                            n_pc <= pc + decode_imm(inst_rdata);
                                            i_inst_addr <= pc + decode_imm(inst_rdata);
                                        end if;
                                    when others => -- not synthesised
                                        n_state <= PANIC; -- error
                                end case;
                            end if;
                        when others => -- not synthesised
                            n_state <= PANIC; -- error
                    end case;
                end if;
            when EXTRA_CYCLE =>
                n_state <= EXECUTE;


            
            -- when EXECUTE =>
            --     --if (locks(to_integer(unsigned(rat_index_fifo_dout))) = 0) then
            --     if ((locks(to_integer(unsigned(register_allocation_table(rd)))) = 0) and (do_writeback = '1')) or 
            --     (do_writeback = '0') then
            --         if (ready_for_dispatch(inst_rdata, rs1_lock_status, rs2_lock_status) = '1') and ((get_unit_selector_valid(instruction, fifo_full) = '1') or (((opcode = S_TYPE) or (opcode = I_TYPE_LOAD)) and (mmu_fifo_full = '0'))) then
            --             --if (get_unit_selector_valid(inst_rdata) = '1') then
            --                 n_pc <= get_next_pc(inst_rdata, pc, reg_rs1, reg_rs2); --i_n_pc; 


            --                 update_rat <= do_writeback;
            --                 n_state <= FETCH_INSTRUCTION;
            --                 fifo_we(get_unit_selector(inst_rdata, fifo_full)) <= do_enqueue(inst_rdata);
            --             --end if;
            --         end if;
            --     end if;

            when PANIC =>
                err <= '1';
            when others =>
                n_state <= INIT;
        end case;
    end process;

    




    translated_rs1 <= register_allocation_table(rs1);
    translated_rs2 <= register_allocation_table(rs2);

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
            if locks(i) /= '0' then
                rs1_lock_status <= '1';
            end if;
        end if;

        if (rs2 /= 0) and (register_allocation_table(rs2) = i) then
            reg_rs2 <= registers(i);
            if locks(i) /= '0' then
                rs2_lock_status <= '1';
            end if;
        end if;
    end loop;
end process;

process(eu_wb_fifo_empty, wb_state)
begin
    set_eu_wb_fifo_empty_r <= '0';
    registerfile_wb_we <= '0';
    registerfile_wb_wdata <= (others => '0');
    registerfile_wb_waddr <= (others => '0');
    eu_wb_fifo_rst <= '0';
    eu_wb_fifo_re <= (others => '0');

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
            if is_all(eu_wb_fifo_empty(3 downto 0),'1') = false then
                n_wb_state <= 0;
                eu_wb_fifo_re(3 downto 0) <= not eu_wb_fifo_empty(3 downto 0);
            end if;
        when 0 to 3 =>
            fifos_initialized <= '1';
            registerfile_wb_we <= not eu_wb_fifo_empty_r(wb_state);
            registerfile_wb_wdata <= eu_wb_fifo_dout(wb_state)(31 downto 0);
            registerfile_wb_waddr <= eu_wb_fifo_dout(wb_state)(38 downto 32);
            n_wb_state <= wb_state + 1;
        when 4 =>
            fifos_initialized <= '1';
            n_wb_state <= wb_state + 1;
        when others =>
            n_wb_state <= 6;
    end case;
end process;

process(rst, clk)--, use_rd(instruction) = '1' then --update_rat)
begin
    if rst = '1' then
        registers <= (others => (others => '0'));
        rat_index <= (others => '0');
        register_allocation_table <= (others => (others => '0'));
        state <= INIT;
        instruction <= (others => '0');
        pc <= entry_point;
        rat_index_state <= (others => '0');
        eu_wb_we_r0 <= (others => '0');
        eu_wb_we_r1 <= (others => '0');
        -- eu_wb_data_r <= (others => (others => '0'));
        -- eu_wb_addr_r <= (others => (others => '0'));
        locks <= (others => '0');
        eu_wb_fifo_empty_r <= (others => '1');
        wb_state <= 6;
    elsif rising_edge(clk) then

        if set_eu_wb_fifo_empty_r = '1' then
            eu_wb_fifo_empty_r <= eu_wb_fifo_empty;
        end if;

        wb_state <= n_wb_state;

        eu_wb_we_r0 <= eu_wb_we;

        eu_wb_we_r1 <= eu_wb_we_r0;


        -- eu_wb_data_r <= eu_wb_data;
        -- eu_wb_addr_r <= eu_wb_addr;
        

        rat_index_state <= n_rat_index_state;

        pc <= n_pc;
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
                --report "lock.instruction=" & to_hstring(to_bitvector(instruction));-- & ", lock.rat_index=" & integer'image(rat_index) & ", lock.pc=" & std_logic_vector'image(pc);
                -- if  opcode = I_TYPE_LOAD then
                --     locks(i) <= 1;
                -- else
                --     locks(i) <= get_unit_selector(inst_rdata,eu_fifo_full)+2;
                -- end if;
                locks(i) <= '1';
            end if;

            if (registerfile_wb_we = '1') and (i = to_integer(unsigned(registerfile_wb_waddr))) then
                registers(i) <= registerfile_wb_wdata;
                locks(i) <= '0';
            end if;


            -- for j in NUM_CORES-1 downto 0 loop
            --     if eu_wb_we_final(j) = '1' --(eu_wb_we_r0(j) = '0') and (eu_wb_we_r1(j) = '1') 
            --     and (i = to_integer(unsigned(eu_wb_addr(j)))) and (locks(i) /= '0') then--= (j+2))  then
            --         locks(i) <= '0';
            --         registers(i) <= eu_wb_data(j);
            --     end if;
            -- end loop;

            -- if (mmu_wb_we = '1') and (i = to_integer(unsigned(mmu_fifo_rdata(134 downto 128)))) and (locks(i) = '1')  then

            --     locks(i) <= '0';
            --     registers(i) <= data_rdata;

            --     if(mmu_funct3(2) = '0') then
            --         case mmu_funct3(1 downto 0) is
            --             when "00" =>
            --                 registers(i)(31 downto 8) <= (others => data_rdata(7));
            
            --             when "01" =>
            --                 registers(i)(31 downto 16) <= (others => data_rdata(15));
            
            --             when "11" =>
            --                 --decode_error <= '1';
            
            --             when others =>
            
            --         end case;
            --     end if;

            -- end if;

        end loop;

    end if;
end process;
    
process(rst,clk)
begin
    if (rst = '1') then
        core_toggle_in <= (others => '0');
    elsif rising_edge(clk) then
        for i in 0 to NUM_CORES-1 loop
            if eu_fifo_we(i) = '1' then
                if core_toggle_in(i) = core_toggle_out(i) then
                    core_toggle_in(i) <= not core_toggle_in(i);
                end if;
            end if;
        end loop;
    end if;
end process;

process(rst,slow_clk) --clk)--,eu_clk)
begin
    
        if (rst = '1') then
            core_toggle_out_r <= (others => '0');
            core_toggle_out <= (others => '0');
            --result_r <= (others => (others => '0'));
            eu_wb_data <= (others => (others => '0'));
            --eu_wb_we <= (others => '0');
        elsif rising_edge(slow_clk) then --clk) then --eu_clk(i)) then
            for i in 0 to NUM_CORES-1 loop
                core_toggle_out(i) <= core_toggle_in(i);
                core_toggle_out_r(i) <= core_toggle_out(i);
                --result_r(i) <= result(i);
                eu_wb_data(i) <= eu_result(i);
            end loop;
        end if;
end process;

process(core_toggle_out, core_toggle_out_r, core_toggle_in, eu_instruction_valid) --, result_r) -- all but MMU
begin
    for i in 0 to NUM_CORES-1 loop
        eu_wb_we(i) <= '0';
        if (core_toggle_out(i) /= core_toggle_out_r(i)) and (eu_instruction_valid(i) = '1') then
            eu_wb_we(i) <= '1';
        end if;
        
        --wb_wdata(i) <= eu_wb_data_r(i);
        
        eu_fifo_full(i) <= '1';
        if core_toggle_in(i) = core_toggle_out(i) then
            eu_fifo_full(i) <= '0';
        end if;
    end loop;
end process;

process(data_rdata, mmu_fifo_rdata, mmu_funct3)
begin
    
    -- eu_wb_addr(NUM_CORES) <= mmu_fifo_rdata(134 downto 128);
    eu_wb_data(NUM_CORES) <= data_rdata;

    -- mmu_wb_fifo_din <= mmu_fifo_rdata(134 downto 128) & data_rdata;
    if(mmu_funct3(2) = '0') then
        case mmu_funct3(1 downto 0) is
            when "00" =>
                eu_wb_data(NUM_CORES)(31 downto 8) <= (others => data_rdata(7));

            when "01" =>
                eu_wb_data(NUM_CORES)(31 downto 16) <= (others => data_rdata(15));

            when "11" =>
                --decode_error <= '1';

            when others =>

        end case;
    end if;
end process;

i_mmu_wb_fifo : wb_fifo
PORT MAP (
    rst => rst,
    wr_clk => clk,
    rd_clk => clk,
    din => mmu_wb_fifo_din,
    wr_en => mmu_wb_we,
    rd_en => eu_wb_fifo_re(NUM_CORES),
    dout => eu_wb_fifo_dout(NUM_CORES),
    full => eu_wb_fifo_full(NUM_CORES),
    empty => eu_wb_fifo_empty(NUM_CORES)
    );

gen_wb_fifo: for i in NUM_CORES-1 downto 0 generate
    i_eu_wb_fifo : wb_fifo
    PORT MAP (
        rst => eu_wb_fifo_rst,
        wr_clk => slow_clk,
        rd_clk => clk,
        din => eu_wb_fifo_din(i), --eu_wb_addr(i) & eu_wb_data(i),
        wr_en => eu_wb_we(i),
        rd_en => eu_wb_fifo_re(i),
        dout => eu_wb_fifo_dout(i),
        full => eu_wb_fifo_full(i),
        empty => eu_wb_fifo_empty(i)
        );
    end generate gen_wb_fifo;

process(eu_wb_we_r0, eu_wb_we_r1)
begin
    for i in NUM_CORES-1 downto 0 loop

        eu_wb_we_final(i) <= '0';
        if (eu_wb_we_r0(i) = '0') and (eu_wb_we_r1(i) = '1') then
            eu_wb_we_final(i) <= '1';
        end if;

        opcodes_supported(i)(to_integer(unsigned(R_TYPE))) <= '1';
        opcodes_supported(i)(to_integer(unsigned(I_TYPE))) <= '1'; 
        opcodes_supported(i)(to_integer(unsigned(U_TYPE_LUI))) <= '1'; 
        opcodes_supported(i)(to_integer(unsigned(U_TYPE_AUIPC))) <= '1'; 
        opcodes_supported(i)(to_integer(unsigned(J_TYPE_JAL))) <= '1'; 
        opcodes_supported(i)(to_integer(unsigned(J_TYPE_JALR))) <= '1';
    end loop;
    -- synthesis translate_off
    --wait;
    -- synthesis translate_on
end process;

-- EU0 - MMU
mmu_fifo_wdata <= rat_index & pc & inst_rdata & reg_rs2 & reg_rs1;

--eu_instruction_valid(0) <= '1';

    i_fifo_mmu: fifo_generator_0
    PORT MAP (
    rst => rst,
    wr_clk => clk,
    rd_clk => clk,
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
            eu_reg_rs1(i) <= (others => '0');
            eu_reg_rs2(i) <= (others => '0');
            eu_rd(i) <= (others => '1');
            eu_pc(i) <= (others => '0');
            eu_instruction(i) <= (others => '0');
            eu_instruction_valid(i) <= '0';
        end loop;
    elsif rising_edge(clk) then -- do not change!
        for i in 0 to NUM_CORES-1 loop
            if eu_fifo_we(i) = '1' then
                eu_reg_rs1(i) <= reg_rs1;
                eu_reg_rs2(i) <= reg_rs2;
                eu_rd(i) <= rat_index;
                eu_pc(i) <= pc;
                eu_instruction(i) <= inst_rdata;
                eu_instruction_valid(i) <= '1';
            end if;
        end loop;
    end if;
end process;

async_eu_alu: process(eu_instruction, eu_reg_rs1, eu_reg_rs2, mmu_fifo_rdata, eu_wb_data, eu_wb_addr)
    variable funct7 : std_logic_vector(6 downto 0);
    variable funct3 : std_logic_vector(2 downto 0);
    variable rs1,rs2,rd : std_logic_vector(4 downto 0);
    variable opcode : std_logic_vector(6 downto 0);
    variable imm : std_logic_vector(31 downto 0);
begin

        -- if rst = '1' then
        --     eu_result(1) <= (others => '0');
        -- elsif rising_edge(clk) then

            eu_wb_addr(NUM_CORES) <= mmu_fifo_rdata(134 downto 128);

    for i in 0 to NUM_CORES-1 loop

        eu_wb_fifo_din(i) <=  eu_wb_addr(i) & eu_wb_data(i);


        funct7 := eu_instruction(i)(31 downto 25);
        rs2 := eu_instruction(i)(24 downto 20);
        rs1 := eu_instruction(i)(19 downto 15);
        funct3 := eu_instruction(i)(14 downto 12);
        rd := eu_instruction(i)(11 downto 7);
        opcode := eu_instruction(i)(6 downto 0);
        imm := decode_imm(eu_instruction(i));

            eu_result(i) <= eu_reg_rs1(i)+X"00000001";
            eu_wb_addr(i) <= eu_rd(i);

            case opcode is
                when R_TYPE =>
                --     eu_result(i) <= decode_r_type(funct3, funct7, eu_reg_rs1(i), eu_reg_rs2(i));
                case funct3 is
                    when "000" =>
                        case funct7 is
                            when "0000000" => -- ADD
                                eu_result(i) <= eu_reg_rs1(i) + eu_reg_rs2(i);
        
                            when "0100000" => -- SUB
                                eu_result(i) <= eu_reg_rs1(i) - eu_reg_rs2(i);
        
                            when others =>
                                eu_result(i) <= (others => '0'); -- decode_error(to_integer(unsigned(R_TYPE))) <= '1';
                        end case;
        
                    when "001" => -- SLL
                        eu_result(i) <=  DoShift(eu_reg_rs1(i), to_integer(unsigned(eu_reg_rs2(i)(4 downto 0))), false, true);
                        
                    when "010" => -- SLT
                        if signed(eu_reg_rs1(i)) < signed(eu_reg_rs2(i)) then
                            eu_result(i) <= X"00000001";
                        else
                            eu_result(i) <= (others => '0');
                        end if;
        
                    when "011" => -- SLTU
                        if unsigned(eu_reg_rs1(i)) < unsigned(eu_reg_rs2(i)) then
                            eu_result(i) <= X"00000001";
                        else
                            eu_result(i) <= (others => '0');
                        end if;
        
                    when "100" => -- XOR
                        eu_result(i) <= eu_reg_rs1(i) xor eu_reg_rs2(i);
        
                    when "101" =>        
                        case funct7 is
                            when "0000000" => -- SRL        
                                eu_result(i) <=  DoShift(eu_reg_rs1(i), to_integer(unsigned(eu_reg_rs2(i)(4 downto 0))), false, false);
        
                            when "0100000" => -- SRA
                                eu_result(i) <=  DoShift(eu_reg_rs1(i), to_integer(unsigned(eu_reg_rs2(i)(4 downto 0))), true, false);
        
                            when others =>
                                eu_result(i) <= (others => '0'); -- decode_error(to_integer(unsigned(R_TYPE))) <= '1';
                        end case;
        
                    when "110" => -- OR
                        eu_result(i) <= eu_reg_rs1(i) or eu_reg_rs2(i);
        
                    when "111" => -- AND
                        eu_result(i) <= eu_reg_rs1(i) and eu_reg_rs2(i);
                    when others =>
                        eu_result(i) <= (others => '0'); -- decode_error(to_integer(unsigned(R_TYPE))) <= '1';
                end case;
                when I_TYPE =>
                    --eu_result(i) <= decode_i_type(funct3, funct7, eu_reg_rs1(i), decode_imm(eu_instruction(i)));
                    case funct3 is
                        when "000" => -- ADDI
                            eu_result(i) <= eu_reg_rs1(i) + imm;
                
                        when "001" =>
                            case funct7 is
                                when "0000000" => -- SLLI
                                    eu_result(i) <=  DoShift(eu_reg_rs1(i), to_integer(unsigned(imm(4 downto 0))), false, true);
                
                                when others =>
                                    eu_result(i) <= (others => '0'); -- decode_error(to_integer(unsigned(I_TYPE))) <= '1';
                            end case;
                        when "010" => -- SLTI
                            if signed(eu_reg_rs1(i)) < signed(imm) then
                                eu_result(i) <= X"00000001";
                            else
                                eu_result(i) <= (others => '0');
                            end if;
                
                        when "011" => -- SLTIU
                            if unsigned(eu_reg_rs1(i)) < unsigned(imm) then
                                eu_result(i) <= X"00000001";
                            else
                                eu_result(i) <= (others => '0');
                            end if;
                
                        when "100" => -- XORI
                            eu_result(i) <= eu_reg_rs1(i) xor imm;
                
                        when "101" =>
                            case funct7 is
                                when "0000000" => -- SRLI
                                    eu_result(i) <=  DoShift(eu_reg_rs1(i), to_integer(unsigned(imm(4 downto 0))), false, false);
                
                                when "0100000" => -- SRAI
                                    eu_result(i) <=  DoShift(eu_reg_rs1(i), to_integer(unsigned(imm(4 downto 0))), true, false);
                
                                when others =>
                                    eu_result(i) <= (others => '0'); -- decode_error(to_integer(unsigned(I_TYPE))) <= '1';
                            end case;
                        when "110" => -- ORI
                            eu_result(i) <= eu_reg_rs1(i) or imm;
                
                        when "111" => -- ANDI
                            eu_result(i) <= eu_reg_rs1(i) and imm;
                
                        when others =>
                            eu_result(i) <= (others => '0'); -- decode_error(to_integer(unsigned(I_TYPE))) <= '1';
                
                    end case;

                when U_TYPE_LUI =>
                    eu_result(i) <= decode_imm(eu_instruction(i));
    
                when U_TYPE_AUIPC =>
                    eu_result(i) <= decode_imm(eu_instruction(i)) + eu_pc(i);
    
                when J_TYPE_JAL | J_TYPE_JALR =>
                    eu_result(i) <= eu_pc(i) + X"00000004";
                when others =>
                    eu_result(i) <= (others => '0');
            end case;


            --eu_result(i) <= decode_alu_instruction (eu_instruction(i), eu_reg_rs1(i), eu_reg_rs2(i), eu_pc(i), opcodes_supported(i));
        -- end if;
    end loop;
end process;



end behavioural;