///|
async test "vellum adapter: confirmed commits recover from real disk files" {
  let report = try! run_vellum_campaign(vellum_workload())
  println(report.to_text())
  assert_eq(report.total_points(), 9)
  assert_eq(report.passed_points(), 9)
  assert_eq(report.failed_points(), 0)
  assert_eq(report.in_flight_total(), 28)
  assert_eq(report.in_flight_passed(), 28)
  assert_true(report.failure_free())
  assert_true(report.max_main_bytes > 0)
  assert_true(report.max_files == 2)
  let parsed = try! @json.parse(report.to_adapter_report().to_json())
  match parsed {
    @json.Json::Object(value) =>
      match value.get("schema") {
        Some(@json.Json::String(schema)) =>
          assert_eq(schema, "mooncrash.adapter.v1")
        _ => fail("missing unified adapter schema")
      }
    _ => fail("unified adapter report is not an object")
  }
  assert_eq(report.to_adapter_report().failure_signature(), None)
  let shrink = try! minimize_vellum_workload(vellum_workload())
  assert_true(!shrink.reduced)
  assert_eq(shrink.signature, None)
}

///|
async test "vellum adapter: a put without commit is not treated as durable" {
  let control = try! uncommitted_put_control()
  assert_true(control.caught)
  assert_eq(control.expected, [("ghost", "1")])
  assert_eq(control.actual, [])
  assert_eq(control.detail, Some("missing ghost=1"))
}
