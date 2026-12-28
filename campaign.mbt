///|
/// Result of comparing the recovered reference WAL with the caller-visible
/// expected state at one crash boundary. Boundary 0 is before any step; the
/// boundary after step k means "the first k steps returned, then the process
/// crashed". In-flight calls before they return are intentionally outside this
/// first version (see docs/design.md).
pub(all) struct CrashPoint {
  step : Int32
  passed : Bool
  detail : String?
  expected : State
  actual : State
}

///|
/// One crash hypothesis while a high-level step is still executing. The
/// caller has not received a return yet, so the only permitted recovered
/// states are the state immediately before the step and the state after the
/// whole step (the commit may have reached durable storage just before the
/// crash). A state in between is evidence of a non-atomic step.
pub(all) struct InFlightPoint {
  step : Int32
  operation : Int32
  passed : Bool
  detail : String?
  expected_before : State
  expected_after : State
  actual : State
}

///|
pub(all) struct Campaign {
  mode : Durability
  total_steps : Int32
  points : Array[CrashPoint]
  in_flight : Array[InFlightPoint]
}

///|
pub fn Campaign::boundary_total(self : Campaign) -> Int32 {
  self.points.length()
}

///|
pub fn Campaign::in_flight_total(self : Campaign) -> Int32 {
  self.in_flight.length()
}

///|
pub fn Campaign::total_checks(self : Campaign) -> Int32 {
  self.boundary_total() + self.in_flight_total()
}

///|
pub fn Campaign::boundary_passed(self : Campaign) -> Int32 {
  let mut n = 0
  for point in self.points {
    if point.passed {
      n = n + 1
    }
  }
  n
}

///|
pub fn Campaign::in_flight_passed(self : Campaign) -> Int32 {
  let mut n = 0
  for point in self.in_flight {
    if point.passed {
      n = n + 1
    }
  }
  n
}

///|
pub fn Campaign::boundary_failed(self : Campaign) -> Int32 {
  self.boundary_total() - self.boundary_passed()
}

///|
pub fn Campaign::in_flight_failed(self : Campaign) -> Int32 {
  self.in_flight_total() - self.in_flight_passed()
}

///|
pub fn Campaign::passed_checks(self : Campaign) -> Int32 {
  self.boundary_passed() + self.in_flight_passed()
}

///|
pub fn Campaign::failed_checks(self : Campaign) -> Int32 {
  self.total_checks() - self.passed_checks()
}

///|
pub fn Campaign::failure_free(self : Campaign) -> Bool {
  self.failed_checks() == 0
}

///|
pub fn Campaign::first_failure(self : Campaign) -> CrashPoint? {
  for point in self.points {
    if !point.passed {
      return Some(point)
    }
  }
  None
}

///|
pub fn Campaign::first_in_flight_failure(self : Campaign) -> InFlightPoint? {
  for point in self.in_flight {
    if !point.passed {
      return Some(point)
    }
  }
  None
}

///|
fn make_point(step : Int32, expected : State, actual : State) -> CrashPoint {
  let difference = first_difference(expected, actual)
  {
    step,
    passed: difference is None,
    detail: difference,
    expected: state_clone(expected),
    actual: state_clone(actual),
  }
}

///|
fn option_detail_or_missing(detail : String?) -> String {
  match detail {
    Some(text) => text
    None => "states differ"
  }
}

///|
fn make_in_flight_point(
  step : Int32,
  operation : Int32,
  before : State,
  after : State,
  actual : State,
) -> InFlightPoint {
  let passed = state_equal(actual, before) || state_equal(actual, after)
  let detail = if passed {
    None
  } else {
    Some(
      "in-flight discontinuity (vs before: " +
      option_detail_or_missing(first_difference(before, actual)) +
      "; vs after: " +
      option_detail_or_missing(first_difference(after, actual)) +
      ")",
    )
  }
  {
    step,
    operation,
    passed,
    detail,
    expected_before: state_clone(before),
    expected_after: state_clone(after),
    actual: state_clone(actual),
  }
}

///|
/// Public constructor for adapters that have their own campaign runner but
/// want to reuse the same before/after in-flight classification as the
/// reference WAL.
pub fn make_in_flight_observation(
  step : Int32,
  operation : Int32,
  before : Array[(String, String)],
  after : Array[(String, String)],
  actual : Array[(String, String)],
) -> InFlightPoint {
  make_in_flight_point(step, operation, before, after, actual)
}

///|
/// Classify failure evidence without depending on the engine-specific wrapper.
/// Both reference Campaigns and AdapterReports use this exact classifier.
pub fn failure_signature_of_checks(
  points : Array[CrashPoint],
  in_flight : Array[InFlightPoint],
) -> String? {
  let mut first_detail : String? = None
  let mut has_boundary_failure = false
  for point in points {
    if !point.passed && !has_boundary_failure {
      has_boundary_failure = true
      first_detail = point.detail
    }
  }
  if has_boundary_failure {
    match first_detail {
      Some(detail) =>
        if detail.has_prefix("missing ") {
          Some("boundary:missing")
        } else if detail.has_prefix("value mismatch") {
          Some("boundary:value_mismatch")
        } else if detail.has_prefix("unexpected ") {
          Some("boundary:unexpected")
        } else {
          Some("boundary:other")
        }
      None => Some("boundary:other")
    }
  } else {
    for point in in_flight {
      if !point.passed {
        return Some("in_flight:discontinuity")
      }
    }
    None
  }
}

///|
/// Run a workload while treating every returned step as acknowledged, and
/// check recovery at every step boundary. `NoSync` is a deliberate negative
/// control: acknowledged writes can still be lost because they were never
/// synced. `SyncEach` is the matched safe implementation.
///
/// In addition to the boundary points, every mutating filesystem call made
/// inside a step is recorded. At each such in-flight point, recovery may equal
/// either the before-state or the after-state of that step, never an
/// intermediate subset (which would mean the step was not atomic).
pub fn run_campaign(
  steps : Array[Step],
  mode : Durability,
) -> Campaign raise FsError {
  let store = WalStore::create(mode)
  let mut expected : State = []
  let points : Array[CrashPoint] = []
  let in_flight : Array[InFlightPoint] = []
  points.push(make_point(0, expected, recover_wal_image(store.image())))
  for i = 0; i < steps.length(); i = i + 1 {
    let step = steps[i]
    let before = state_clone(expected)
    let next = state_clone(expected)
    step.apply(next)
    store.fs.begin_step_recording()
    match step {
      Put(key, value) => store.commit([WalOp::Set(key, value)])
      Delete(key) => store.commit([WalOp::Remove(key)])
      Batch(ops) => store.commit(ops)
      Flush => store.flush()
    }
    let images = store.fs.take_recorded_images()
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
    points.push(make_point(i + 1, expected, recover_wal_image(store.image())))
  }
  { mode, total_steps: steps.length(), points, in_flight, }
}

///|
/// Coarse, stable failure class used by the signature-preserving shrinker.
/// The exact key/value in a detail message is intentionally not part of the
/// signature: shrinking is allowed to change which value proves the same bug.
pub fn failure_signature(campaign : Campaign) -> String? {
  failure_signature_of_checks(campaign.points, campaign.in_flight)
}

///|
pub(all) struct TornReport {
  total_cuts : Int32
  accepted : Int32
  rejected : Int32
  first_rejected : Int32?
}

///|
pub fn TornReport::failure_free(self : TornReport) -> Bool {
  self.rejected == 0
}

///|
/// Take the complete WAL produced by a safe run and feed recovery **every
/// byte prefix** of it. A prefix that ends inside a frame must recover to a
/// previously legal prefix state; it must never expose half a record.
///
/// This is a torn-tail test over one final WAL image. It is deliberately not
/// presented as a complete filesystem crash model.
pub fn torn_tail_report(steps : Array[Step]) -> TornReport raise FsError {
  let store = WalStore::create(SyncEach)
  let mut state : State = []
  let legal : Array[State] = [state_clone(state)]
  for step in steps {
    let next = state_clone(state)
    step.apply(next)
    match step {
      Put(key, value) => store.commit([WalOp::Set(key, value)])
      Delete(key) => store.commit([WalOp::Remove(key)])
      Batch(ops) => store.commit(ops)
      Flush => store.flush()
    }
    state = next
    legal.push(state_clone(state))
  }
  let bytes = store.wal_bytes()
  let total_cuts = bytes.length() + 1
  let mut accepted = 0
  let mut rejected = 0
  let mut first_rejected : Int32? = None
  for cut = 0; cut <= bytes.length(); cut = cut + 1 {
    let recovered = scan_wal(bytes[0:cut]).state
    if state_contains(legal, recovered) {
      accepted = accepted + 1
    } else {
      rejected = rejected + 1
      if first_rejected is None {
        first_rejected = Some(cut)
      }
    }
  }
  { total_cuts, accepted, rejected, first_rejected, }
}

///|
pub(all) struct ShrinkResult {
  original_steps : Int32
  minimal_steps : Int32
  trials : Int32
  reduced : Bool
  steps : Array[Step]
  signature : String?
}

///|
/// Greedy 1-minimal delta debugging over workload steps. The predicate is
/// "this campaign has the same coarse failure signature as the original".
/// Candidates that merely produce a different failure class are rejected.
/// The result is tiny enough to paste into an issue or a regression fixture.
pub fn minimize_workload(
  steps : Array[Step],
  mode : Durability,
) -> ShrinkResult raise FsError {
  let original = steps.length()
  let mut current = steps.copy()
  let mut trials = 0
  let target = failure_signature(run_campaign(current, mode))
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
      if failure_signature(run_campaign(candidate, mode)) == target {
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
