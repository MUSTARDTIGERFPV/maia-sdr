# tezuka_slot: Xilinx IP cores used inside the slot modules (out-of-context module synthesis).
# The settings are the ones ofdm.tcl and lte.tcl give the same cores in the flat LTE image.

proc slot_xfft {name props dir} {
  if {[llength [get_ips -quiet $name]]} { return }
  create_ip -name xfft -vendor xilinx.com -library ip -version 9.1 -module_name $name -dir $dir
  set_property -dict $props [get_ips $name]
}

proc slot_create_ips {module dir} {
  file mkdir $dir
  switch $module {
    lte {
      slot_xfft ofdm_fft [list CONFIG.transform_length {4096} CONFIG.implementation_options {pipelined_streaming_io} \
        CONFIG.run_time_configurable_transform_length {true} CONFIG.data_format {fixed_point} CONFIG.input_width {16} \
        CONFIG.phase_factor_width {16} CONFIG.scaling_options {unscaled} CONFIG.rounding_modes {truncation} \
        CONFIG.output_ordering {natural_order} CONFIG.cyclic_prefix_insertion {true} CONFIG.throttle_scheme {nonrealtime} \
        CONFIG.aresetn {true} CONFIG.target_clock_frequency {100}] $dir
      slot_xfft ul_fft [list CONFIG.transform_length {2048} CONFIG.implementation_options {pipelined_streaming_io} \
        CONFIG.run_time_configurable_transform_length {true} CONFIG.data_format {fixed_point} CONFIG.input_width {16} \
        CONFIG.phase_factor_width {16} CONFIG.scaling_options {unscaled} CONFIG.rounding_modes {truncation} \
        CONFIG.output_ordering {natural_order} CONFIG.cyclic_prefix_insertion {false} CONFIG.throttle_scheme {nonrealtime} \
        CONFIG.aresetn {true} CONFIG.target_clock_frequency {100}] $dir
    }
    default {}
  }
}
