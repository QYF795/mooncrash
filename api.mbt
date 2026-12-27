///|
/// One externally visible step in a crash-test workload. A `Put` or `Delete`
/// is a committed record in the reference WAL; `Batch` is one atomic record
/// carrying several operations; `Flush` asks the store to sync the WAL file
/// without adding a record.
pub(all) enum Step {
  Put(String, String)
  Delete(String)
  Batch(Array[WalOp])
  Flush
}

///|
pub fn Step::describe(self : Step) -> String {
  match self {
    Put(key, value) => "put \{key}=\{value}"
    Delete(key) => "delete \{key}"
    Batch(ops) => {
      let mut text = "batch["
      for i = 0; i < ops.length(); i = i + 1 {
        if i > 0 {
          text = text + ", "
        }
        text = text + ops[i].describe()
      }
      text + "]"
    }
    Flush => "flush"
  }
}

///|
/// A logical WAL operation. `Put`/`Delete` wrap one of these; `Batch` carries
/// an array of them in a single record.
pub(all) enum WalOp {
  Set(String, String)
  Remove(String)
}

///|
pub fn WalOp::describe(self : WalOp) -> String {
  match self {
    Set(key, value) => "set \{key}=\{value}"
    Remove(key) => "remove \{key}"
  }
}

///|
/// A visible materialised state is a key-sorted array. Keeping it sorted
/// makes comparison independent of insertion/deletion/recovery order.
type State = Array[(String, String)]

///|
fn sort_state(state : State) -> Unit {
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
fn state_clone(state : State) -> State {
  let out : State = []
  for item in state {
    out.push(item)
  }
  out
}

///|
fn state_find(state : State, key : String) -> Int32? {
  for i = 0; i < state.length(); i = i + 1 {
    if state[i].0 == key {
      return Some(i)
    }
  }
  None
}

///|
fn state_put(state : State, key : String, value : String) -> Unit {
  match state_find(state, key) {
    Some(i) => state[i] = (key, value)
    None => {
      state.push((key, value))
      sort_state(state)
    }
  }
}

///|
fn state_delete(state : State, key : String) -> Unit {
  match state_find(state, key) {
    Some(i) => ignore(state.remove(i))
    None => ()
  }
}

///|
fn state_equal(a : State, b : State) -> Bool {
  if a.length() != b.length() {
    return false
  }
  for i = 0; i < a.length(); i = i + 1 {
    if a[i].0 != b[i].0 || a[i].1 != b[i].1 {
      return false
    }
  }
  true
}

///|
fn state_contains(states : Array[State], candidate : State) -> Bool {
  for state in states {
    if state_equal(state, candidate) {
      return true
    }
  }
  false
}

///|
/// Human-readable first difference, or None when the states are equal.
fn first_difference(expected : State, actual : State) -> String? {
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
fn apply_wal_op(state : State, op : WalOp) -> Unit {
  match op {
    Set(key, value) => state_put(state, key, value)
    Remove(key) => state_delete(state, key)
  }
}

///|
/// Apply a workload step to the caller-owned expected state.
fn Step::apply(self : Step, state : State) -> Unit {
  match self {
    Put(key, value) => state_put(state, key, value)
    Delete(key) => state_delete(state, key)
    Batch(ops) =>
      for op in ops {
        apply_wal_op(state, op)
      }
    Flush => ()
  }
}

///|
/// The built-in workload used by every demo and by the README.
/// It deliberately mixes overwrites, deletes, a successful flush, and more
/// writes after that flush so a "no fsync" implementation fails at several
/// distinct points.
pub fn showcase_workload() -> Array[Step] {
  [
    Step::Put("alpha", "1"),
    Step::Put("beta", "2"),
    Step::Put("alpha", "11"),
    Step::Delete("beta"),
    Step::Flush,
    Step::Put("gamma", "3"),
    Step::Delete("alpha"),
    Step::Put("delta", "4"),
  ]
}

///|
/// A workload built around multi-operation atomic batches. It passes every
/// whole-step boundary even under `SplitBatch`; the in-flight checks are what
/// expose that the adversarial store split one batch into several records.
pub fn batch_workload() -> Array[Step] {
  [
    Step::Batch([
      WalOp::Set("alpha", "1"),
      WalOp::Set("beta", "2"),
      WalOp::Set("alpha", "11"),
    ]),
    Step::Flush,
    Step::Batch([WalOp::Remove("beta"), WalOp::Set("gamma", "3")]),
  ]
}

///|
fn xorshift32(state : UInt32) -> UInt32 {
  let mut x = state
  x = x ^ (x << 13)
  x = x ^ (x >> 17)
  x = x ^ (x << 5)
  x
}

///|
/// Generate a deterministic workload from a 32-bit seed. The xorshift32 state
/// evolves only through the seed, so every MoonBit backend produces the same
/// step sequence for the same arguments.
///
/// The body mixes `Put`, `Delete`, `Batch` and `Flush`. The final step is
/// always a `Put` after every preceding step, which guarantees that a store
/// policy which never syncs cannot accidentally pass the generated workload.
pub fn generated_workload(seed : Int32, length : Int32) -> Array[Step] {
  let steps : Array[Step] = []
  if length <= 0 {
    return steps
  }
  let keys : Array[String] = ["alpha", "beta", "gamma", "delta", "epsilon"]
  let mut state = seed.reinterpret_as_uint() ^ 0x9E3779B9U
  for _i = 0; _i < length - 1; _i = _i + 1 {
    state = xorshift32(state)
    let choice = (state % 10U).reinterpret_as_int()
    state = xorshift32(state)
    let key = keys[(state % 5U).reinterpret_as_int()]
    state = xorshift32(state)
    let value = (state % 1000U).reinterpret_as_int().to_string()
    if choice < 5 {
      steps.push(Step::Put(key, value))
    } else if choice < 8 {
      steps.push(Step::Delete(key))
    } else if choice == 8 {
      steps.push(Step::Flush)
    } else {
      let other = keys[(state % 5U).reinterpret_as_int()]
      steps.push(Step::Batch([WalOp::Set(key, value), WalOp::Remove(other)]))
    }
  }
  steps.push(Step::Put("tail", seed.to_string()))
  steps
}
