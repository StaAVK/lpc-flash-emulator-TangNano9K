create_clock -name clk -period 37.037 [get_ports {clk}]
create_generated_clock -name clk_mem -source [get_ports {clk}] -master_clock clk -multiply_by 3 [get_nets {clk_mem}]
create_generated_clock -name clk_ck -source [get_ports {clk}] -master_clock clk -multiply_by 3 -phase 90 [get_nets {clk_ck}]
create_clock -name lclk_pin -period 30.0 [get_ports {lpc_lclk}]
create_generated_clock -name lclk -source [get_ports {lpc_lclk}] -master_clock lclk_pin -divide_by 1 [get_nets {lclk}]
// The way from the pin to the output of lclk_filter, which Gowin EDA does not count: input buffer 2.1 ns, net 1.4 ns,
// register 0.5 ns, net 1.0-1.4 ns, together 5.0-5.4 ns.
set_clock_latency -source -early 4.5 [get_clocks {lclk}]
set_clock_latency -source -late 6.5 [get_clocks {lclk}]
create_generated_clock -name clk_fast -source [get_ports {clk}] -master_clock clk -multiply_by 12 [get_nets {clk_fast}]
// The motherboard clock has no relation to the others; see lpc_emu for how the two sides talk to each other.
set_clock_groups -asynchronous -group [get_clocks {clk}] -group [get_clocks {clk_mem clk_ck}] -group [get_clocks {clk_fast}] -group [get_clocks {lclk_pin lclk}]

// PCI/LPC timing at the pins, plus 1 ns for the wires:
//   the motherboard drives LAD and LFRAME# 2..11 ns after LCLK, and LCLK may come here up to 2 ns later than to it.
//   it needs LAD 7 ns before LCLK and does not need it after LCLK.
set_input_delay -clock lclk_pin -max 12.0 [get_ports {lpc_lad[0] lpc_lad[1] lpc_lad[2] lpc_lad[3] lpc_lframe_n}]
set_input_delay -clock lclk_pin -min 0.0 [get_ports {lpc_lad[0] lpc_lad[1] lpc_lad[2] lpc_lad[3] lpc_lframe_n}]
set_output_delay -clock lclk_pin -max 8.0 [get_ports {lpc_lad[0] lpc_lad[1] lpc_lad[2] lpc_lad[3]}]
set_output_delay -clock lclk_pin -min 0.0 [get_ports {lpc_lad[0] lpc_lad[1] lpc_lad[2] lpc_lad[3]}]

// Asynchronous, synchronised inside.
set_false_path -from [get_ports {lpc_lreset_n}]
