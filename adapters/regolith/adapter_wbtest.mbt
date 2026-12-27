///|
test "regolith adapter: every confirmed flush boundary recovers" {
  let report = run_regolith_campaign(regolith_workload())
  println(report.to_text())
  assert_eq(report.total_points(), 8)
  assert_eq(report.passed_points(), 8)
  assert_eq(report.failed_points(), 0)
  assert_true(report.failure_free())
  assert_true(report.max_l1_files > 0)
  assert_true(report.max_l2_files > 0)
}

///|
test "regolith adapter: a put without flush is not treated as durable" {
  let control = unflushed_put_control()
  assert_true(control.caught)
  assert_eq(control.expected, [("ghost", "1")])
  assert_eq(control.actual, [])
  assert_eq(control.detail, Some("missing ghost=1"))
}
