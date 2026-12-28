///|
fn has_flag(args : Array[String], flag : String) -> Bool {
  for arg in args {
    if arg == flag {
      return true
    }
  }
  false
}

///|
fn command_of(args : Array[String]) -> String {
  for arg in args {
    if arg == "selftest" ||
      arg == "demo" ||
      arg == "torn" ||
      arg == "shrink" ||
      arg == "stress" ||
      arg == "controls" ||
      arg == "partial" ||
      arg == "help" {
      return arg
    }
  }
  "demo"
}

///|
fn print_help() -> Unit {
  println(
    "MoonCrash 0.4.0 - crash-boundary testing for durable MoonBit code\n\nCommands:\n  demo [--json]      run safe, lossy and adversarial demonstrations\n  selftest [--json]  assert that the harness catches all negative controls\n  torn [--json]      run the byte-prefix torn-tail check\n  shrink [--json]    reduce the no-sync counterexample, keeping its signature\n  stress [--json]    run 32 deterministic generated workloads\n  controls [--json]  run directory-sync and wrong-overwrite negative controls\n  partial [--json]   run the per-write partial-record oracle\n  help               show this text",
  )
}

///|
fn demo_command(as_json : Bool) -> Int32 raise @mooncrash.FsError {
  let steps = @mooncrash.showcase_workload()
  let safe = @mooncrash.run_campaign(steps, @mooncrash.Durability::SyncEach)
  let lossy = @mooncrash.run_campaign(steps, @mooncrash.Durability::NoSync)
  let split = @mooncrash.run_campaign(
    @mooncrash.batch_workload(),
    @mooncrash.Durability::SplitBatch,
  )
  let torn = @mooncrash.torn_tail_report(steps)
  let shrunk = @mooncrash.minimize_workload(
    steps,
    @mooncrash.Durability::NoSync,
  )
  let verdict_ok = safe.failure_free() &&
    !lossy.failure_free() &&
    split.boundary_failed() == 0 &&
    split.in_flight_failed() > 0 &&
    torn.failure_free() &&
    shrunk.reduced
  if as_json {
    println(
      "{\n\"schema\": \"mooncrash.demo.v2\",\n\"verdict_ok\": " +
      (if verdict_ok { "true" } else { "false" }) +
      ",\n\"safe\": " +
      safe.to_json() +
      ",\n\"negative_control\": " +
      lossy.to_json() +
      ",\n\"split_batch_negative_control\": " +
      split.to_json() +
      ",\n\"torn_tail\": " +
      torn.to_json() +
      ",\n\"shrink\": " +
      shrunk.to_json() +
      "\n}",
    )
  } else {
    println("MoonCrash 0.4.0 - reference WAL demonstration")
    println(
      "workload: \{steps.length()} steps, checked at every step boundary plus in-flight filesystem mutations",
    )
    println("")
    println(safe.to_text())
    println("")
    println(lossy.to_text())
    println("")
    println("split-batch adversarial policy on 3-step batch workload:")
    println(split.to_text())
    println("")
    println(torn.summary())
    println(shrunk.to_text())
    println("")
    if verdict_ok {
      println(
        "VERDICT: PASS - safe passes; no-sync and split-batch negative controls are caught.",
      )
    } else {
      println(
        "VERDICT: FAIL - the harness or a reference expectation is wrong.",
      )
    }
  }
  if verdict_ok {
    0
  } else {
    1
  }
}

///|
fn selftest_command(as_json : Bool) -> Int32 raise @mooncrash.FsError {
  let steps = @mooncrash.showcase_workload()
  let safe = @mooncrash.run_campaign(steps, @mooncrash.Durability::SyncEach)
  let lossy = @mooncrash.run_campaign(steps, @mooncrash.Durability::NoSync)
  let split_steps = @mooncrash.batch_workload()
  let split = @mooncrash.run_campaign(
    split_steps,
    @mooncrash.Durability::SplitBatch,
  )
  let split_shrunk = @mooncrash.minimize_workload(
    split_steps,
    @mooncrash.Durability::SplitBatch,
  )
  let torn = @mooncrash.torn_tail_report(steps)
  let shrunk = @mooncrash.minimize_workload(
    steps,
    @mooncrash.Durability::NoSync,
  )
  let dir_safe = @mooncrash.rename_publish_control(
    steps,
    @mooncrash.RenamePolicy::Synced,
  )
  let dir_missing = @mooncrash.rename_publish_control(
    steps,
    @mooncrash.RenamePolicy::MissingSyncDir,
  )
  let overwrite = @mooncrash.wrong_overwrite_control(steps)
  let partial = @mooncrash.partial_write_report(steps)
  let regolith_torn_ok = try {
    let probe = @regolith.regolith_torn_wal_probe()
    probe.fired &&
    probe.error_seen &&
    probe.passed &&
    probe.actual == [("alpha", "1")]
  } catch {
    _ => false
  }
  let first_is_step_one = match lossy.first_failure() {
    Some(point) => point.step == 1 && point.detail == Some("missing alpha=1")
    None => false
  }
  let split_shape_ok = split.boundary_failed() == 0 &&
    split.in_flight_failed() > 0 &&
    !split.failure_free()
  let split_shrink_ok = split_shrunk.reduced &&
    split_shrunk.signature == Some("in_flight:discontinuity") &&
    split_shrunk.minimal_steps == 1
  let checks = [
    (
      "safe policy passes every boundary and in-flight check",
      safe.failure_free(),
    ),
    ("no-sync negative control is rejected", !lossy.failure_free()),
    ("first no-sync failure is step 1: missing alpha=1", first_is_step_one),
    (
      "split-batch passes whole-step boundaries but fails in-flight atomicity", split_shape_ok,
    ),
    ("torn-tail scan accepts every byte prefix", torn.failure_free()),
    (
      "shrinker preserves the boundary:missing failure signature",
      shrunk.reduced &&
      shrunk.minimal_steps < shrunk.original_steps &&
      shrunk.signature == Some("boundary:missing"),
    ),
    (
      "shrinker preserves in_flight:discontinuity for split-batch", split_shrink_ok,
    ),
    (
      "rename publish with sync_dir passes every boundary and in-flight check",
      dir_safe.failure_free(),
    ),
    ("missing-sync_dir negative control is rejected", dir_missing.detected()),
    ("wrong-overwrite negative control is rejected", overwrite.detected()),
    (
      "partial-write oracle accepts every record cut on every write",
      partial.failure_free() &&
      partial.write_points == 7 &&
      partial.cuts_checked == 221,
    ),
    (
      "regolith FailpointStorage TornWrite recovers to before state", regolith_torn_ok,
    ),
  ]
  let mut ok = true
  for item in checks {
    if !item.1 {
      ok = false
    }
  }
  if as_json {
    let items : Array[String] = []
    for item in checks {
      items.push(
        "{\"name\": \"\{item.0}\", \"passed\": " +
        (if item.1 { "true" } else { "false" }) +
        "}",
      )
    }
    let joined = items.join(",\n  ")
    println(
      "{\n  \"schema\": \"mooncrash.selftest.v2\",\n  \"ok\": " +
      (if ok { "true" } else { "false" }) +
      ",\n  \"checks\": [\n  " +
      joined +
      "\n  ]\n}",
    )
  } else {
    println("MoonCrash selftest")
    for item in checks {
      println((if item.1 { "PASS " } else { "FAIL " }) + item.0)
    }
    println(if ok { "SELFTEST: PASS" } else { "SELFTEST: FAIL" })
  }
  if ok {
    0
  } else {
    1
  }
}

///|
fn torn_command(as_json : Bool) -> Int32 raise @mooncrash.FsError {
  let report = @mooncrash.torn_tail_report(@mooncrash.showcase_workload())
  if as_json {
    println(report.to_json())
  } else {
    println(report.summary())
  }
  if report.failure_free() {
    0
  } else {
    1
  }
}

///|
fn shrink_command(as_json : Bool) -> Int32 raise @mooncrash.FsError {
  let result = @mooncrash.minimize_workload(
    @mooncrash.showcase_workload(),
    @mooncrash.Durability::NoSync,
  )
  if as_json {
    println(result.to_json())
  } else {
    println(result.to_text())
  }
  if result.reduced {
    0
  } else {
    1
  }
}

///|
fn stress_command(as_json : Bool) -> Int32 raise @mooncrash.FsError {
  let seeds = 32
  let length = 24
  let mut safe_passed = 0
  let mut negative_caught = 0
  let mut split_caught = 0
  let mut boundary_checks = 0
  let mut in_flight_checks = 0
  for seed = 1; seed <= seeds; seed = seed + 1 {
    let steps = @mooncrash.generated_workload(seed, length)
    let safe = @mooncrash.run_campaign(steps, @mooncrash.Durability::SyncEach)
    let lossy = @mooncrash.run_campaign(steps, @mooncrash.Durability::NoSync)
    let split = @mooncrash.run_campaign(
      steps,
      @mooncrash.Durability::SplitBatch,
    )
    if safe.failure_free() {
      safe_passed = safe_passed + 1
    }
    if !lossy.failure_free() && !lossy.points[length].passed {
      negative_caught = negative_caught + 1
    }
    if split.boundary_failed() == 0 && split.in_flight_failed() > 0 {
      split_caught = split_caught + 1
    }
    boundary_checks = boundary_checks + safe.boundary_total()
    in_flight_checks = in_flight_checks + safe.in_flight_total()
  }
  let ok = safe_passed == seeds && negative_caught == seeds && split_caught > 0
  if as_json {
    println(
      "{\n  \"schema\": \"mooncrash.stress.v3\",\n  \"seeds\": \{seeds},\n  \"steps_per_seed\": \{length},\n  \"safe_campaigns_passed\": \{safe_passed},\n  \"negative_controls_caught\": \{negative_caught},\n  \"split_batch_cases_caught\": \{split_caught},\n  \"boundary_checks\": \{boundary_checks},\n  \"in_flight_checks\": \{in_flight_checks},\n  \"total_checks\": \{boundary_checks + in_flight_checks},\n  \"ok\": " +
      (if ok { "true" } else { "false" }) +
      "\n}",
    )
  } else {
    println("MoonCrash stress")
    println("seeds: \{seeds}, steps per seed: \{length}")
    println(
      "safe campaigns: \{safe_passed}/\{seeds} (\{boundary_checks} boundary + \{in_flight_checks} in-flight checks, 0 failed)",
    )
    println(
      "no-sync negative controls detected at last boundary: \{negative_caught}/\{seeds}",
    )
    println(
      "split-batch whole-boundary pass but in-flight failure: \{split_caught}/\{seeds}",
    )
    println(if ok { "STRESS: PASS" } else { "STRESS: FAIL" })
  }
  if ok {
    0
  } else {
    1
  }
}

///|
fn dispatch(command : String, as_json : Bool) -> Int32 raise @mooncrash.FsError {
  match command {
    "demo" => demo_command(as_json)
    "selftest" => selftest_command(as_json)
    "torn" => torn_command(as_json)
    "shrink" => shrink_command(as_json)
    "stress" => stress_command(as_json)
    "controls" => controls_command(as_json)
    "partial" => partial_command(as_json)
    "help" => {
      print_help()
      0
    }
    _ => {
      print_help()
      2
    }
  }
}

///|
fn controls_command(as_json : Bool) -> Int32 raise @mooncrash.FsError {
  let steps = @mooncrash.showcase_workload()
  let safe = @mooncrash.rename_publish_control(
    steps,
    @mooncrash.RenamePolicy::Synced,
  )
  let missing = @mooncrash.rename_publish_control(
    steps,
    @mooncrash.RenamePolicy::MissingSyncDir,
  )
  let overwrite = @mooncrash.wrong_overwrite_control(steps)
  let ok = safe.failure_free() && missing.detected() && overwrite.detected()
  if as_json {
    println(
      "{\n  \"schema\": \"mooncrash.controls.v1\",\n  \"ok\": " +
      (if ok { "true" } else { "false" }) +
      ",\n  \"safe\": " +
      safe.to_json() +
      ",\n  \"missing_sync_dir\": " +
      missing.to_json() +
      ",\n  \"wrong_overwrite\": " +
      overwrite.to_json() +
      "\n}",
    )
  } else {
    println("MoonCrash negative controls")
    println(safe.to_text())
    println(missing.to_text())
    println(overwrite.to_text())
    println(if ok { "CONTROLS: PASS" } else { "CONTROLS: FAIL" })
  }
  if ok {
    0
  } else {
    1
  }
}

///|
fn partial_command(as_json : Bool) -> Int32 raise @mooncrash.FsError {
  let report = @mooncrash.partial_write_report(@mooncrash.showcase_workload())
  if as_json {
    println(report.to_json())
  } else {
    println("MoonCrash partial-write oracle")
    println(report.summary())
  }
  if report.failure_free() {
    0
  } else {
    1
  }
}

///|
fn main {
  let args = @env.args()
  let command = command_of(args)
  let as_json = has_flag(args, "--json")
  let code = dispatch(command, as_json) catch {
    _ => {
      println("MoonCrash: filesystem model operation failed")
      1
    }
  }
  if code != 0 {
    @env.exit(code)
  }
}
