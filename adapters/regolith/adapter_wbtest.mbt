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

///|
test "regolith adapter: report JSON parses and records compaction coverage" {
  let report = run_regolith_campaign(regolith_workload())
  let parsed = try! @json.parse(report.to_json())
  let obj = match parsed {
    @json.Json::Object(value) => value
    _ => abort("regolith report is not a JSON object")
  }
  match obj.get("schema") {
    Some(@json.Json::String(value)) => assert_eq(value, "mooncrash.regolith.v1")
    _ => fail("missing schema")
  }
  match obj.get("passed_points") {
    Some(@json.Json::Number(value, ..)) => assert_eq(value, 8.0)
    _ => fail("missing passed_points")
  }
  match obj.get("max_l2_files") {
    Some(@json.Json::Number(value, ..)) => assert_true(value > 0.0)
    _ => fail("missing max_l2_files")
  }
  match obj.get("points") {
    Some(@json.Json::Array(items)) => assert_eq(items.length(), 8)
    _ => fail("missing points")
  }
}

///|
test "regolith adapter: generated seeded workloads pass confirmed boundaries" {
  let stress = run_regolith_stress(32, 24)
  assert_eq(stress.campaigns, 32)
  assert_eq(stress.boundaries, 768)
  assert_eq(stress.passed, 768)
  assert_eq(stress.failed, 0)
  assert_true(stress.max_l0_files > 0)
  assert_true(stress.max_l1_files > 0)
  assert_true(stress.max_l2_files > 0)
}
