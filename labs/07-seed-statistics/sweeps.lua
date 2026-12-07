-- Seed sweeps of this project: Fmax in MHz of every routed seed, in the order of the seeds.
-- Written by instructor/07-seed-statistics/make_data.lua from the place-and-route runs.
return {
  access_check_before = {      -- before the rewrite of the link's access check
    npu = { 31.09, 33.79, 32.83, 32.47, 34.80, 30.67, 32.47, 32.11 },
    npu_cnn = { 32.85, 33.65, 32.90, 32.21, 31.18, 32.81, 34.11, 29.16 },
    npu_bnn = { 33.05, 30.44, 34.82, 31.43, 31.34, 34.19, 34.70, 33.82 },
  },
  access_check_after = {      -- after it
    npu = { 35.12, 35.83, 32.91, 34.35, 36.95, 35.08, 35.31, 34.89 },
    npu_cnn = { 35.22, 35.86, 34.96, 35.51, 36.13, 35.56, 33.65, 34.15 },
    npu_bnn = { 31.16, 34.56, 33.71, 36.46, 35.63, 36.10, 35.96, 31.77 },
    lutnet = { 29.08, 28.24, 28.09, 29.88, 29.05, 30.04, 30.05, 29.61 },
  },
  operand_checks = {      -- after the engines gained more operand checks
    npu = { 34.44, 32.33, 33.06, 33.38, 33.93, 35.08, 34.34, 33.90 },
    npu_cnn = { 32.28, 33.16, 35.87, 35.51, 34.84, 34.36, 33.38, 33.81 },
    npu_bnn = { 33.74, 29.83, 31.41, 32.03, 31.15, 33.81, 30.74, 33.53 },
    lutnet = { 29.08, 28.24, 28.09, 29.88, 29.05, 30.04, 30.05, 29.61 },
  },
}
