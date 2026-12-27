///|
test "report JSON: campaign parses with the core JSON parser" {
  let campaign = run_campaign(showcase_workload(), Durability::NoSync)
  let parsed = try! @json.parse(campaign.to_json())
  let obj = match parsed {
    @json.Json::Object(value) => value
    _ => abort("campaign report is not a JSON object")
  }
  match obj.get("schema") {
    Some(@json.Json::String(value)) => assert_eq(value, "mooncrash.campaign.v2")
    _ => fail("missing schema")
  }
  match obj.get("mode") {
    Some(@json.Json::String(value)) => assert_eq(value, "no_sync")
    _ => fail("missing mode")
  }
  match obj.get("boundary_failed") {
    Some(@json.Json::Number(value, ..)) => assert_eq(value, 7.0)
    _ => fail("missing boundary_failed")
  }
  match obj.get("in_flight_failed") {
    Some(@json.Json::Number(value, ..)) => assert_eq(value, 5.0)
    _ => fail("missing in_flight_failed")
  }
  match obj.get("failed_checks") {
    Some(@json.Json::Number(value, ..)) => assert_eq(value, 12.0)
    _ => fail("missing failed_checks")
  }
  match obj.get("failure_free") {
    Some(@json.Json::False) => ()
    _ => fail("missing failure_free")
  }
  match obj.get("points") {
    Some(@json.Json::Array(items)) => assert_eq(items.length(), 9)
    _ => fail("missing points")
  }
  match obj.get("in_flight_points") {
    Some(@json.Json::Array(items)) => assert_eq(items.length(), 8)
    _ => fail("missing in_flight_points")
  }
}

///|
test "report JSON: torn-tail and shrink reports parse and keep their counts" {
  let torn = try! @json.parse(torn_tail_report(showcase_workload()).to_json())
  let torn_obj = match torn {
    @json.Json::Object(value) => value
    _ => abort("torn report is not a JSON object")
  }
  match torn_obj.get("accepted") {
    Some(@json.Json::Number(value, ..)) => assert_eq(value, 215.0)
    _ => fail("missing accepted")
  }
  match torn_obj.get("failure_free") {
    Some(@json.Json::True) => ()
    _ => fail("missing torn failure_free")
  }
  let shrunk = try! @json.parse(
    minimize_workload(showcase_workload(), Durability::NoSync).to_json(),
  )
  let shrink_obj = match shrunk {
    @json.Json::Object(value) => value
    _ => abort("shrink report is not a JSON object")
  }
  match shrink_obj.get("minimal_steps") {
    Some(@json.Json::Number(value, ..)) => assert_eq(value, 1.0)
    _ => fail("missing minimal_steps")
  }
  match shrink_obj.get("steps") {
    Some(@json.Json::Array(items)) => assert_eq(items.length(), 1)
    _ => fail("missing shrink steps")
  }
  match shrink_obj.get("signature") {
    Some(@json.Json::String(value)) => assert_eq(value, "boundary:missing")
    _ => fail("missing shrink signature")
  }
}
