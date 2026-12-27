create_clock -name clk -period 37.037 [get_ports {clk}]
create_generated_clock -name clk_mem -source [get_ports {clk}] -master_clock clk -multiply_by 3 [get_nets {clk_mem}]
create_generated_clock -name clk_ck -source [get_ports {clk}] -master_clock clk -multiply_by 3 -phase 90 [get_nets {clk_ck}]
// The UART side and the memory side exchange only toggles and values that are stable when they are read.
set_clock_groups -asynchronous -group [get_clocks {clk}] -group [get_clocks {clk_mem clk_ck}]
