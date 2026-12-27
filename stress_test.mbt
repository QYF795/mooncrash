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
test "generator: seed 1 has a cross-backend golden script" {
  let expected = [
    "put gamma=631", "put epsilon=591", "flush", "flush", "put beta=765", "put delta=646",
    "put beta=636", "put alpha=565", "put delta=551", "flush", "delete delta", "put beta=686",
    "put delta=496", "put delta=73", "put gamma=169", "delete alpha", "delete gamma",
    "delete gamma", "put alpha=947", "delete delta", "delete beta", "put alpha=951",
    "flush", "put tail=1",
  ].join("\n")
  assert_eq(
    @mooncrash.steps_script(@mooncrash.generated_workload(1, 24)),
    expected,
  )
}

///|
test "stress: 32 deterministic seeds pass safe and catch the no-sync control" {
  let seeds = 32
  let length = 24
  let mut safe_points = 0
  let mut in_flight_points = 0
  let mut split_caught = 0
  for seed = 1; seed <= seeds; seed = seed + 1 {
    let steps = @mooncrash.generated_workload(seed, length)
    assert_eq(steps.length(), length)
    let safe = @mooncrash.run_campaign(steps, @mooncrash.Durability::SyncEach)
    let lossy = @mooncrash.run_campaign(steps, @mooncrash.Durability::NoSync)
    let split = @mooncrash.run_campaign(
      steps,
      @mooncrash.Durability::SplitBatch,
    )
    assert_true(safe.failure_free())
    assert_eq(safe.boundary_total(), length + 1)
    assert_true(!lossy.failure_free())
    assert_eq(lossy.points[length].passed, false)
    if split.boundary_failed() == 0 && split.in_flight_failed() > 0 {
      split_caught = split_caught + 1
    }
    safe_points = safe_points + safe.boundary_total()
    in_flight_points = in_flight_points + safe.in_flight_total()
  }
  assert_eq(safe_points, seeds * (length + 1))
  assert_eq(in_flight_points, 1465)
  assert_eq(split_caught, 26)
}
