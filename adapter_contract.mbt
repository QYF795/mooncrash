///|
/// Engine-neutral report shape for real-storage adapters. It reuses the same
/// point records, in-flight classification helpers and failure signatures as
/// the reference Campaign so adapters are not separate mini-report dialects.
pub(all) struct AdapterReport {
  engine : String
  boundary_label : String
  total_steps : Int32
  points : Array[CrashPoint]
  in_flight : Array[InFlightPoint]
}

///|
pub fn AdapterReport::boundary_total(self : AdapterReport) -> Int32 {
  self.points.length()
}

///|
pub fn AdapterReport::in_flight_total(self : AdapterReport) -> Int32 {
  self.in_flight.length()
}

///|
pub fn AdapterReport::boundary_passed(self : AdapterReport) -> Int32 {
  let mut n = 0
  for point in self.points {
    if point.passed {
      n = n + 1
    }
  }
  n
}

///|
pub fn AdapterReport::in_flight_passed(self : AdapterReport) -> Int32 {
  let mut n = 0
  for point in self.in_flight {
    if point.passed {
      n = n + 1
    }
  }
  n
}

///|
pub fn AdapterReport::boundary_failed(self : AdapterReport) -> Int32 {
  self.boundary_total() - self.boundary_passed()
}

///|
pub fn AdapterReport::in_flight_failed(self : AdapterReport) -> Int32 {
  self.in_flight_total() - self.in_flight_passed()
}

///|
pub fn AdapterReport::total_checks(self : AdapterReport) -> Int32 {
  self.boundary_total() + self.in_flight_total()
}

///|
pub fn AdapterReport::passed_checks(self : AdapterReport) -> Int32 {
  self.boundary_passed() + self.in_flight_passed()
}

///|
pub fn AdapterReport::failed_checks(self : AdapterReport) -> Int32 {
  self.total_checks() - self.passed_checks()
}

///|
pub fn AdapterReport::failure_free(self : AdapterReport) -> Bool {
  self.failed_checks() == 0
}

///|
pub fn AdapterReport::failure_signature(self : AdapterReport) -> String? {
  failure_signature_of_checks(self.points, self.in_flight)
}

///|
pub fn AdapterReport::summary(self : AdapterReport) -> String {
  "\{self.engine}: \{self.passed_checks()}/\{self.total_checks()} checks passed (\{self.boundary_passed()}/\{self.boundary_total()} \{self.boundary_label} + \{self.in_flight_passed()}/\{self.in_flight_total()} in-flight), \{self.failed_checks()} failed"
}

///|
pub fn AdapterReport::to_json(self : AdapterReport) -> String {
  let points : Array[@json.Json] = []
  for point in self.points {
    points.push(point_json(point))
  }
  let in_flight_points : Array[@json.Json] = []
  for point in self.in_flight {
    in_flight_points.push(in_flight_point_json(point))
  }
  let signature = match self.failure_signature() {
    Some(value) => @json.Json::string(value)
    None => @json.Json::null()
  }
  @json.Json::object({
    "schema": @json.Json::string("mooncrash.adapter.v1"),
    "engine": @json.Json::string(self.engine),
    "boundary_label": @json.Json::string(self.boundary_label),
    "total_steps": @json.Json::number(self.total_steps.to_double()),
    "boundary_total": @json.Json::number(self.boundary_total().to_double()),
    "boundary_passed": @json.Json::number(self.boundary_passed().to_double()),
    "boundary_failed": @json.Json::number(self.boundary_failed().to_double()),
    "in_flight_total": @json.Json::number(self.in_flight_total().to_double()),
    "in_flight_passed": @json.Json::number(self.in_flight_passed().to_double()),
    "in_flight_failed": @json.Json::number(self.in_flight_failed().to_double()),
    "total_checks": @json.Json::number(self.total_checks().to_double()),
    "passed_checks": @json.Json::number(self.passed_checks().to_double()),
    "failed_checks": @json.Json::number(self.failed_checks().to_double()),
    "failure_free": @json.Json::boolean(self.failure_free()),
    "failure_signature": signature,
    "points": @json.Json::array(points),
    "in_flight_points": @json.Json::array(in_flight_points),
  }).stringify(indent=2)
}

///|
/// Generic signature-preserving greedy shrink for any adapter-like runner.
/// The caller supplies a pure signature function over candidate workloads;
/// using a fixed signature for an initial failing candidate is enough to
/// exercise the shared minimization loop.
pub fn minimize_adapter_steps(
  original_steps : Array[Step],
  signature_of : (Array[Step]) -> String?,
) -> ShrinkResult {
  let original = original_steps.length()
  let mut current = original_steps.copy()
  let mut trials = 0
  let target = signature_of(current)
  if target is None {
    return {
      original_steps: original,
      minimal_steps: original,
      trials: 0,
      reduced: false,
      steps: current,
      signature: target,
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
      if signature_of(candidate) == target {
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
    signature: target,
  }
}
