library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.amba.all;
use work.leon3_test_rom.all;
use work.grlib_config.all;
use work.leon3.all;
use work.coretypes.all;
entity leon3_retirement_tb is generic (firmware : integer := 0; retirement : integer := 1); end;
architecture test of leon3_retirement_tb is
  type word_bank is array (0 to 3) of std_logic_vector(31 downto 0);
  signal target : word_bank := (x"88102001", x"81c3e008", x"01000000", x"01000000");
  signal ahbi : ahb_mst_in_type := ahbm_in_none;
  signal ahbo : ahb_mst_out_type;
  signal old_address : std_logic_vector(31 downto 0) := (others=>'0');
  signal old_write : std_logic := '0';
  signal target_reads, warm_reads, stage : natural := 0;
  signal clk : std_logic := '0';
  signal rstn : std_logic := '0';
  signal req : ace_req_type := ace_req_none;
  signal rsp : ace_resp_type;
  signal irqi : l3_irq_in_type := irq_in_none;
begin
  clk <= not clk after 5 ns;
  cpu: entity work.leon3s
    generic map (cached=>16#0101#, icen => CFG_ICEN, isets => CFG_ISETS, isetsize => CFG_ISETSZ, ilinesize => CFG_ILINE,
                 dcen => CFG_DCEN, dsets => CFG_DSETS, dsetsize => CFG_DSETSZ, dlinesize => CFG_DLINE,
                 dsnoop => CFG_DSNOOP, mmuen=>CFG_MMUEN, l1_retirement => retirement)
    port map (clk=>clk, rstn=>rstn, cpuid=>0, ahbi=>ahbi, ahbo=>ahbo,
              ahbsi=>ahbs_in_none,ahbso=>(others=>ahbs_none), dflush=>open,irqi=>irqi,
              irqo=>open,dbgi=>dbgi_none,dbgo=>open,snoop_req=>req,snoop_rsp=>rsp);
  boot: if firmware /= 0 generate
    rstn <= '1' after 45 ns;
    ahbi.hgrant <= (0=>'1',others=>'0');
    ahbi.hready <= '1';
    ahbi.hresp <= "00";
    process(old_address, target, stage)
      variable index : natural;
    begin
      ahbi.hrdata <= x"01000000";
      index := to_integer(unsigned(old_address(11 downto 2)));
      if old_address(31 downto 12)=x"00000" and index < rom'length then
        ahbi.hrdata <= rom(index);
      elsif old_address(31 downto 4)=x"8000010" then
        ahbi.hrdata <= target(to_integer(unsigned(old_address(3 downto 2))));
      elsif old_address=x"40000000" then
        ahbi.hrdata <= std_logic_vector(to_unsigned(stage,32));
      end if;
    end process;
    process(clk)
    begin
      if rising_edge(clk) then
        old_write <= '0';
        if ahbo.htrans(1)='1' then
          old_address <= ahbo.haddr;
          old_write <= ahbo.hwrite;
          if ahbo.hwrite='0' and ahbo.haddr=x"80000100" then target_reads <= target_reads + 1; end if;
        end if;
        if req.ac.valid='1' and rsp.ac.ready='1' then req.ac.valid<='0'; stage<=2; end if;
        if old_write='1' and old_address=x"40000000" then
          case to_integer(unsigned(ahbo.hwdata)) is
            when 1 =>
              assert stage=0 and target_reads>=2 report "both private caches must fill" severity failure;
              warm_reads<=target_reads; stage<=1;
            when 2 =>
              assert stage=1 and target_reads=warm_reads report "warm instruction and data accesses must hit" severity failure;
              target(0)<=x"88102002";
              req.ac.valid<='1'; req.ac.addr<=x"80000100";
              req.ac.prot<="001"; req.ac.snoop<=XSNOOP_MAKEINVALID;
              if retirement=0 then stage<=2; end if; -- deliberate missing-retirement control
            when 3 =>
              assert stage=2 and target_reads>=warm_reads+2 report "both caches must refetch peer-modified instruction" severity failure;
              report "PASS LEON3 SPARC firmware cached loads and instruction fetch both observe peer update" severity note;
              stage<=3;
            when 4 =>
              assert retirement=0 and stage=2 and target_reads=warm_reads and rsp.ac.ready='0'
                report "unexpected SPARC stale executable data" severity failure;
              report "PASS LEON3 opt-out negative control detected stale cached instruction" severity note; stage<=4;
            when others => assert false report "SPARC self-check failure" severity failure;
          end case;
        end if;
      end if;
    end process;
  end generate;
end;
