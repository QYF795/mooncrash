///|
/// Errors from the optional vellum adapter. Vellum's disk API is native-only
/// and uses real files/directories rather than the CrashFs model.
pub(all) suberror AdapterError {
  Database(String)
  Io(String)
  Decode(String)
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
  let dir = @fs.tmpdir(prefix="mooncrash-vellum") catch {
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
/// Materialise an image into a fresh directory. The following `observe`
/// opens that directory with the real engine; recovery never reuses a live Db.
pub async fn VellumAdapter::from_image(
  image : Array[(String, Bytes)],
) -> VellumAdapter raise AdapterError {
  let (dir, path) = new_temp_path()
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
  { dir, path, }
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
) -> Unit raise AdapterError {
  let ops : Array[@mooncrash.WalOp] = match step {
    @mooncrash.Step::Put(key, value) => [@mooncrash.WalOp::Set(key, value)]
    @mooncrash.Step::Delete(key) => [@mooncrash.WalOp::Remove(key)]
    @mooncrash.Step::Batch(ops) => ops
    @mooncrash.Step::Flush => []
  }
  if ops.is_empty() {
    return
  }
  let db = @engine.open(self.path) catch {
    error => raise AdapterError::Database(db_error_text(error))
  }
  let txn = db.begin() catch {
    error => raise AdapterError::Database(db_error_text(error))
  }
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
  txn.commit() catch {
    error => raise AdapterError::Database(db_error_text(error))
  }
  db.close() catch {
    error => raise AdapterError::Database(db_error_text(error))
  }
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
  self.failed_points() == 0
}

///|
pub fn VellumReport::to_text(self : VellumReport) -> String {
  let mut out = "vellum@0.5.1 (native): \{self.passed_points()}/\{self.total_points()} confirmed transaction boundaries passed, \{self.failed_points()} failed\n"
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
  step : Int32,
  expected : Array[(String, String)],
  image : Array[(String, Bytes)],
) -> VellumPoint raise AdapterError {
  let recovered = VellumAdapter::from_image(image)
  let actual = recovered.observe()
  @fs.remove(recovered.dir, recursive=true) catch {
    _ => ()
  }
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
  let expected : Array[(String, String)] = []
  let points : Array[VellumPoint] = []
  let mut max_main = 0
  let mut max_files = 0
  let initial_image = adapter.snapshot()
  points.push(check_vellum_boundary(0, expected, initial_image))
  for i = 0; i < steps.length(); i = i + 1 {
    let step = steps[i]
    apply_ops_expected(expected, ops_of_step(step))
    adapter.apply_step(step)
    let image = adapter.snapshot()
    for entry in image {
      if entry.0 == "main" && entry.1.length() > max_main {
        max_main = entry.1.length()
      }
    }
    if image.length() > max_files {
      max_files = image.length()
    }
    points.push(check_vellum_boundary(i + 1, expected, image))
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
  { points, max_main_bytes: max_main, final_main_bytes: final_main, max_files, }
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
