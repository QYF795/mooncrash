///|
test "wal: one record round trips a batch and preserves atomicity" {
  let ops = [
    @mooncrash.WalOp::Set("alpha", "1"),
    @mooncrash.WalOp::Remove("beta"),
    @mooncrash.WalOp::Set("gamma", "3"),
  ]
  let bytes = @mooncrash.encode_record(ops)
  let scan = @mooncrash.scan_wal(bytes)
  assert_eq(scan.records, 1)
  assert_eq(scan.valid_bytes, bytes.length())
  assert_eq(scan.state, [("alpha", "1"), ("gamma", "3")])
}

///|
test "batch step: several operations commit atomically at one boundary" {
  let steps = [
    @mooncrash.Step::Put("old", "0"),
    @mooncrash.Step::Batch([
      @mooncrash.WalOp::Set("a", "1"),
      @mooncrash.WalOp::Set("b", "2"),
      @mooncrash.WalOp::Remove("old"),
      @mooncrash.WalOp::Set("a", "final"),
    ]),
    @mooncrash.Step::Flush,
  ]
  let safe = @mooncrash.run_campaign(steps, @mooncrash.Durability::SyncEach)
  assert_true(safe.failure_free())
  assert_eq(safe.boundary_total(), 4)
  assert_eq(safe.points[2].expected, [("a", "final"), ("b", "2")])
  assert_eq(safe.points[2].actual, [("a", "final"), ("b", "2")])
  let torn = @mooncrash.torn_tail_report(steps)
  assert_true(torn.failure_free())
  assert_eq(@mooncrash.steps_script(steps).contains("batch["), true)
}

///|
test "wal: a short, corrupted, or extra-garbage tail never applies its record" {
  let first = @mooncrash.encode_record([@mooncrash.WalOp::Set("a", "1")])
  let second = @mooncrash.encode_record([
    @mooncrash.WalOp::Set("b", "2"),
    @mooncrash.WalOp::Set("c", "3"),
  ])
  let buf = @mooncrash.encode_record([
    @mooncrash.WalOp::Set("a", "1"),
    @mooncrash.WalOp::Set("b", "2"),
    @mooncrash.WalOp::Set("c", "3"),
  ])
  assert_true(buf.length() > first.length())
  for cut = 0; cut < second.length(); cut = cut + 1 {
    let arr = first.to_array()
    for i = 0; i < cut; i = i + 1 {
      arr.push(second[i])
    }
    let image = Bytes::from_array(arr)
    let scan = @mooncrash.scan_wal(image)
    assert_eq(scan.records, 1)
    assert_eq(scan.state, [("a", "1")])
  }
  let edited = second.to_array()
  edited[12] = (edited[12].to_int() ^ 1).to_byte()
  let arr = first.to_array()
  for b in edited {
    arr.push(b)
  }
  let scan = @mooncrash.scan_wal(Bytes::from_array(arr))
  assert_eq(scan.records, 1)
  assert_eq(scan.state, [("a", "1")])
  let arr = first.to_array()
  for b in b"garbage" {
    arr.push(b)
  }
  let scan = @mooncrash.scan_wal(Bytes::from_array(arr))
  assert_eq(scan.records, 1)
  assert_eq(scan.state, [("a", "1")])
}

///|
test "wal: the two modes differ only in durability; clean reads match" {
  let steps = @mooncrash.showcase_workload()
  let safe = @mooncrash.run_campaign(steps, @mooncrash.Durability::SyncEach)
  assert_true(safe.failure_free())
  assert_eq(safe.boundary_total(), steps.length() + 1)
  assert_eq(safe.boundary_passed(), steps.length() + 1)
  assert_eq(safe.in_flight_total(), 15)
  assert_eq(safe.in_flight_passed(), 15)
  assert_eq(safe.total_checks(), 24)

  let lossy = @mooncrash.run_campaign(steps, @mooncrash.Durability::NoSync)
  assert_true(!lossy.failure_free())
  assert_eq(lossy.boundary_total(), steps.length() + 1)
  assert_eq(lossy.boundary_passed(), 2)
  assert_eq(lossy.in_flight_total(), 8)
  assert_eq(lossy.in_flight_passed(), 3)
  assert_eq(lossy.failed_checks(), 12)
  let first = lossy.first_failure()
  assert_true(first is Some(_))
  if first is Some(point) {
    assert_eq(point.step, 1)
    assert_eq(point.detail, Some("missing alpha=1"))
    assert_eq(point.expected, [("alpha", "1")])
    assert_eq(point.actual, [])
  }
}

///|
test "wal: no-sync loses writes, a later flush catches up, later writes fail again" {
  let steps = @mooncrash.showcase_workload()
  let campaign = @mooncrash.run_campaign(steps, @mooncrash.Durability::NoSync)
  assert_eq(campaign.points[0].passed, true)
  assert_eq(campaign.points[1].passed, false)
  assert_eq(campaign.points[5].passed, true)
  assert_eq(campaign.points[6].passed, false)
  assert_eq(campaign.points[8].passed, false)
}

///|
test "torn tail: every byte prefix recovers to a legal prefix state" {
  let report = @mooncrash.torn_tail_report(@mooncrash.showcase_workload())
  assert_eq(report.rejected, 0)
  assert_true(report.failure_free())
  assert_true(report.total_cuts > 200)
}

///|
test "shrink: no-sync failure reduces to a single committed put" {
  let result = @mooncrash.minimize_workload(
    @mooncrash.showcase_workload(),
    @mooncrash.Durability::NoSync,
  )
  assert_true(result.reduced)
  assert_eq(result.original_steps, 8)
  assert_eq(result.minimal_steps, 1)
  assert_eq(result.steps.length(), 1)
  assert_true(result.steps[0] is @mooncrash.Step::Put(_, _))
  assert_eq(result.signature, Some("boundary:missing"))
}

///|
test "reports: JSON records the verdict and a reproducible script" {
  let campaign = @mooncrash.run_campaign(
    @mooncrash.showcase_workload(),
    @mooncrash.Durability::NoSync,
  )
  let json = campaign.to_json()
  assert_true(json.contains("\"schema\": \"mooncrash.campaign.v2\""))
  assert_true(json.contains("\"mode\": \"no_sync\""))
  assert_true(json.contains("\"boundary_failed\": 7"))
  assert_true(json.contains("\"in_flight_failed\": 5"))
  assert_true(json.contains("\"failed_checks\": 12"))
  let shrunk = @mooncrash.minimize_workload(
    @mooncrash.showcase_workload(),
    @mooncrash.Durability::NoSync,
  )
  assert_true(@mooncrash.steps_script(shrunk.steps).has_prefix("put "))
  assert_true(shrunk.to_json().contains("\"signature\": \"boundary:missing\""))
}
