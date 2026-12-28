///|
fn main {
  let args = @env.args()
  let as_json = args.contains("--json")
  let report = try! @regolith.run_regolith_campaign(
    @regolith.regolith_workload(),
  )
  if args.contains("--contract-json") {
    println(report.to_adapter_report().to_json())
    return
  }
  if as_json {
    println(report.to_json())
  } else {
    println("MoonCrash x regolith@0.5.2 - real engine adapter demo")
    println(report.to_text())
  }
  let control = try! @regolith.unflushed_put_control()
  let ok = report.failure_free() && report.total_points() == 8 && control.caught
  if !as_json {
    println(
      "unflushed-put control: caught=\{control.caught}; expected ghost=1, recovered empty=\{control.actual.length() == 0}",
    )
  }
  if !ok {
    abort("regolith adapter demo failed")
  } else if !as_json {
    println("REGOLITH ADAPTER: PASS")
  }
}
