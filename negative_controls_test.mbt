///|
test "directory sync: correct rename publish passes; missing sync_dir is caught" {
  let steps = @mooncrash.showcase_workload()
  let safe = @mooncrash.rename_publish_control(
    steps,
    @mooncrash.RenamePolicy::Synced,
  )
  let buggy = @mooncrash.rename_publish_control(
    steps,
    @mooncrash.RenamePolicy::MissingSyncDir,
  )
  println(safe.to_text())
  println(buggy.to_text())
  assert_true(safe.failure_free())
  assert_true(buggy.detected())
  assert_true(buggy.boundary_failed > 0)
  assert_eq(buggy.first_failure, Some("missing alpha=1"))
}

///|
test "wrong overwrite: in-place reuse of WAL slots is caught" {
  let report = @mooncrash.wrong_overwrite_control(
    @mooncrash.showcase_workload(),
  )
  println(report.to_text())
  assert_true(report.detected())
  assert_true(report.boundary_failed > 0)
  assert_eq(report.first_failure, Some("missing alpha=1"))
}

///|
test "partial write: every mid-record cut of every write recovers legally" {
  let report = @mooncrash.partial_write_report(@mooncrash.showcase_workload())
  println(report.summary())
  assert_true(report.failure_free())
  assert_eq(report.write_points, 7)
  assert_eq(report.cuts_checked, 221)
  assert_eq(report.accepted, 221)
  assert_eq(report.rejected, 0)
}

///|
test "partial write: multi-operation Batch record cuts stay atomic" {
  let report = @mooncrash.partial_write_report(@mooncrash.batch_workload())
  println(report.summary())
  assert_true(report.failure_free())
  assert_eq(report.write_points, 2)
  assert_eq(report.cuts_checked, 107)
}

///|
test "partial write: generated seeded workloads also stay atomic" {
  let steps = @mooncrash.generated_workload(7, 24)
  let report = @mooncrash.partial_write_report(steps)
  println(report.summary())
  assert_true(report.failure_free())
  assert_eq(report.write_points, 22)
  assert_eq(report.cuts_checked, 748)
}

///|
test "new negative controls and partial-write report have stable JSON" {
  let missing = @mooncrash.rename_publish_control(
    @mooncrash.showcase_workload(),
    @mooncrash.RenamePolicy::MissingSyncDir,
  )
  let parsed = try! @json.parse(missing.to_json())
  match parsed {
    @json.Json::Object(value) =>
      match value.get("schema") {
        Some(@json.Json::String(schema)) =>
          assert_eq(schema, "mooncrash.negative_control.v1")
        _ => fail("missing negative-control schema")
      }
    _ => fail("negative-control report is not an object")
  }
  let partial = @mooncrash.partial_write_report(@mooncrash.showcase_workload())
  let parsed_partial = try! @json.parse(partial.to_json())
  match parsed_partial {
    @json.Json::Object(value) =>
      match value.get("schema") {
        Some(@json.Json::String(schema)) =>
          assert_eq(schema, "mooncrash.partial_write.v1")
        _ => fail("missing partial-write schema")
      }
    _ => fail("partial-write report is not an object")
  }
}

///|
test "new controls support signature-preserving shrink" {
  let missing = @mooncrash.minimize_rename_publish_control(
    @mooncrash.showcase_workload(),
    @mooncrash.RenamePolicy::MissingSyncDir,
  )
  println(missing.to_text())
  assert_true(missing.reduced)
  assert_eq(missing.signature, Some("boundary:missing"))
  let overwrite = @mooncrash.minimize_wrong_overwrite_control(
    @mooncrash.showcase_workload(),
  )
  println(overwrite.to_text())
  assert_true(overwrite.reduced)
  assert_eq(overwrite.signature, Some("boundary:missing"))
}
