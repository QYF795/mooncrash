///|
/// Errors from the optional regolith adapter. The core `mooncrash` package
/// does not depend on this module or on regolith.
pub(all) suberror AdapterError {
  Database(String)
  Decode(String)
}

///|
fn db_error_text(error : @engine.DbError) -> String {
  match error {
    @engine.DbError::Io(message) => message
    @engine.DbError::Corrupt(message) => message
    @engine.DbError::Fault(message) => message
  }
}

///|
/// One caller-visible transaction in the regolith workload. It is always a
/// `WriteBatch` followed by `flush`, so the boundary after the step is the
/// engine's process-level durability confirmation point.
pub(all) enum RegolithOp {
  Put(String, String)
  Delete(String)
}

///|
/// Adapter for regolith's public `Db` API over `Storage::Memory`.
///
/// This maps the engine's documented **process-crash** contract to a crash
/// image: a sorted copy of the whole in-memory storage namespace. It is not
/// a model of OS-level fsync durability; regolith 0.5.2 itself declares that
/// level as best-effort only (see the pinned engine's docs/durability.md).
pub(all) struct RegolithAdapter {
  db : @engine.Db
}

///|
fn tuning_options() -> @engine.Options {
  @engine.Options::default()
  .with_compaction_trigger(2)
  .with_l2_size_trigger(1)
  .with_l2_size_ratio(1)
}

///|
pub fn RegolithAdapter::memory() -> RegolithAdapter raise AdapterError {
  let storage = @engine.Storage::Memory(@engine.MemoryStorage::new())
  let db = @engine.Db::open_with_options(storage, tuning_options()) catch {
    error => raise AdapterError::Database(db_error_text(error))
  }
  { db, }
}

///|
/// Capture every stored file in name order. Bytes are immutable, so the
/// resulting array is an independent crash image.
pub fn RegolithAdapter::snapshot(
  self : RegolithAdapter,
) -> Array[(String, Bytes)] raise AdapterError {
  let names = @engine.list(self.db.storage, "") catch {
    error => raise AdapterError::Database(db_error_text(error))
  }
  let image : Array[(String, Bytes)] = []
  for name in names {
    let contents = @engine.read(self.db.storage, name) catch {
      error => raise AdapterError::Database(db_error_text(error))
    }
    match contents {
      Some(bytes) => image.push((name, bytes))
      None => ()
    }
  }
  image
}

///|
/// Reopen a fresh engine on exactly the files in `image`. The input engine
/// is not used for recovery: this is a real `Db::open_with_options` path.
pub fn RegolithAdapter::from_image(
  image : Array[(String, Bytes)],
) -> RegolithAdapter raise AdapterError {
  let storage = @engine.Storage::Memory(@engine.MemoryStorage::new())
  for entry in image {
    let (name, bytes) = entry
    @engine.write(storage, name, bytes) catch {
      error => raise AdapterError::Database(db_error_text(error))
    }
  }
  let db = @engine.Db::open_with_options(storage, tuning_options()) catch {
    error => raise AdapterError::Database(db_error_text(error))
  }
  { db, }
}

///|
/// Apply one confirmed transaction: one atomic `WriteBatch`, then `flush`.
/// The engine's documented contract makes the flush return a process-level
/// durability boundary.
pub fn RegolithAdapter::commit(
  self : RegolithAdapter,
  ops : Array[RegolithOp],
) -> Unit raise AdapterError {
  ignore(self.commit_recording(ops))
}

///|
/// Apply a step while recording adapter-level in-flight snapshots at the
/// public subcall boundaries inside the adapter step: after `Db::write` and
/// after `Db::flush`. This is deeper than a post-step boundary but does not
/// instrument every individual storage write inside those engine calls.
pub fn RegolithAdapter::commit_recording(
  self : RegolithAdapter,
  ops : Array[RegolithOp],
) -> Array[Array[(String, Bytes)]] raise AdapterError {
  let mut batch = @engine.WriteBatch::new()
  for op in ops {
    match op {
      Put(key, value) =>
        batch = batch.put(@utf8.encode(key), @utf8.encode(value))
      Delete(key) => batch = batch.delete(@utf8.encode(key))
    }
  }
  @engine.Db::write(self.db, batch) catch {
    error => raise AdapterError::Database(db_error_text(error))
  }
  let images : Array[Array[(String, Bytes)]] = []
  images.push(self.snapshot())
  @engine.Db::flush(self.db) catch {
    error => raise AdapterError::Database(db_error_text(error))
  }
  images.push(self.snapshot())
  images
}

///|
fn state_sort(state : Array[(String, String)]) -> Unit {
  for i = 1; i < state.length(); i = i + 1 {
    let current = state[i]
    let mut j = i
    while j > 0 && String::lexical_compare(state[j - 1].0, current.0) > 0 {
      state[j] = state[j - 1]
      j = j - 1
    }
    state[j] = current
  }
}

///|
fn state_find(state : Array[(String, String)], key : String) -> Int32? {
  for i = 0; i < state.length(); i = i + 1 {
    if state[i].0 == key {
      return Some(i)
    }
  }
  None
}

///|
fn state_put(
  state : Array[(String, String)],
  key : String,
  value : String,
) -> Unit {
  match state_find(state, key) {
    Some(i) => state[i] = (key, value)
    None => {
      state.push((key, value))
      state_sort(state)
    }
  }
}

///|
fn state_delete(state : Array[(String, String)], key : String) -> Unit {
  match state_find(state, key) {
    Some(i) => state.remove(i) |> ignore
    None => ()
  }
}

///|
fn first_difference(
  expected : Array[(String, String)],
  actual : Array[(String, String)],
) -> String? {
  for item in expected {
    let (key, value) = item
    match state_find(actual, key) {
      None => return Some("missing \{key}=\{value}")
      Some(i) =>
        if actual[i].1 != value {
          return Some(
            "value mismatch for \{key}: expected \{value}, got \{actual[i].1}",
          )
        }
    }
  }
  for item in actual {
    let (key, value) = item
    if state_find(expected, key) is None {
      return Some("unexpected \{key}=\{value}")
    }
  }
  None
}

///|
/// Observe the logical live key/value state through the public scan API.
pub fn RegolithAdapter::observe(
  self : RegolithAdapter,
) -> Array[(String, String)] raise AdapterError {
  let state : Array[(String, String)] = []
  let iterator = @engine.Db::scan(self.db)
  while true {
    match iterator.next() {
      None => break
      Some(entry) =>
        match entry.value {
          Some(bytes) => {
            let key = @utf8.decode(entry.key) catch {
              _ => raise AdapterError::Decode("regolith live key is not UTF-8")
            }
            let value = @utf8.decode(bytes) catch {
              _ =>
                raise AdapterError::Decode("regolith live value is not UTF-8")
            }
            state_put(state, key, value)
          }
          None => ()
        }
    }
  }
  match iterator.error() {
    Some(error) => raise AdapterError::Database(db_error_text(error))
    None => ()
  }
  state_sort(state)
  state
}

///|
pub(all) struct RegolithPoint {
  step : Int32
  passed : Bool
  detail : String?
  expected : Array[(String, String)]
  actual : Array[(String, String)]
}

///|
pub(all) struct RegolithReport {
  points : Array[RegolithPoint]
  in_flight : Array[@mooncrash.InFlightPoint]
  l0_files : Int32
  l1_files : Int32
  l2_files : Int32
  max_l0_files : Int32
  max_l1_files : Int32
  max_l2_files : Int32
}

///|
pub fn RegolithReport::total_points(self : RegolithReport) -> Int32 {
  self.points.length()
}

///|
pub fn RegolithReport::passed_points(self : RegolithReport) -> Int32 {
  let mut n = 0
  for point in self.points {
    if point.passed {
      n = n + 1
    }
  }
  n
}

///|
pub fn RegolithReport::failed_points(self : RegolithReport) -> Int32 {
  self.total_points() - self.passed_points()
}

///|
pub fn RegolithReport::failure_free(self : RegolithReport) -> Bool {
  self.failed_points() == 0 && self.in_flight_failed() == 0
}

///|
pub fn RegolithReport::in_flight_total(self : RegolithReport) -> Int32 {
  self.in_flight.length()
}

///|
pub fn RegolithReport::in_flight_passed(self : RegolithReport) -> Int32 {
  let mut n = 0
  for point in self.in_flight {
    if point.passed {
      n = n + 1
    }
  }
  n
}

///|
pub fn RegolithReport::in_flight_failed(self : RegolithReport) -> Int32 {
  self.in_flight_total() - self.in_flight_passed()
}

///|
pub fn RegolithReport::total_checks(self : RegolithReport) -> Int32 {
  self.total_points() + self.in_flight_total()
}

///|
pub fn RegolithReport::passed_checks(self : RegolithReport) -> Int32 {
  self.passed_points() + self.in_flight_passed()
}

///|
pub fn RegolithReport::to_adapter_report(
  self : RegolithReport,
) -> @mooncrash.AdapterReport {
  let points : Array[@mooncrash.CrashPoint] = []
  for point in self.points {
    points.push({
      step: point.step,
      passed: point.passed,
      detail: point.detail,
      expected: point.expected,
      actual: point.actual,
    })
  }
  {
    engine: "regolith@0.5.2 (Storage::Memory)",
    boundary_label: "confirmed flush boundaries",
    total_steps: self.total_points() - 1,
    points,
    in_flight: self.in_flight,
  }
}

///|
pub fn RegolithReport::to_text(self : RegolithReport) -> String {
  let mut out = "regolith@0.5.2: \{self.passed_checks()}/\{self.total_checks()} checks passed (\{self.passed_points()}/\{self.total_points()} confirmed flush boundaries + \{self.in_flight_passed()}/\{self.in_flight_total()} in-flight), \{self.failed_points() + self.in_flight_failed()} failed\n  file peaks during run: L0=\{self.max_l0_files}, L1=\{self.max_l1_files}, L2=\{self.max_l2_files}; final L0=\{self.l0_files}, L1=\{self.l1_files}, L2=\{self.l2_files}"
  for point in self.points {
    if !point.passed {
      let detail = match point.detail {
        Some(text) => text
        None => "unknown mismatch"
      }
      out = out + "\n  FAIL step \{point.step}: \{detail}"
    }
  }
  for point in self.in_flight {
    if !point.passed {
      let detail = match point.detail {
        Some(text) => text
        None => "in-flight mismatch"
      }
      out = out +
        "\n  FAIL in-flight step \{point.step} op \{point.operation}: \{detail}"
    }
  }
  out
}

///|
fn regolith_state_json(state : Array[(String, String)]) -> @json.Json {
  let items : Array[@json.Json] = []
  for entry in state {
    let (key, value) = entry
    items.push(
      @json.Json::object({
        "key": @json.Json::string(key),
        "value": @json.Json::string(value),
      }),
    )
  }
  @json.Json::array(items)
}

///|
pub fn RegolithReport::to_json(self : RegolithReport) -> String {
  let points : Array[@json.Json] = []
  for point in self.points {
    let detail = match point.detail {
      Some(text) => @json.Json::string(text)
      None => @json.Json::null()
    }
    points.push(
      @json.Json::object({
        "step": @json.Json::number(point.step.to_double()),
        "passed": @json.Json::boolean(point.passed),
        "detail": detail,
        "expected": regolith_state_json(point.expected),
        "actual": regolith_state_json(point.actual),
      }),
    )
  }
  let in_flight_points : Array[@json.Json] = []
  for point in self.in_flight {
    let detail = match point.detail {
      Some(text) => @json.Json::string(text)
      None => @json.Json::null()
    }
    in_flight_points.push(
      @json.Json::object({
        "step": @json.Json::number(point.step.to_double()),
        "operation": @json.Json::number(point.operation.to_double()),
        "passed": @json.Json::boolean(point.passed),
        "detail": detail,
        "expected_before": regolith_state_json(point.expected_before),
        "expected_after": regolith_state_json(point.expected_after),
        "actual": regolith_state_json(point.actual),
      }),
    )
  }
  @json.Json::object({
    "schema": @json.Json::string("mooncrash.regolith.v2"),
    "engine": @json.Json::string("regolith@0.5.2"),
    "storage": @json.Json::string("Storage::Memory"),
    "durability_contract": @json.Json::string(
      "confirmed flush (process-crash level)",
    ),
    "total_points": @json.Json::number(self.total_points().to_double()),
    "passed_points": @json.Json::number(self.passed_points().to_double()),
    "failed_points": @json.Json::number(self.failed_points().to_double()),
    "in_flight_total": @json.Json::number(self.in_flight_total().to_double()),
    "in_flight_passed": @json.Json::number(self.in_flight_passed().to_double()),
    "in_flight_failed": @json.Json::number(self.in_flight_failed().to_double()),
    "total_checks": @json.Json::number(self.total_checks().to_double()),
    "passed_checks": @json.Json::number(self.passed_checks().to_double()),
    "failure_free": @json.Json::boolean(self.failure_free()),
    "max_l0_files": @json.Json::number(self.max_l0_files.to_double()),
    "max_l1_files": @json.Json::number(self.max_l1_files.to_double()),
    "max_l2_files": @json.Json::number(self.max_l2_files.to_double()),
    "final_files": @json.Json::object({
      "l0": @json.Json::number(self.l0_files.to_double()),
      "l1": @json.Json::number(self.l1_files.to_double()),
      "l2": @json.Json::number(self.l2_files.to_double()),
    }),
    "points": @json.Json::array(points),
    "in_flight_points": @json.Json::array(in_flight_points),
  }).stringify(indent=2)
}

///|
/// A deterministic real-engine workload: single-key puts/deletes, one atomic
/// mixed batch, and later overwrite/delete/put transactions. Every step ends
/// in the engine's own `flush` confirmation. Tuning options deliberately
/// lower the compaction thresholds so both L0→L1 and L1→L2 paths participate.
pub fn regolith_workload() -> Array[Array[RegolithOp]] {
  [
    [RegolithOp::Put("alpha", "1")],
    [RegolithOp::Put("beta", "2")],
    [
      RegolithOp::Put("alpha", "11"),
      RegolithOp::Delete("beta"),
      RegolithOp::Put("gamma", "3"),
    ],
    [
      RegolithOp::Put("delta", "4"),
      RegolithOp::Put("gamma", "33"),
      RegolithOp::Put("epsilon", "5"),
    ],
    [RegolithOp::Delete("alpha")],
    [
      RegolithOp::Put("zeta", "6"),
      RegolithOp::Delete("delta"),
      RegolithOp::Put("beta", "22"),
    ],
    [RegolithOp::Put("alpha", "111")],
    [
      RegolithOp::Delete("gamma"),
      RegolithOp::Put("eta", "7"),
      RegolithOp::Put("theta", "8"),
    ],
  ]
}

///|
fn regolith_ops_of_step(step : @mooncrash.Step) -> Array[RegolithOp] {
  match step {
    @mooncrash.Step::Put(key, value) => [RegolithOp::Put(key, value)]
    @mooncrash.Step::Delete(key) => [RegolithOp::Delete(key)]
    @mooncrash.Step::Flush => []
    @mooncrash.Step::Batch(ops) => {
      let mapped : Array[RegolithOp] = []
      for op in ops {
        match op {
          @mooncrash.WalOp::Set(key, value) =>
            mapped.push(RegolithOp::Put(key, value))
          @mooncrash.WalOp::Remove(key) => mapped.push(RegolithOp::Delete(key))
        }
      }
      mapped
    }
  }
}

///|
/// Reuse MoonCrash's deterministic seeded workload as confirmed regolith
/// transactions. A `Flush` step becomes an empty batch followed by flush;
/// every other step becomes one WriteBatch-commit boundary.
pub fn generated_regolith_workload(
  seed : Int32,
  length : Int32,
) -> Array[Array[RegolithOp]] {
  let steps = @mooncrash.generated_workload(seed, length)
  let out : Array[Array[RegolithOp]] = []
  for step in steps {
    out.push(regolith_ops_of_step(step))
  }
  out
}

///|
pub fn run_regolith_campaign(
  steps : Array[Array[RegolithOp]],
) -> RegolithReport raise AdapterError {
  let adapter = RegolithAdapter::memory()
  let expected : Array[(String, String)] = []
  let points : Array[RegolithPoint] = []
  let in_flight : Array[@mooncrash.InFlightPoint] = []
  let mut max_l0 = 0
  let mut max_l1 = 0
  let mut max_l2 = 0
  let mut final_l0 = 0
  let mut final_l1 = 0
  let mut final_l2 = 0
  for i = 0; i < steps.length(); i = i + 1 {
    let before = expected.copy()
    for op in steps[i] {
      match op {
        Put(key, value) => state_put(expected, key, value)
        Delete(key) => state_delete(expected, key)
      }
    }
    let images = adapter.commit_recording(steps[i])
    for j = 0; j < images.length(); j = j + 1 {
      let recovered = RegolithAdapter::from_image(images[j])
      let actual = recovered.observe()
      in_flight.push(
        @mooncrash.make_in_flight_observation(
          i + 1,
          j + 1,
          before,
          expected,
          actual,
        ),
      )
    }
    let image = adapter.snapshot()
    let recovered = RegolithAdapter::from_image(image)
    let actual = recovered.observe()
    let difference = first_difference(expected, actual)
    points.push({
      step: i + 1,
      passed: difference is None,
      detail: difference,
      expected: expected.copy(),
      actual,
    })
    let stats = adapter.db.stats()
    if stats.l0_files > max_l0 {
      max_l0 = stats.l0_files
    }
    if stats.l1_files > max_l1 {
      max_l1 = stats.l1_files
    }
    if stats.l2_files > max_l2 {
      max_l2 = stats.l2_files
    }
    final_l0 = stats.l0_files
    final_l1 = stats.l1_files
    final_l2 = stats.l2_files
  }
  {
    points,
    in_flight,
    l0_files: final_l0,
    l1_files: final_l1,
    l2_files: final_l2,
    max_l0_files: max_l0,
    max_l1_files: max_l1,
    max_l2_files: max_l2,
  }
}

///|
/// Run the real regolith adapter on the common Step workload shape.
pub fn run_regolith_steps(
  steps : Array[@mooncrash.Step],
) -> RegolithReport raise AdapterError {
  let ops_steps : Array[Array[RegolithOp]] = []
  for step in steps {
    ops_steps.push(regolith_ops_of_step(step))
  }
  run_regolith_campaign(ops_steps)
}

///|
/// Signature-preserving greedy shrink for the real regolith adapter using the
/// common AdapterReport failure signature. Safe workloads return unchanged
/// with signature=None.
pub fn minimize_regolith_workload(
  steps : Array[@mooncrash.Step],
) -> @mooncrash.ShrinkResult raise AdapterError {
  let original = steps.length()
  let mut current = steps.copy()
  let mut trials = 0
  let target = run_regolith_steps(current)
    .to_adapter_report()
    .failure_signature()
  if target is None {
    return {
      original_steps: original,
      minimal_steps: original,
      trials: 0,
      reduced: false,
      steps: current,
      signature: target,
    }
  }
  let mut changed = true
  while changed {
    changed = false
    let mut i = 0
    while i < current.length() {
      let candidate : Array[@mooncrash.Step] = []
      for j = 0; j < current.length(); j = j + 1 {
        if j != i {
          candidate.push(current[j])
        }
      }
      trials = trials + 1
      if run_regolith_steps(candidate).to_adapter_report().failure_signature() ==
        target {
        current = candidate
        changed = true
      } else {
        i = i + 1
      }
    }
  }
  {
    original_steps: original,
    minimal_steps: current.length(),
    trials,
    reduced: current.length() < original,
    steps: current,
    signature: target,
  }
}

///|
pub(all) struct RegolithStress {
  campaigns : Int32
  boundaries : Int32
  passed : Int32
  failed : Int32
  in_flight_checks : Int32
  in_flight_failed : Int32
  max_l0_files : Int32
  max_l1_files : Int32
  max_l2_files : Int32
  seed : Int32
  steps_per_seed : Int32
}

///|
pub fn RegolithStress::to_text(self : RegolithStress) -> String {
  "regolith stress: \{self.passed}/\{self.boundaries} confirmed boundaries and \{self.in_flight_checks - self.in_flight_failed}/\{self.in_flight_checks} in-flight checks passed across \{self.campaigns} campaigns (seed \{self.seed}..\{self.seed + self.campaigns - 1}, \{self.steps_per_seed} steps each), \{self.failed + self.in_flight_failed} failed\n  compaction peaks: L0=\{self.max_l0_files}, L1=\{self.max_l1_files}, L2=\{self.max_l2_files}"
}

///|
pub fn RegolithStress::failure_free(self : RegolithStress) -> Bool {
  self.failed == 0 && self.in_flight_failed == 0
}

///|
/// Deterministic real-engine pressure: convert seeds 1..seed_count of the
/// MoonCrash generator into confirmed regolith transactions and reopen from a
/// fresh Storage::Memory snapshot after every flush boundary.
pub fn run_regolith_stress(
  seed_count : Int32,
  length : Int32,
) -> RegolithStress raise AdapterError {
  let mut boundaries = 0
  let mut passed = 0
  let mut failed = 0
  let mut in_flight_checks = 0
  let mut in_flight_failed = 0
  let mut max_l0 = 0
  let mut max_l1 = 0
  let mut max_l2 = 0
  for seed = 1; seed <= seed_count; seed = seed + 1 {
    let report = run_regolith_campaign(
      generated_regolith_workload(seed, length),
    )
    boundaries = boundaries + report.total_points()
    passed = passed + report.passed_points()
    failed = failed + report.failed_points()
    in_flight_checks = in_flight_checks + report.in_flight_total()
    in_flight_failed = in_flight_failed + report.in_flight_failed()
    if report.max_l0_files > max_l0 {
      max_l0 = report.max_l0_files
    }
    if report.max_l1_files > max_l1 {
      max_l1 = report.max_l1_files
    }
    if report.max_l2_files > max_l2 {
      max_l2 = report.max_l2_files
    }
  }
  {
    campaigns: seed_count,
    boundaries,
    passed,
    failed,
    in_flight_checks,
    in_flight_failed,
    max_l0_files: max_l0,
    max_l1_files: max_l1,
    max_l2_files: max_l2,
    seed: 1,
    steps_per_seed: length,
  }
}

///|
pub(all) struct UnflushedControl {
  expected : Array[(String, String)]
  actual : Array[(String, String)]
  detail : String?
  caught : Bool
}

///|
/// Deliberately wrong confirmation boundary: call `Db::put`, do not call the
/// required `flush`, snapshot, and reopen. The returned control is "caught"
/// when the expected acknowledged value is absent after recovery.
///
/// This is not a bug report against regolith: its published contract says a
/// flush is the confirmation point. It proves the adapter is not accidentally
/// treating an unconfirmed in-memory write as durable.
pub fn unflushed_put_control() -> UnflushedControl raise AdapterError {
  let adapter = RegolithAdapter::memory()
  @engine.Db::put(adapter.db, @utf8.encode("ghost"), @utf8.encode("1")) catch {
    error => raise AdapterError::Database(db_error_text(error))
  }
  let recovered = RegolithAdapter::from_image(adapter.snapshot())
  let actual = recovered.observe()
  let expected : Array[(String, String)] = [("ghost", "1")]
  let detail = first_difference(expected, actual)
  { expected, actual, detail, caught: detail is Some(_), }
}
