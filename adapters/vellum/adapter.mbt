///|
/// Errors from the optional vellum adapter. Vellum's disk API is native-only
/// and uses real files/directories rather than the CrashFs model.
pub(all) suberror AdapterError {
  Database(String)
  Io(String)
  Decode(String)
}

///|
pub fn AdapterError::message(self : AdapterError) -> String {
  match self {
    Database(text) | Io(text) | Decode(text) => text
  }
}

///|
fn db_error_text(error : @engine.DbError) -> String {
  error.to_string()
}

///|
/// A real filesystem database path plus its sibling `.wal` file. Every
/// `apply` is a separately opened transaction: commit returns only after the
/// engine has written and synced the WAL, page batch and an empty WAL again.
pub(all) struct VellumAdapter {
  dir : String
  path : String
}

///|
async fn new_temp_path() -> (String, String) raise AdapterError {
  let system_dir = try @fs.tmpdir(prefix="mooncrash-vellum") catch {
    _ => ""
  } noraise {
    path => path
  }
  if system_dir != "" {
    return (system_dir, "\{system_dir}/mooncrash.vellum")
  }
  let cwd = match @env.current_dir() {
    Some(path) => path
    None => "."
  }
  let base = match @env.get_env_var("MOONCRASH_VELLUM_TMPDIR") {
    Some(path) => path
    None => cwd
  }
  let suffix = @env.now().to_string() + "-" + @random.int64().to_string()
  let dir = "\{base}/.mooncrash-vellum-\{suffix}"
  @fs.mkdir(dir) catch {
    error => raise AdapterError::Io(error.to_string())
  }
  (dir, "\{dir}/mooncrash.vellum")
}

///|
pub async fn VellumAdapter::new() -> VellumAdapter raise AdapterError {
  let (dir, path) = new_temp_path()
  { dir, path, }
}

///|
async fn read_if_present(path : String) -> Bytes? raise AdapterError {
  let exists = @fs.exists(path) catch {
    error => raise AdapterError::Io(error.to_string())
  }
  if !exists {
    return None
  }
  Some(
    @fs.read_binary(path) catch {
      error => raise AdapterError::Io(error.to_string())
    },
  )
}

///|
/// Capture the engine's actual on-disk files: the page file and its WAL.
/// The names are adapter-local labels; the bytes are copied unchanged.
pub async fn VellumAdapter::snapshot(
  self : VellumAdapter,
) -> Array[(String, Bytes)] raise AdapterError {
  let image : Array[(String, Bytes)] = []
  match read_if_present(self.path) {
    Some(bytes) => image.push(("main", bytes))
    None => ()
  }
  match read_if_present(self.path + ".wal") {
    Some(bytes) => image.push(("wal", bytes))
    None => ()
  }
  image
}

///|
async fn write_bytes(path : String, bytes : Bytes) -> Unit raise AdapterError {
  @fs.write_binary(path, bytes, create_mode=@fs.CreateOrTruncate) catch {
    error => raise AdapterError::Io(error.to_string())
  }
}

///|
async fn write_image_entries(
  path : String,
  image : Array[(String, Bytes)],
) -> Unit raise AdapterError {
  for entry in image {
    let (name, bytes) = entry
    if name == "main" {
      write_bytes(path, bytes)
    } else if name == "wal" {
      write_bytes(path + ".wal", bytes)
    } else {
      raise AdapterError::Decode("unknown vellum snapshot file: \{name}")
    }
  }
}

///|
async fn remove_if_exists(path : String) -> Unit raise AdapterError {
  let exists = @fs.exists(path) catch {
    error => raise AdapterError::Io(error.to_string())
  }
  if exists {
    @fs.remove(path) catch {
      error => raise AdapterError::Io(error.to_string())
    }
  }
}

///|
/// Materialise an image into a fresh directory. The following `observe`
/// opens that directory with the real engine; recovery never reuses a live Db.
pub async fn VellumAdapter::from_image(
  image : Array[(String, Bytes)],
) -> VellumAdapter raise AdapterError {
  let (dir, path) = new_temp_path()
  write_image_entries(path, image)
  { dir, path, }
}

///|
/// Reuse an existing scratch directory: clear both known files, then write
/// the given image. This avoids creating dozens of temporary directories
/// while still reopening a brand-new Db for every boundary.
pub async fn VellumAdapter::load_image(
  self : VellumAdapter,
  image : Array[(String, Bytes)],
) -> Unit raise AdapterError {
  remove_if_exists(self.path)
  remove_if_exists(self.path + ".wal")
  write_image_entries(self.path, image)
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
    Some(i) => ignore(state.remove(i))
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
/// Open the real engine on this adapter's files and read the full state via
/// its public prefix cursor. A fresh Db is used every time this is called.
pub async fn VellumAdapter::observe(
  self : VellumAdapter,
) -> Array[(String, String)] raise AdapterError {
  let db = @engine.open(self.path) catch {
    error => raise AdapterError::Database(db_error_text(error))
  }
  let txn = db.begin() catch {
    error => raise AdapterError::Database(db_error_text(error))
  }
  let cursor = txn.scan_prefix(b"") catch {
    error => raise AdapterError::Database(db_error_text(error))
  }
  let state : Array[(String, String)] = []
  while true {
    let row = cursor.next() catch {
      error => raise AdapterError::Database(db_error_text(error))
    }
    match row {
      None => break
      Some((key, value)) => {
        let text_key = @utf8.decode(key) catch {
          _ => raise AdapterError::Decode("vellum key is not UTF-8")
        }
        let text_value = @utf8.decode(value) catch {
          _ => raise AdapterError::Decode("vellum value is not UTF-8")
        }
        state_put(state, text_key, text_value)
      }
    }
  }
  txn.abort() catch {
    error => raise AdapterError::Database(db_error_text(error))
  }
  db.close() catch {
    error => raise AdapterError::Database(db_error_text(error))
  }
  state_sort(state)
  state
}

///|
/// Apply one step as a real transaction. Commit syncs WAL, writes pages and
/// clears/syncs the WAL; the returned Db is closed before the boundary image
/// is captured. A `Flush` step is a no-op because every vellum commit syncs.
pub async fn VellumAdapter::apply_step(
  self : VellumAdapter,
  step : @mooncrash.Step,
) -> Array[Array[(String, Bytes)]] raise AdapterError {
  let ops : Array[@mooncrash.WalOp] = match step {
    @mooncrash.Step::Put(key, value) => [@mooncrash.WalOp::Set(key, value)]
    @mooncrash.Step::Delete(key) => [@mooncrash.WalOp::Remove(key)]
    @mooncrash.Step::Batch(ops) => ops
    @mooncrash.Step::Flush => []
  }
  let images : Array[Array[(String, Bytes)]] = []
  if ops.is_empty() {
    return images
  }
  let db = @engine.open(self.path) catch {
    error => raise AdapterError::Database(db_error_text(error))
  }
  let txn = db.begin() catch {
    error => raise AdapterError::Database(db_error_text(error))
  }
  images.push(self.snapshot())
  for op in ops {
    match op {
      @mooncrash.WalOp::Set(key, value) =>
        txn.put(@utf8.encode(key), @utf8.encode(value)) catch {
          error => raise AdapterError::Database(db_error_text(error))
        }
      @mooncrash.WalOp::Remove(key) =>
        ignore(
          txn.delete(@utf8.encode(key)) catch {
            error => raise AdapterError::Database(db_error_text(error))
          },
        )
    }
  }
  images.push(self.snapshot())
  txn.commit() catch {
    error => raise AdapterError::Database(db_error_text(error))
  }
  images.push(self.snapshot())
  db.close() catch {
    error => raise AdapterError::Database(db_error_text(error))
  }
  images.push(self.snapshot())
  images
}

///|
pub(all) struct VellumPoint {
  step : Int32
  passed : Bool
  detail : String?
  expected : Array[(String, String)]
  actual : Array[(String, String)]
}

///|
pub(all) struct VellumReport {
  points : Array[VellumPoint]
  in_flight : Array[@mooncrash.InFlightPoint]
  max_main_bytes : Int32
  final_main_bytes : Int32
  max_files : Int32
}

///|
pub fn VellumReport::total_points(self : VellumReport) -> Int32 {
  self.points.length()
}

///|
pub fn VellumReport::passed_points(self : VellumReport) -> Int32 {
  let mut n = 0
  for point in self.points {
    if point.passed {
      n = n + 1
    }
  }
  n
}

///|
pub fn VellumReport::failed_points(self : VellumReport) -> Int32 {
  self.total_points() - self.passed_points()
}

///|
pub fn VellumReport::failure_free(self : VellumReport) -> Bool {
  self.failed_points() == 0 && self.in_flight_failed() == 0
}

///|
pub fn VellumReport::in_flight_total(self : VellumReport) -> Int32 {
  self.in_flight.length()
}

///|
pub fn VellumReport::in_flight_passed(self : VellumReport) -> Int32 {
  let mut n = 0
  for point in self.in_flight {
    if point.passed {
      n = n + 1
    }
  }
  n
}

///|
pub fn VellumReport::in_flight_failed(self : VellumReport) -> Int32 {
  self.in_flight_total() - self.in_flight_passed()
}

///|
pub fn VellumReport::total_checks(self : VellumReport) -> Int32 {
  self.total_points() + self.in_flight_total()
}

///|
pub fn VellumReport::passed_checks(self : VellumReport) -> Int32 {
  self.passed_points() + self.in_flight_passed()
}

///|
pub fn VellumReport::to_adapter_report(
  self : VellumReport,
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
    engine: "vellum@0.5.1 (native)",
    boundary_label: "confirmed transaction boundaries",
    total_steps: self.total_points() - 1,
    points,
    in_flight: self.in_flight,
  }
}

///|
pub fn VellumReport::to_text(self : VellumReport) -> String {
  let mut out = "vellum@0.5.1 (native): \{self.passed_checks()}/\{self.total_checks()} checks passed (\{self.passed_points()}/\{self.total_points()} confirmed transaction boundaries + \{self.in_flight_passed()}/\{self.in_flight_total()} in-flight), \{self.failed_points() + self.in_flight_failed()} failed\n"
  out = out +
    "  real disk files: max \{self.max_files} files, main peak=\{self.max_main_bytes} bytes, final main=\{self.final_main_bytes} bytes"
  for point in self.points {
    if !point.passed {
      out = out + "\n  FAIL step \{point.step}: "
      match point.detail {
        Some(detail) => out = out + detail
        None => out = out + "state differs"
      }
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
fn apply_ops_expected(
  state : Array[(String, String)],
  ops : Array[@mooncrash.WalOp],
) -> Unit {
  for op in ops {
    match op {
      @mooncrash.WalOp::Set(key, value) => state_put(state, key, value)
      @mooncrash.WalOp::Remove(key) => state_delete(state, key)
    }
  }
}

///|
fn ops_of_step(step : @mooncrash.Step) -> Array[@mooncrash.WalOp] {
  match step {
    @mooncrash.Step::Put(key, value) => [@mooncrash.WalOp::Set(key, value)]
    @mooncrash.Step::Delete(key) => [@mooncrash.WalOp::Remove(key)]
    @mooncrash.Step::Batch(ops) => ops
    @mooncrash.Step::Flush => []
  }
}

///|
async fn check_vellum_boundary(
  scratch : VellumAdapter,
  step : Int32,
  expected : Array[(String, String)],
  image : Array[(String, Bytes)],
) -> VellumPoint raise AdapterError {
  scratch.load_image(image)
  let actual = scratch.observe()
  let difference = first_difference(expected, actual)
  let expected_copy : Array[(String, String)] = expected.copy()
  {
    step,
    passed: difference is None,
    detail: difference,
    expected: expected_copy,
    actual,
  }
}

///|
/// Run a complete real-filesystem vellum campaign. Every returned step is
/// acknowledged after commit; at each boundary the adapter re-reads the actual
/// page and WAL files, materialises them in a fresh directory and reopens a
/// new Db there. This is engine recovery against on-disk bytes, not a mock.
pub async fn run_vellum_campaign(
  steps : Array[@mooncrash.Step],
) -> VellumReport raise AdapterError {
  let adapter = VellumAdapter::new()
  let scratch = VellumAdapter::new()
  let expected : Array[(String, String)] = []
  let points : Array[VellumPoint] = []
  let in_flight : Array[@mooncrash.InFlightPoint] = []
  let mut max_main = 0
  let mut max_files = 0
  let initial_image = adapter.snapshot()
  points.push(check_vellum_boundary(scratch, 0, expected, initial_image))
  for i = 0; i < steps.length(); i = i + 1 {
    let step = steps[i]
    let before = expected.copy()
    apply_ops_expected(expected, ops_of_step(step))
    let images = adapter.apply_step(step)
    for j = 0; j < images.length(); j = j + 1 {
      scratch.load_image(images[j])
      let actual = scratch.observe()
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
    for entry in image {
      if entry.0 == "main" && entry.1.length() > max_main {
        max_main = entry.1.length()
      }
    }
    if image.length() > max_files {
      max_files = image.length()
    }
    points.push(check_vellum_boundary(scratch, i + 1, expected, image))
  }
  let last_image = adapter.snapshot()
  let mut final_main = 0
  for entry in last_image {
    if entry.0 == "main" {
      final_main = entry.1.length()
    }
  }
  @fs.remove(adapter.dir, recursive=true) catch {
    _ => ()
  }
  @fs.remove(scratch.dir, recursive=true) catch {
    _ => ()
  }
  {
    points,
    in_flight,
    max_main_bytes: max_main,
    final_main_bytes: final_main,
    max_files,
  }
}

///|
/// Signature-preserving greedy shrink for the async native vellum adapter.
/// Safe workloads return unchanged with signature=None.
pub async fn minimize_vellum_workload(
  steps : Array[@mooncrash.Step],
) -> @mooncrash.ShrinkResult raise AdapterError {
  let original = steps.length()
  let mut current = steps.copy()
  let mut trials = 0
  let target = run_vellum_campaign(current)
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
      if run_vellum_campaign(candidate).to_adapter_report().failure_signature() ==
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
pub fn vellum_workload() -> Array[@mooncrash.Step] {
  @mooncrash.showcase_workload()
}

///|
pub(all) struct VellumUncommittedControl {
  expected : Array[(String, String)]
  actual : Array[(String, String)]
  detail : String?
  caught : Bool
}

///|
/// Deliberately call a put but close without commit. This is not a vellum bug:
/// it proves the adapter does not confuse an unacknowledged transaction with
/// a durable boundary.
pub async fn uncommitted_put_control() -> VellumUncommittedControl raise AdapterError {
  let adapter = VellumAdapter::new()
  let db = @engine.open(adapter.path) catch {
    error => raise AdapterError::Database(db_error_text(error))
  }
  let txn = db.begin() catch {
    error => raise AdapterError::Database(db_error_text(error))
  }
  txn.put(b"ghost", b"1") catch {
    error => raise AdapterError::Database(db_error_text(error))
  }
  db.close() catch {
    error => raise AdapterError::Database(db_error_text(error))
  }
  let image = adapter.snapshot()
  let recovered = VellumAdapter::from_image(image)
  let actual = recovered.observe()
  @fs.remove(recovered.dir, recursive=true) catch {
    _ => ()
  }
  @fs.remove(adapter.dir, recursive=true) catch {
    _ => ()
  }
  let expected = [("ghost", "1")]
  let detail = first_difference(expected, actual)
  { expected, actual, detail, caught: detail is Some(_), }
}
