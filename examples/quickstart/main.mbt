///|
fn main {
  let steps = [
    @mooncrash.Step::Put("alpha", "1"),
    @mooncrash.Step::Batch([
      @mooncrash.WalOp::Set("beta", "2"),
      @mooncrash.WalOp::Set("gamma", "3"),
    ]),
    @mooncrash.Step::Flush,
    @mooncrash.Step::Delete("alpha"),
    @mooncrash.Step::Put("delta", "4"),
  ]
  let safe = try! @mooncrash.run_campaign(
    steps,
    @mooncrash.Durability::SyncEach,
  )
  let lossy = try! @mooncrash.run_campaign(steps, @mooncrash.Durability::NoSync)
  let torn = try! @mooncrash.torn_tail_report(steps)
  println("safe: \{safe.summary()}")
  println("negative control: \{lossy.summary()}")
  println(torn.summary())
  let first = match lossy.first_failure() {
    Some(point) =>
      match point.detail {
        Some(text) => text
        None => "unknown mismatch"
      }
    None => "none"
  }
  println("first lost write: \{first}")
  let ok = safe.failure_free() && !lossy.failure_free() && torn.failure_free()
  if ok {
    println("QUICKSTART: PASS")
  } else {
    abort(
      "quickstart expected the safe policy to pass and the negative control to fail",
    )
  }
}
