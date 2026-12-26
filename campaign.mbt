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
pub(all) struct Campaign {
  mode : Durability
  total_steps : Int32
  points : Array[CrashPoint]
}

///|
pub fn Campaign::total_points(self : Campaign) -> Int32 {
  self.points.length()
}

///|
pub fn Campaign::passed_points(self : Campaign) -> Int32 {
  let mut n = 0
  for point in self.points {
    if point.passed {
      n = n + 1
    }
  }
  n
}

///|
pub fn Campaign::failed_points(self : Campaign) -> Int32 {
  self.total_points() - self.passed_points()
}

///|
pub fn Campaign::failure_free(self : Campaign) -> Bool {
  self.failed_points() == 0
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
/// Run a workload while treating every returned step as acknowledged, and
/// check recovery at every step boundary. `NoSync` is a deliberate negative
/// control: acknowledged writes can still be lost because they were never
/// synced. `SyncEach` is the matched safe implementation.
pub fn run_campaign(
  steps : Array[Step],
  mode : Durability,
) -> Campaign raise FsError {
  let store = WalStore::create(mode)
  let mut expected : State = []
  let points : Array[CrashPoint] = []
  points.push(make_point(0, expected, recover_wal_image(store.image())))
  for i = 0; i < steps.length(); i = i + 1 {
    let step = steps[i]
    let next = state_clone(expected)
    step.apply(next)
    match step {
      Put(key, value) => store.commit([WalOp::Set(key, value)])
      Delete(key) => store.commit([WalOp::Remove(key)])
      Batch(ops) => store.commit(ops)
      Flush => store.flush()
    }
    expected = next
    points.push(make_point(i + 1, expected, recover_wal_image(store.image())))
  }
  { mode, total_steps: steps.length(), points, }
}

///|
fn campaign_has_failure(campaign : Campaign) -> Bool {
  !campaign.failure_free()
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
}

///|
/// Greedy 1-minimal delta debugging over workload steps. The failure
/// predicate is "the campaign has at least one failed crash point"; this
/// shrinks the trigger, not a specific failure signature. The result is tiny
/// enough to paste into an issue or a regression fixture.
pub fn minimize_workload(
  steps : Array[Step],
  mode : Durability,
) -> ShrinkResult raise FsError {
  let original = steps.length()
  let mut current = steps.copy()
  let mut trials = 0
  if !campaign_has_failure(run_campaign(current, mode)) {
    return {
      original_steps: original,
      minimal_steps: original,
      trials: 0,
      reduced: false,
      steps: current,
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
      if campaign_has_failure(run_campaign(candidate, mode)) {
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
  }
}
