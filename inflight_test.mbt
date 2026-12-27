///|
test "in-flight: first batch boundary passes, interior of SplitBatch fails" {
  let steps = @mooncrash.batch_workload()
  let split = @mooncrash.run_campaign(steps, @mooncrash.Durability::SplitBatch)
  assert_eq(split.boundary_total(), 4)
  assert_eq(split.boundary_passed(), 4)
  assert_eq(split.boundary_failed(), 0)
  assert_eq(split.in_flight_total(), 8)
  assert_eq(split.in_flight_passed(), 5)
  assert_eq(split.in_flight_failed(), 3)
  assert_eq(split.failed_checks(), 3)
  assert_true(!split.failure_free())
  assert_eq(
    @mooncrash.failure_signature(split),
    Some("in_flight:discontinuity"),
  )
  let first = split.first_in_flight_failure()
  assert_true(first is Some(_))
  if first is Some(point) {
    assert_eq(point.step, 1)
    assert_eq(point.operation, 2)
    assert_eq(point.expected_before, [])
    assert_eq(point.expected_after, [("alpha", "11"), ("beta", "2")])
    assert_eq(point.actual, [("alpha", "1")])
  }
}

///|
test "in-flight: safe batch passes every interior point; shrink preserves class" {
  let steps = @mooncrash.batch_workload()
  let safe = @mooncrash.run_campaign(steps, @mooncrash.Durability::SyncEach)
  assert_true(safe.failure_free())
  assert_eq(safe.in_flight_total(), 5)
  assert_eq(safe.in_flight_passed(), 5)
  let shrunk = @mooncrash.minimize_workload(
    steps,
    @mooncrash.Durability::SplitBatch,
  )
  assert_true(shrunk.reduced)
  assert_eq(shrunk.original_steps, 3)
  assert_eq(shrunk.minimal_steps, 1)
  assert_eq(shrunk.signature, Some("in_flight:discontinuity"))
  assert_true(shrunk.steps[0] is @mooncrash.Step::Batch(__))
  let recheck = @mooncrash.run_campaign(
    shrunk.steps,
    @mooncrash.Durability::SplitBatch,
  )
  assert_eq(
    @mooncrash.failure_signature(recheck),
    Some("in_flight:discontinuity"),
  )
  assert_true(!recheck.failure_free())
}
