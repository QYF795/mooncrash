///|
async fn main {
  let report = try! @adapter.run_vellum_campaign(@adapter.vellum_workload())
  println(
    "MoonCrash x vellum@0.5.1 (native, real files) - second real engine demo",
  )
  println(report.to_text())
  let control = try! @adapter.uncommitted_put_control()
  println(
    "uncommitted-put control: caught=\{control.caught}; expected ghost=1, recovered empty=\{control.actual.length() == 0}",
  )
  if report.failure_free() && control.caught {
    println("VELLUM ADAPTER: PASS")
  } else {
    abort("vellum adapter demo failed")
  }
}
