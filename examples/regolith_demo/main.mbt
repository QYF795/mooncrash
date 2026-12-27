///|
fn main {
  let report = try! @regolith.run_regolith_campaign(
    @regolith.regolith_workload(),
  )
  println("MoonCrash x regolith@0.5.2 - real engine adapter demo")
  println(report.to_text())
  let control = try! @regolith.unflushed_put_control()
  println(
    "unflushed-put control: caught=\{control.caught}; expected ghost=1, recovered empty=\{control.actual.length() == 0}",
  )
  let ok = report.failure_free() && report.total_points() == 8 && control.caught
  if ok {
    println("REGOLITH ADAPTER: PASS")
  } else {
    abort("regolith adapter demo failed")
  }
}
