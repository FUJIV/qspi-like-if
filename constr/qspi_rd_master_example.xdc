## =============================================================================
## qspi_rd_master example constraints (Vivado)
##   The master is a single-clock design: SCLK, CS# and IO0 are register
##   outputs in the aclk domain, and the IO lanes are sampled by aclk.
##   Replace every value marked TBD. Pin LOC / IOSTANDARD are not included.
## =============================================================================

## ---- configuration that matches the CFG register [aclk cycles] --------------
set T_ACLK         10.000  ;# aclk period (100 MHz)
set DIV            1       ;# CFG.DIV  : SCLK half period in aclk cycles
set SDLY           0       ;# CFG.SDLY : sample delay in aclk cycles

## ---- slave (qspi_rsp) timing at the slave pins [ns] (TBD) ------------------
## take these from the slave's datasheet / timing report
set S_TCO_MAX       7.000  ;# SCLK rising -> IOx valid, max                 TBD
set S_TCO_MIN       3.000  ;# SCLK rising -> IOx change, min                TBD
set S_TSU           1.000  ;# IO0 setup to SCLK rising                      TBD
set S_TH            2.000  ;# IO0 hold from SCLK rising                     TBD

## ---- board [ns] (TBD) -------------------------------------------------------
set B_CLK_MAX       1.000  ;# SCLK  master -> slave, max                    TBD
set B_CLK_MIN       0.500  ;# SCLK  master -> slave, min                    TBD
set B_DAT_MAX       1.000  ;# IOx   one way, max                            TBD
set B_DAT_MIN       0.500  ;# IOx   one way, min                            TBD

## ---- clocks ------------------------------------------------------------------
create_clock -name aclk -period $T_ACLK [get_ports aclk]

## SCLK is forwarded from the sclk register (aclk / (2*DIV)).
## The generated clock carries the register + OBUF delay, so the round trip
## (master SCLK out -> slave -> master input) is analysed correctly.
create_generated_clock -name sclk_out \
  -source [get_pins -hier -filter {NAME =~ *u_seq/sclk_reg/C}] \
  -divide_by [expr {2 * $DIV}] [get_ports qspi_sclk]

## ---- input : response data (edge aligned: slave launches on SCLK rising) ---
##   reference = SCLK rising edge at the master pin
##   max = B_CLK_MAX + S_TCO_MAX + B_DAT_MAX      (round trip, max)
##   min = B_CLK_MIN + S_TCO_MIN + B_DAT_MIN      (round trip, min)
set_input_delay -clock sclk_out -max [expr {$B_CLK_MAX + $S_TCO_MAX + $B_DAT_MAX}] [get_ports {qspi_io[*]}]
set_input_delay -clock sclk_out -min [expr {$B_CLK_MIN + $S_TCO_MIN + $B_DAT_MIN}] [get_ports {qspi_io[*]}]

## The chunk launched on rising edge k-1 is captured (2*DIV + SDLY) aclk cycles
## later (2*DIV cycles = rising edge k, + SDLY = sample delay).
##   setup : capture edge = 2*DIV + SDLY cycles after the launch
##   hold  : the NEXT chunk is launched on rising edge k, i.e. 2*DIV cycles
##           later, and must not reach the pin before the capture at
##           rising k + SDLY. Relative to its own launch that is SDLY cycles,
##           so the hold edge is moved back to SDLY:
##           hold multiplier = (2*DIV + SDLY) - 1 - SDLY = 2*DIV - 1
##   => valid window : SDLY*T_ACLK < round trip < 2*DIV*T_ACLK + SDLY*T_ACLK
set_multicycle_path -setup [expr {2 * $DIV + $SDLY}] -from [get_clocks sclk_out] -to [get_clocks aclk]
set_multicycle_path -hold  [expr {2 * $DIV - 1}]     -from [get_clocks sclk_out] -to [get_clocks aclk]

## ---- output : command on IO0 (edge aligned) ---------------------------------
## The master launches IO0 on the aclk edge that produces the SCLK rising edge;
## the slave samples it on the NEXT rising edge (setup = one SCLK period,
## Vivado's default relationship) and must hold the previous bit across the
## SAME rising edge (hold = default, same edge).
##   reference = SCLK rising edge at the master pin; the slave sees it B_CLK later
##   max = S_TSU + B_DAT_MAX - B_CLK_MIN
##   min = B_DAT_MIN - B_CLK_MAX - S_TH
## HOLD RISK: IO0 and SCLK leave the master together, so the hold slack is about
##   B_DAT_MIN - B_CLK_MAX - S_TH
## An FPGA slave has a large S_TH (SCLK clock insertion), so this is normally
## violated. Fix with a fixed output delay on IO0 (ODELAY) at the master, or a
## fixed input delay (IDELAY) at the slave; see docs/timing_constraints.md.
set_output_delay -clock sclk_out -max [expr {$S_TSU + $B_DAT_MAX - $B_CLK_MIN}] [get_ports {qspi_io[0]}]
set_output_delay -clock sclk_out -min [expr {$B_DAT_MIN - $B_CLK_MAX - $S_TH}] [get_ports {qspi_io[0]}]

## CS# : setup / hold to SCLK are guaranteed by the sequencer (>= DIV cycles)
## and the slave uses CS# as an asynchronous reset.
set_false_path -to [get_ports qspi_cs_n]

## ---- reset ----------------------------------------------------------------
set_false_path -from [get_ports aresetn]

## ---- IOB packing --------------------------------------------------------------
set_property IOB TRUE [get_cells -hier -filter {NAME =~ *u_seq/sclk_reg*}]
set_property IOB TRUE [get_cells -hier -filter {NAME =~ *u_seq/cs_n_reg*}]
set_property IOB TRUE [get_cells -hier -filter {NAME =~ *u_seq/io0_o_reg*}]
set_property IOB TRUE [get_cells -hier -filter {NAME =~ *u_seq/io0_oe_reg*}]
## note: the sampled lanes go straight into fabric logic (no input register),
## so there is no input IOB register to pack (see the review, item 3).
