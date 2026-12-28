///|
/// Result of one real-engine torn-write probe through regolith's public
/// FailpointStorage. This is a targeted internal-write fault, not a claim
/// that every storage call inside every regolith step was enumerated.
pub(all) struct RegolithFailpointProbe {
  name : String
  fired : Bool
  error_seen : Bool
  passed : Bool
  actual : Array[(String, String)]
  detail : String?
}

///|
pub fn RegolithFailpointProbe::to_text(self : RegolithFailpointProbe) -> String {
  let detail = match self.detail {
    Some(text) => text
    None => "none"
  }
  "\{self.name}: fired=\{self.fired}, error_seen=\{self.error_seen}, passed=\{self.passed}, detail=\{detail}"
}

///|
fn failpoint_batch(entries : Array[(String, String)]) -> @engine.WriteBatch {
  let mut batch = @engine.WriteBatch::new()
  for entry in entries {
    batch = batch.put(@utf8.encode(entry.0), @utf8.encode(entry.1))
  }
  batch
}

///|
fn failpoint_storage_snapshot(
  fp : @engine.FailpointStorage,
) -> Array[(String, Bytes)] raise AdapterError {
  let storage = @engine.Storage::Failpoint(fp)
  let names = @engine.list(storage, "") catch {
    error => raise AdapterError::Database(db_error_text(error))
  }
  let image : Array[(String, Bytes)] = []
  for name in names {
    let bytes = @engine.read(storage, name) catch {
      error => raise AdapterError::Database(db_error_text(error))
    }
    match bytes {
      Some(data) => image.push((name, data))
      None => ()
    }
  }
  image
}

///|
/// Commit alpha=1 normally, then arm a **TornWrite** on the next WAL write
/// and attempt a second transaction (beta=2). The engine should reject the
/// torn WAL frame and recovery should be either the before state or the
/// fully committed after state, never a partial key/value subset.
pub fn regolith_torn_wal_probe() -> RegolithFailpointProbe raise AdapterError {
  let fp = @engine.FailpointStorage::new()
  let storage = @engine.Storage::Failpoint(fp)
  let db = @engine.Db::open_with_options(storage, tuning_options()) catch {
    error => raise AdapterError::Database(db_error_text(error))
  }
  @engine.Db::write(db, failpoint_batch([("alpha", "1")])) catch {
    error => raise AdapterError::Database(db_error_text(error))
  }
  @engine.Db::flush(db) catch {
    error => raise AdapterError::Database(db_error_text(error))
  }
  let before = [("alpha", "1")]
  let after = [("alpha", "1"), ("beta", "2")]
  fp.arm_on(@engine.FaultKind::TornWrite, "WAL")
  let mut error_seen = false
  try {
    @engine.Db::write(db, failpoint_batch([("beta", "2")]))
    @engine.Db::flush(db)
  } catch {
    _ => error_seen = true
  }
  fp.disarm()
  let image = failpoint_storage_snapshot(fp)
  let recovered = RegolithAdapter::from_image(image)
  let actual = recovered.observe()
  let passed = first_difference(before, actual) is None ||
    first_difference(after, actual) is None
  let message = match first_difference(before, actual) {
    Some(text) => text
    None => "unknown mismatch"
  }
  let detail : String? = if passed {
    None
  } else {
    Some("recovered state is neither before nor after: " + message)
  }
  {
    name: "regolith_torn_wal",
    fired: fp.fired.val,
    error_seen,
    passed,
    actual,
    detail,
  }
}
