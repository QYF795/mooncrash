///|
test "generator: same seed is deterministic and mixes every step kind" {
  let a = @mooncrash.steps_script(@mooncrash.generated_workload(7, 64))
  let b = @mooncrash.steps_script(@mooncrash.generated_workload(7, 64))
  assert_eq(a, b)
  assert_true(a.contains("batch["))
  assert_true(a.contains("flush"))
  assert_true(a.contains("delete "))
  assert_true(a.contains("put tail=7"))
  let other = @mooncrash.steps_script(@mooncrash.generated_workload(8, 64))
  assert_true(a != other)
  assert_eq(@mooncrash.generated_workload(1, 0).length(), 0)
}

///|
test "stress: 32 deterministic seeds pass safe and catch the no-sync control" {
  let seeds = 32
  let length = 24
  let mut safe_points = 0
  for seed = 1; seed <= seeds; seed = seed + 1 {
    let steps = @mooncrash.generated_workload(seed, length)
    assert_eq(steps.length(), length)
    let safe = @mooncrash.run_campaign(steps, @mooncrash.Durability::SyncEach)
    let lossy = @mooncrash.run_campaign(steps, @mooncrash.Durability::NoSync)
    assert_true(safe.failure_free())
    assert_eq(safe.total_points(), length + 1)
    assert_true(!lossy.failure_free())
    assert_eq(lossy.points[length].passed, false)
    safe_points = safe_points + safe.total_points()
  }
  assert_eq(safe_points, seeds * (length + 1))
}
