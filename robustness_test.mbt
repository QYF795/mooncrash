///|
test "robustness: huge declared payload lengths stop at the header" {
  let scan = @mooncrash.scan_wal(b"MCR1\xff\xff\xff\xff\x00\x00\x00\x00")
  assert_eq(scan.records, 0)
  assert_eq(scan.valid_bytes, 0)
  assert_eq(scan.state, [])
}

///|
test "robustness: deterministic pseudo-random bytes never recover a record" {
  let mut state = 0x12345678U
  for len = 0; len < 64; len = len + 1 {
    let bytes : Array[Byte] = []
    for _i = 0; _i < len; _i = _i + 1 {
      state = state * 1664525U + 1013904223U
      bytes.push((state >> 24).reinterpret_as_int().to_byte())
    }
    let scan = @mooncrash.scan_wal(Bytes::from_array(bytes))
    assert_eq(scan.records, 0)
    assert_eq(scan.valid_bytes, 0)
    assert_eq(scan.state, [])
  }
}
