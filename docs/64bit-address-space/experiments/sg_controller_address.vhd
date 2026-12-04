-- SPDX-License-Identifier: Apache-2.0
library ieee;
use ieee.std_logic_1164.all;
use work.esp_global.all;
use work.axi_ddr_address.all;

entity sg_controller_address is
  port (address : in system_paddr;
        len : in std_logic_vector(7 downto 0);
        size : in std_logic_vector(2 downto 0);
        burst : in std_logic_vector(1 downto 0);
        local_address : out system_paddr);
end;

architecture test of sg_controller_address is
begin
  local_address <= controller_address(address, len, size, burst, 0);
end;
