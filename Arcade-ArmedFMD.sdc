derive_pll_clocks

# SDRAM (AS4C32M16SB-7, CL2 at 72 MHz). SDRAM_CLK is PLL general[1] driven straight to the pin.
create_generated_clock -name sdram_clk_pin -source [get_pins {emu|pll|pll_inst|altera_pll_i|general[1].gpll~PLL_OUTPUT_COUNTER|divclk}] [get_ports {SDRAM_CLK}]

derive_clock_uncertainty

# Datasheet tIS 1.5 / tIH 0.8 and tAC 6.0 (CL2) / tOH 2.5, plus 0.5 ns of board each way.
set sdram_out [get_ports {SDRAM_A[*] SDRAM_BA[*] SDRAM_DQ[*] SDRAM_DQML SDRAM_DQMH SDRAM_nCS SDRAM_nRAS SDRAM_nCAS SDRAM_nWE SDRAM_CKE}]
set_output_delay -clock sdram_clk_pin -max  2.0 $sdram_out
set_output_delay -clock sdram_clk_pin -min -1.3 $sdram_out
set_input_delay  -clock sdram_clk_pin -max  6.5 [get_ports {SDRAM_DQ[*]}]
set_input_delay  -clock sdram_clk_pin -min  2.5 [get_ports {SDRAM_DQ[*]}]
# Read data is taken on the 2nd clk_sys edge after the SDRAM_CLK edge that drives it (hold stays at its default).
set_multicycle_path -end -setup -from [get_ports {SDRAM_DQ[*]}] -to [get_clocks {emu|pll|pll_inst|altera_pll_i|general[0].gpll~PLL_OUTPUT_COUNTER|divclk}] 2

# i8751 gated-clock domain: 8-cycle multicycle to and from the MC8051 core.
set mcu_gated [add_to_collection [get_registers {*|i8751:*|mc8051_core:u_mcu|*}] \
               [add_to_collection [get_registers {*|i8751:*|dual_port_ram:u_prom|*}] \
                                  [get_registers {*|i8751:*|dual_port_ram:u_iram|*}]]]
set mcu_src    [add_to_collection $mcu_gated [get_registers {*|i8751:*|mcu_in_*}]]
set mcu_dst    [add_to_collection $mcu_gated [get_registers {*|i8751:*|mcu_out_*}]]

set_multicycle_path -setup -end 8 -from $mcu_src -to $mcu_dst
set_multicycle_path -hold  -end 7 -from $mcu_src -to $mcu_dst
