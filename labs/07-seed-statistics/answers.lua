-- Lab 7: fill in the five numbers. "Significant" means |t| above 2.1.
return {
  -- Welch's t for npu, from access_check_before to access_check_after, rounded to two decimals
  npu_access_check_t = 0,
  -- is the same change significant for npu_bnn? 1 for yes, 0 for no
  bnn_access_check_significant = -1,
  -- how many standard deviations the mean of lutnet lies above 28.8 MHz in the sweep
  -- operand_checks, rounded to one decimal
  lutnet_sigma_above_28_8 = 0,
  -- the standard error of the mean of npu in the sweep operand_checks, rounded to two decimals
  npu_mean_error = 0,
  -- seeds per version to detect a difference of 0.5 MHz with a standard deviation of 1.2 MHz
  seeds_for_half_a_megahertz = 0,
}
