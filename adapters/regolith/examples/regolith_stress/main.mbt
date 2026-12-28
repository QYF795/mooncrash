///|
fn main {
  let stress = try! @regolith.run_regolith_stress(32, 24)
  println(stress.to_text())
  if !stress.failure_free() {
    abort("regolith seeded stress failed")
  }
}
