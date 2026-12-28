///|
/// Outcome of an adversarial engine that is deliberately wrong. A negative
/// control is useful only when the oracle reports at least one failed check.
pub(all) struct NegativeControlReport {
  name : String
  boundary_total : Int32
  boundary_passed : Int32
  boundary_failed : Int32
  in_flight_total : Int32
  in_flight_passed : Int32
  in_flight_failed : Int32
  first_failure : String?
}

///|
pub fn NegativeControlReport::passed_checks(
  self : NegativeControlReport,
) -> Int32 {
  self.boundary_passed + self.in_flight_passed
}

///|
pub fn NegativeControlReport::total_checks(
  self : NegativeControlReport,
) -> Int32 {
  self.boundary_total + self.in_flight_total
}

///|
pub fn NegativeControlReport::detected(self : NegativeControlReport) -> Bool {
  self.boundary_failed + self.in_flight_failed > 0
}

///|
pub fn NegativeControlReport::failure_free(
  self : NegativeControlReport,
) -> Bool {
  !self.detected()
}

///|
pub fn NegativeControlReport::failure_signature(
  self : NegativeControlReport,
) -> String? {
  if !self.detected() {
    return None
  }
  match self.first_failure {
    Some(detail) =>
      if detail.has_prefix("missing ") {
        Some("boundary:missing")
      } else if detail.has_prefix("value mismatch") {
        Some("boundary:value_mismatch")
      } else if detail.has_prefix("unexpected ") {
        Some("boundary:unexpected")
      } else if detail.has_prefix("in-flight discontinuity") {
        Some("in_flight:discontinuity")
      } else {
        Some("boundary:other")
      }
    None => Some("boundary:other")
  }
}

///|
pub fn NegativeControlReport::to_json(self : NegativeControlReport) -> String {
  let first = match self.first_failure {
    Some(text) => @json.Json::string(text)
    None => @json.Json::null()
  }
  let signature = match self.failure_signature() {
    Some(text) => @json.Json::string(text)
    None => @json.Json::null()
  }
  @json.Json::object({
    "schema": @json.Json::string("mooncrash.negative_control.v1"),
    "name": @json.Json::string(self.name),
    "boundary_total": @json.Json::number(self.boundary_total.to_double()),
    "boundary_passed": @json.Json::number(self.boundary_passed.to_double()),
    "boundary_failed": @json.Json::number(self.boundary_failed.to_double()),
    "in_flight_total": @json.Json::number(self.in_flight_total.to_double()),
    "in_flight_passed": @json.Json::number(self.in_flight_passed.to_double()),
    "in_flight_failed": @json.Json::number(self.in_flight_failed.to_double()),
    "total_checks": @json.Json::number(self.total_checks().to_double()),
    "passed_checks": @json.Json::number(self.passed_checks().to_double()),
    "detected": @json.Json::boolean(self.detected()),
    "failure_signature": signature,
    "first_failure": first,
  }).stringify(indent=2)
}

///|
pub fn NegativeControlReport::to_text(self : NegativeControlReport) -> String {
  let first = match self.first_failure {
    Some(text) => text
    None => "none"
  }
  "\{self.name}: \{self.passed_checks()}/\{self.total_checks()} checks passed (boundary \{self.boundary_passed}/\{self.boundary_total}, in-flight \{self.in_flight_passed}/\{self.in_flight_total}), detected=\{self.detected()}, first=\{first}"
}

///|
fn step_ops(step : Step) -> Array[WalOp] {
  match step {
    Put(key, value) => [WalOp::Set(key, value)]
    Delete(key) => [WalOp::Remove(key)]
    Batch(ops) => ops
    Flush => []
  }
}

///|
fn control_report(
  name : String,
  points : Array[CrashPoint],
  in_flight : Array[InFlightPoint],
) -> NegativeControlReport {
  let mut boundary_passed = 0
  let mut in_flight_passed = 0
  let mut first_failure : String? = None
  for point in points {
    if point.passed {
      boundary_passed = boundary_passed + 1
    } else if first_failure is None {
      first_failure = match point.detail {
        Some(detail) => Some(detail)
        None => Some("state differs")
      }
    }
  }
  for point in in_flight {
    if point.passed {
      in_flight_passed = in_flight_passed + 1
    } else if first_failure is None {
      first_failure = point.detail
    }
  }
  {
    name,
    boundary_total: points.length(),
    boundary_passed,
    boundary_failed: points.length() - boundary_passed,
    in_flight_total: in_flight.length(),
    in_flight_passed,
    in_flight_failed: in_flight.length() - in_flight_passed,
    first_failure,
  }
}

///|
pub(all) enum RenamePolicy {
  /// Correct atomic publish: persist file bytes, rename over the old name,
  /// then persist the directory entry with sync_dir.
  Synced
  /// Deliberately omit the final sync_dir after rename. The new file bytes
  /// are durable under their new inode, but the durable directory still
  /// points at the old inode.
  MissingSyncDir
}

///|
fn rename_policy_label(policy : RenamePolicy) -> String {
  match policy {
    Synced => "rename_publish_synced"
    MissingSyncDir => "rename_publish_missing_sync_dir"
  }
}

///|
/// A small rename-to-publish WAL store. Every commit writes a whole new WAL
/// image to `wal.next`, syncs it, renames it over `wal`, and (when correct)
/// syncs the directory entry. `MissingSyncDir` is a realistic negative
/// control for forgetting the directory barrier: the file was synced, but
/// after a crash the old directory entry still selects the previous inode.
pub fn rename_publish_control(
  steps : Array[Step],
  policy : RenamePolicy,
) -> NegativeControlReport raise FsError {
  let fs = CrashFs::new([("wal", b"")])
  let mut expected : State = []
  let points : Array[CrashPoint] = []
  let in_flight : Array[InFlightPoint] = []
  points.push(make_point(0, expected, recover_wal_image(fs.crash_image())))
  for i = 0; i < steps.length(); i = i + 1 {
    let step = steps[i]
    let before = state_clone(expected)
    let next = state_clone(expected)
    step.apply(next)
    fs.begin_step_recording()
    match step {
      Flush => fs.sync_file("wal")
      _ => {
        let old = fs.read("wal")
        let record = encode_record(step_ops(step))
        let buf = @buffer.Buffer(capacity=old.length() + record.length())
        buf.write_bytesview(old)
        buf.write_bytesview(record)
        fs.create("wal.next")
        fs.write("wal.next", 0, buf.to_bytes())
        fs.sync_file("wal.next")
        fs.rename("wal.next", "wal")
        match policy {
          Synced => fs.sync_dir()
          MissingSyncDir => ()
        }
      }
    }
    let images = fs.take_recorded_images()
    for j = 0; j < images.length(); j = j + 1 {
      in_flight.push(
        make_in_flight_point(
          i + 1,
          j + 1,
          before,
          next,
          recover_wal_image(images[j]),
        ),
      )
    }
    expected = next
    points.push(
      make_point(i + 1, expected, recover_wal_image(fs.crash_image())),
    )
  }
  control_report(rename_policy_label(policy), points, in_flight)
}

///|
/// A deliberately wrong in-place WAL writer. It reuses the previous record's
/// slots from offset zero instead of appending: after the first update, a
/// later shorter record can leave stale bytes, and earlier history is lost.
/// The boundary oracle must report the missing/mismatched state.
pub fn wrong_overwrite_control(
  steps : Array[Step],
) -> NegativeControlReport raise FsError {
  let fs = CrashFs::new([("wal", b"")])
  let mut expected : State = []
  let points : Array[CrashPoint] = []
  let in_flight : Array[InFlightPoint] = []
  points.push(make_point(0, expected, recover_wal_image(fs.crash_image())))
  for i = 0; i < steps.length(); i = i + 1 {
    let step = steps[i]
    let before = state_clone(expected)
    let next = state_clone(expected)
    step.apply(next)
    fs.begin_step_recording()
    match step {
      Flush => fs.sync_file("wal")
      _ => {
        let record = encode_record(step_ops(step))
        let old = fs.read("wal")
        let size = if old.length() > record.length() {
          old.length()
        } else {
          record.length()
        }
        // Wrong overwrite: do not append; write from offset zero and leave
        // any longer old tail in place.
        fs.truncate("wal", size)
        fs.write("wal", 0, record)
        fs.sync_file("wal")
      }
    }
    let images = fs.take_recorded_images()
    for j = 0; j < images.length(); j = j + 1 {
      in_flight.push(
        make_in_flight_point(
          i + 1,
          j + 1,
          before,
          next,
          recover_wal_image(images[j]),
        ),
      )
    }
    expected = next
    points.push(
      make_point(i + 1, expected, recover_wal_image(fs.crash_image())),
    )
  }
  control_report("wrong_overwrite_truncate_to_latest", points, in_flight)
}

///|
/// Shrink a workload while keeping the same failure signature of the
/// missing-sync_dir rename-publish control. This is the same greedy
/// 1-minimal loop as `minimize_workload`, but for this standalone control.
pub fn minimize_rename_publish_control(
  steps : Array[Step],
  policy : RenamePolicy,
) -> ShrinkResult raise FsError {
  let original = steps.length()
  let mut current = steps.copy()
  let mut trials = 0
  let target = rename_publish_control(current, policy).failure_signature()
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
      let candidate : Array[Step] = []
      for j = 0; j < current.length(); j = j + 1 {
        if j != i {
          candidate.push(current[j])
        }
      }
      trials = trials + 1
      if rename_publish_control(candidate, policy).failure_signature() == target {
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
/// Signature-preserving shrink for the wrong-overwrite control. It shrinks
/// the positive-step workload but, like every 1-minimal method, does not
/// promise the global shortest sequence.
pub fn minimize_wrong_overwrite_control(
  steps : Array[Step],
) -> ShrinkResult raise FsError {
  let original = steps.length()
  let mut current = steps.copy()
  let mut trials = 0
  let target = wrong_overwrite_control(current).failure_signature()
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
      let candidate : Array[Step] = []
      for j = 0; j < current.length(); j = j + 1 {
        if j != i {
          candidate.push(current[j])
        }
      }
      trials = trials + 1
      if wrong_overwrite_control(candidate).failure_signature() == target {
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
/// Partial-write oracle for every write call of a safe reference campaign.
/// For each newly appended record we feed scan_wal every byte prefix of that
/// record on top of the previous valid WAL, not just prefixes of one final
/// image. Before the full record length the recovered state must be the
/// before-state; at full length it must be after-state. Half a record is never
/// allowed to produce an intermediate key/value subset.
pub(all) struct PartialWriteReport {
  write_points : Int32
  cuts_checked : Int32
  accepted : Int32
  rejected : Int32
  first_bad_cut : Int32?
}

///|
pub fn PartialWriteReport::failure_free(self : PartialWriteReport) -> Bool {
  self.rejected == 0
}

///|
pub fn PartialWriteReport::summary(self : PartialWriteReport) -> String {
  "partial-write: \{self.accepted}/\{self.cuts_checked} record byte-prefix cuts recover legally across \{self.write_points} write calls, \{self.rejected} rejected"
}

///|
pub fn PartialWriteReport::to_json(self : PartialWriteReport) -> String {
  let bad = match self.first_bad_cut {
    Some(cut) => @json.Json::number(cut.to_double())
    None => @json.Json::null()
  }
  @json.Json::object({
    "schema": @json.Json::string("mooncrash.partial_write.v1"),
    "write_points": @json.Json::number(self.write_points.to_double()),
    "cuts_checked": @json.Json::number(self.cuts_checked.to_double()),
    "accepted": @json.Json::number(self.accepted.to_double()),
    "rejected": @json.Json::number(self.rejected.to_double()),
    "failure_free": @json.Json::boolean(self.failure_free()),
    "first_bad_cut": bad,
  }).stringify(indent=2)
}

///|
pub fn partial_write_report(
  steps : Array[Step],
) -> PartialWriteReport raise FsError {
  let store = WalStore::create(SyncEach)
  let mut state : State = []
  let mut write_points = 0
  let mut cuts_checked = 0
  let mut accepted = 0
  let mut rejected = 0
  let mut first_bad_cut : Int32? = None
  for step in steps {
    let before = state_clone(state)
    let next = state_clone(state)
    step.apply(next)
    match step {
      Flush => store.flush()
      _ => {
        let old_bytes = store.wal_bytes()
        match step {
          Put(key, value) => store.commit([WalOp::Set(key, value)])
          Delete(key) => store.commit([WalOp::Remove(key)])
          Batch(ops) => store.commit(ops)
          Flush => ()
        }
        let new_bytes = store.wal_bytes()
        let old_len = old_bytes.length()
        let record_len = new_bytes.length() - old_len
        write_points = write_points + 1
        for cut = 0; cut <= record_len; cut = cut + 1 {
          let buf = @buffer.Buffer(capacity=old_len + cut)
          buf.write_bytesview(old_bytes)
          buf.write_bytesview(new_bytes[old_len:old_len + cut])
          let recovered = scan_wal(buf.to_bytes()).state
          let want = if cut == record_len { next } else { before }
          cuts_checked = cuts_checked + 1
          if state_equal(recovered, want) {
            accepted = accepted + 1
          } else {
            rejected = rejected + 1
            if first_bad_cut is None {
              first_bad_cut = Some(cuts_checked)
            }
          }
        }
      }
    }
    state = next
  }
  { write_points, cuts_checked, accepted, rejected, first_bad_cut, }
}
