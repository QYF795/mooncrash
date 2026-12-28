///|
fn main {
  let stress = try! @regolith.run_regolith_stress(32, 24)
  println(stress.to_text())
  if stress.failed != 0 {
    abort("regolith seeded stress failed")
  }
}
