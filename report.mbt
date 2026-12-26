///|
fn state_json(state : State) -> @json.Json {
  let items : Array[@json.Json] = []
  for entry in state {
    let (key, value) = entry
    items.push(
      @json.Json::object({
        "key": @json.Json::string(key),
        "value": @json.Json::string(value),
      }),
    )
  }
  @json.Json::array(items)
}

///|
fn steps_json(steps : Array[Step]) -> @json.Json {
  let items : Array[@json.Json] = []
  for step in steps {
    items.push(@json.Json::string(step.describe()))
  }
  @json.Json::array(items)
}

///|
fn point_json(point : CrashPoint) -> @json.Json {
  let detail = match point.detail {
    Some(text) => @json.Json::string(text)
    None => @json.Json::null()
  }
  @json.Json::object({
    "step": @json.Json::number(point.step.to_double()),
    "passed": @json.Json::boolean(point.passed),
    "detail": detail,
    "expected": state_json(point.expected),
    "actual": state_json(point.actual),
  })
}

///|
pub fn Campaign::to_json(self : Campaign) -> String {
  let points : Array[@json.Json] = []
  for point in self.points {
    points.push(point_json(point))
  }
  @json.Json::object({
    "schema": @json.Json::string("mooncrash.campaign.v1"),
    "mode": @json.Json::string(self.mode.label()),
    "total_steps": @json.Json::number(self.total_steps.to_double()),
    "total_points": @json.Json::number(self.total_points().to_double()),
    "passed_points": @json.Json::number(self.passed_points().to_double()),
    "failed_points": @json.Json::number(self.failed_points().to_double()),
    "failure_free": @json.Json::boolean(self.failure_free()),
    "points": @json.Json::array(points),
  }).stringify(indent=2)
}

///|
pub fn Campaign::summary(self : Campaign) -> String {
  "\{self.mode.label()}: \{self.passed_points()}/\{self.total_points()} crash points passed, \{self.failed_points()} failed"
}

///|
pub fn Campaign::to_text(self : Campaign) -> String {
  let mut out = self.summary()
  for point in self.points {
    if point.passed {
      out = out + "\n  PASS boundary \{point.step}"
    } else {
      let detail = match point.detail {
        Some(text) => text
        None => "unknown mismatch"
      }
      out = out + "\n  FAIL boundary \{point.step}: \{detail}"
    }
  }
  out
}

///|
pub fn TornReport::to_json(self : TornReport) -> String {
  let first = match self.first_rejected {
    Some(cut) => @json.Json::number(cut.to_double())
    None => @json.Json::null()
  }
  @json.Json::object({
    "schema": @json.Json::string("mooncrash.torn_tail.v1"),
    "total_cuts": @json.Json::number(self.total_cuts.to_double()),
    "accepted": @json.Json::number(self.accepted.to_double()),
    "rejected": @json.Json::number(self.rejected.to_double()),
    "first_rejected": first,
    "failure_free": @json.Json::boolean(self.failure_free()),
  }).stringify(indent=2)
}

///|
pub fn TornReport::summary(self : TornReport) -> String {
  "torn_tail: \{self.accepted}/\{self.total_cuts} byte-prefix cuts recover to a legal state, \{self.rejected} rejected"
}

///|
pub fn ShrinkResult::to_json(self : ShrinkResult) -> String {
  @json.Json::object({
    "schema": @json.Json::string("mooncrash.shrink.v1"),
    "original_steps": @json.Json::number(self.original_steps.to_double()),
    "minimal_steps": @json.Json::number(self.minimal_steps.to_double()),
    "trials": @json.Json::number(self.trials.to_double()),
    "reduced": @json.Json::boolean(self.reduced),
    "steps": steps_json(self.steps),
  }).stringify(indent=2)
}

///|
pub fn ShrinkResult::summary(self : ShrinkResult) -> String {
  "shrink: \{self.original_steps} -> \{self.minimal_steps} steps in \{self.trials} trials"
}

///|
pub fn ShrinkResult::to_text(self : ShrinkResult) -> String {
  let mut out = self.summary()
  for step in self.steps {
    out = out + "\n  \{step.describe()}"
  }
  out
}

///|
/// A compact, stable script form that can be copied into an issue or a
/// regression fixture.
pub fn steps_script(steps : Array[Step]) -> String {
  let mut out = ""
  for i = 0; i < steps.length(); i = i + 1 {
    if i > 0 {
      out = out + "\n"
    }
    out = out + steps[i].describe()
  }
  out
}
