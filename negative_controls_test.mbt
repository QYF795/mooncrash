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
