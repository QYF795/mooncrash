///|
test "regolith adapter: every confirmed flush boundary recovers" {
  let report = run_regolith_campaign(regolith_workload())
  println(report.to_text())
  assert_eq(report.total_points(), 8)
  assert_eq(report.passed_points(), 8)
  assert_eq(report.failed_points(), 0)
  assert_eq(report.in_flight_total(), 16)
  assert_eq(report.in_flight_passed(), 16)
  assert_true(report.failure_free())
  assert_true(report.max_l1_files > 0)
  assert_true(report.max_l2_files > 0)
  assert_eq(report.to_adapter_report().failure_signature(), None)
  let shrink = minimize_regolith_workload(@mooncrash.showcase_workload())
  assert_true(!shrink.reduced)
  assert_eq(shrink.signature, None)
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
    Some(@json.Json::String(value)) => assert_eq(value, "mooncrash.regolith.v2")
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
  match obj.get("in_flight_total") {
    Some(@json.Json::Number(value, ..)) => assert_eq(value, 16.0)
    _ => fail("missing in_flight_total")
  }
  let unified = try! @json.parse(report.to_adapter_report().to_json())
  match unified {
    @json.Json::Object(value) =>
      match value.get("schema") {
        Some(@json.Json::String(schema)) =>
          assert_eq(schema, "mooncrash.adapter.v1")
        _ => fail("missing unified adapter schema")
      }
    _ => fail("unified adapter report is not an object")
  }
}

///|
test "regolith adapter: generated seeded workloads pass confirmed boundaries" {
  let stress = run_regolith_stress(32, 24)
  assert_eq(stress.campaigns, 32)
  assert_eq(stress.boundaries, 768)
  assert_eq(stress.passed, 768)
  assert_eq(stress.failed, 0)
  assert_eq(stress.in_flight_checks, 1536)
  assert_eq(stress.in_flight_failed, 0)
  assert_true(stress.max_l0_files > 0)
  assert_true(stress.max_l1_files > 0)
  assert_true(stress.max_l2_files > 0)
}

///|
test "regolith failpoint: torn WAL write recovers to before or after" {
  let probe = regolith_torn_wal_probe()
  println(probe.to_text())
  assert_true(probe.fired)
  assert_true(probe.error_seen)
  assert_true(probe.passed)
  assert_eq(probe.actual, [("alpha", "1")])
}

///|
test "adapter shrink: a real report with stale boundary expectation shrinks" {
  let signature_of : (Array[@mooncrash.Step]) -> String? = fn(candidate) {
    try {
      let report = run_regolith_steps(candidate).to_adapter_report()
      let points : Array[@mooncrash.CrashPoint] = []
      for i = 0; i < report.points.length(); i = i + 1 {
        let point = report.points[i]
        if i == 0 {
          points.push(point)
        } else {
          let stale_expected = report.points[i - 1].expected
          let difference = first_difference(stale_expected, point.actual)
          points.push({
            step: point.step,
            passed: difference is None,
            detail: difference,
            expected: stale_expected,
            actual: point.actual,
          })
        }
      }
      let bad = @mooncrash.AdapterReport::{
        engine: report.engine,
        boundary_label: report.boundary_label,
        total_steps: report.total_steps,
        points,
        in_flight: report.in_flight,
      }
      bad.failure_signature()
    } catch {
      _ => None
    } noraise {
      value => value
    }
  }
  let result = @mooncrash.minimize_adapter_steps(
    @mooncrash.showcase_workload(),
    signature_of,
  )
  println(result.to_text())
  assert_true(result.reduced)
  assert_eq(result.signature, Some("boundary:unexpected"))
}
