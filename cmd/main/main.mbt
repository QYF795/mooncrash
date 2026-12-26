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
      arg == "help" {
      return arg
    }
  }
  "demo"
}

///|
fn print_help() -> Unit {
  println(
    "MoonCrash 0.1.0 - crash-boundary testing for durable MoonBit code\n\nCommands:\n  demo [--json]      run safe, lossy and torn-tail demonstrations\n  selftest [--json]  assert that the harness catches the negative control\n  torn [--json]      run the byte-prefix torn-tail check\n  shrink [--json]    reduce the no-sync counterexample\n  stress [--json]    run 32 deterministic generated workloads\n  help               show this text",
  )
}

///|
fn demo_command(as_json : Bool) -> Int32 raise @mooncrash.FsError {
  let steps = @mooncrash.showcase_workload()
  let safe = @mooncrash.run_campaign(steps, @mooncrash.Durability::SyncEach)
  let lossy = @mooncrash.run_campaign(steps, @mooncrash.Durability::NoSync)
  let torn = @mooncrash.torn_tail_report(steps)
  let shrunk = @mooncrash.minimize_workload(
    steps,
    @mooncrash.Durability::NoSync,
  )
  let verdict_ok = safe.failure_free() &&
    !lossy.failure_free() &&
    torn.failure_free() &&
    shrunk.reduced
  if as_json {
    println(
      "{\n\"schema\": \"mooncrash.demo.v1\",\n\"verdict_ok\": " +
      (if verdict_ok { "true" } else { "false" }) +
      ",\n\"safe\": " +
      safe.to_json() +
      ",\n\"negative_control\": " +
      lossy.to_json() +
      ",\n\"torn_tail\": " +
      torn.to_json() +
      ",\n\"shrink\": " +
      shrunk.to_json() +
      "\n}",
    )
  } else {
    println("MoonCrash 0.1.0 - reference WAL demonstration")
    println(
      "workload: \{steps.length()} steps, checked at every step boundary plus the initial boundary",
    )
    println("")
    println(safe.to_text())
    println("")
    println(lossy.to_text())
    println("")
    println(torn.summary())
    println(shrunk.to_text())
    println("")
    if verdict_ok {
      println(
        "VERDICT: PASS - safe policy survives every boundary; no-sync negative control is caught and shrunk.",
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
  let torn = @mooncrash.torn_tail_report(steps)
  let shrunk = @mooncrash.minimize_workload(
    steps,
    @mooncrash.Durability::NoSync,
  )
  let first_is_step_one = match lossy.first_failure() {
    Some(point) => point.step == 1 && point.detail == Some("missing alpha=1")
    None => false
  }
  let checks = [
    ("safe policy passes every crash boundary", safe.failure_free()),
    ("no-sync negative control is rejected", !lossy.failure_free()),
    ("first no-sync failure is step 1: missing alpha=1", first_is_step_one),
    ("torn-tail scan accepts every byte prefix", torn.failure_free()),
    (
      "shrinker finds a smaller still-failing workload",
      shrunk.reduced && shrunk.minimal_steps < shrunk.original_steps,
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
      "{\n  \"schema\": \"mooncrash.selftest.v1\",\n  \"ok\": " +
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
  let mut safe_points = 0
  for seed = 1; seed <= seeds; seed = seed + 1 {
    let steps = @mooncrash.generated_workload(seed, length)
    let safe = @mooncrash.run_campaign(steps, @mooncrash.Durability::SyncEach)
    let lossy = @mooncrash.run_campaign(steps, @mooncrash.Durability::NoSync)
    if safe.failure_free() {
      safe_passed = safe_passed + 1
    }
    if !lossy.failure_free() && !lossy.points[length].passed {
      negative_caught = negative_caught + 1
    }
    safe_points = safe_points + safe.total_points()
  }
  let ok = safe_passed == seeds && negative_caught == seeds
  if as_json {
    println(
      "{\n  \"schema\": \"mooncrash.stress.v1\",\n  \"seeds\": \{seeds},\n  \"steps_per_seed\": \{length},\n  \"safe_campaigns_passed\": \{safe_passed},\n  \"negative_controls_caught\": \{negative_caught},\n  \"safe_points_checked\": \{safe_points},\n  \"ok\": " +
      (if ok { "true" } else { "false" }) +
      "\n}",
    )
  } else {
    println("MoonCrash stress")
    println("seeds: \{seeds}, steps per seed: \{length}")
    println(
      "safe campaigns: \{safe_passed}/\{seeds} (\{safe_points} crash points, 0 failed)",
    )
    println(
      "no-sync negative controls detected at last boundary: \{negative_caught}/\{seeds}",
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
