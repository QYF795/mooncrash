///|
async test "vellum adapter: confirmed commits recover from real disk files" {
  let report = try! run_vellum_campaign(vellum_workload())
  println(report.to_text())
  assert_eq(report.total_points(), 9)
  assert_eq(report.passed_points(), 9)
  assert_eq(report.failed_points(), 0)
  assert_true(report.failure_free())
  assert_true(report.max_main_bytes > 0)
  assert_true(report.max_files == 2)
}

///|
async test "vellum adapter: a put without commit is not treated as durable" {
  let control = try! uncommitted_put_control()
  assert_true(control.caught)
  assert_eq(control.expected, [("ghost", "1")])
  assert_eq(control.actual, [])
  assert_eq(control.detail, Some("missing ghost=1"))
}
