-- Post-route simulations, written by tools/post_check.lua (through tools/sim_post.lua). Do not edit by hand.
-- block_rams: in the netlist; watched: with a row-conflict watcher attached. collisions: messages of the
-- vendor's RAM model, which are counted and not judged. checks: timing checks that fired, of which `early`
-- in the first settle_ns nanoseconds, `async` on flip-flops fed from an asynchronous pin, `other` elsewhere.
return {
  lutnet_hw = { date = "2026-11-27", pass = true, block_rams = 2, watched = 2, collisions = 0, checks = 134, early = 1, async = 133, other = 0, settle_ns = 50 },
  npu = { date = "2026-11-27", pass = true, block_rams = 21, watched = 21, collisions = 1600, checks = 92, early = 52, async = 40, other = 0, settle_ns = 50 },
  npu_bnn = { date = "2026-11-27", pass = true, block_rams = 25, watched = 25, collisions = 893, checks = 236, early = 4, async = 232, other = 0, settle_ns = 50 },
  npu_cnn = { date = "2026-11-27", pass = true, block_rams = 26, watched = 26, collisions = 2690, checks = 265, early = 51, async = 214, other = 0, settle_ns = 50 },
}
