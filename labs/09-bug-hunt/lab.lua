-- The check of lab 9. tools/lab.lua runs it in a copy of this folder.
return {
  title = 'Faults in a small engine',
  check = function(ctx)
    local ok, message = ctx.verdict(ctx.simulate{
      top = 'tb_top2',
      files = { 'rtl/pkg/orrery_pkg.sv', 'rtl/npu/eng_pkg.sv', 'tb/common/eng_checks.sv', './top2_unit.sv', './tb_top2.sv' },
    })
    if not ok then return false, message end
    local ok2, message2 = ctx.check_answers()
    if not ok2 then return false, message2 end
    return true, message .. '; ' .. message2
  end,
}
