///|
test "crashfs: unsynced write is lost; sync_file makes it durable" {
  let fs = @mooncrash.CrashFs::new([("wal", b"")])
  try! fs.write("wal", 0, b"abc")
  assert_eq(fs.crash_image()[0].1, b"")
  try! fs.sync_file("wal")
  assert_eq(fs.crash_image()[0].1, b"abc")
  try! fs.write("wal", 1, b"XY")
  assert_eq(fs.crash_image()[0].1, b"abc")
  assert_eq(fs.read("wal"), b"aXY")
  try! fs.sync_file("wal")
  assert_eq(fs.crash_image()[0].1, b"aXY")
}

///|
test "crashfs: namespace changes need sync_dir, data keeps inode identity" {
  let fs = @mooncrash.CrashFs::new([("a", b"old")])
  try! fs.create("b")
  try! fs.write("b", 0, b"new")
  try! fs.sync_file("b")
  // b's bytes are durable, but its directory entry is not.
  assert_eq(fs.crash_image().length(), 1)
  fs.sync_dir()
  assert_eq(fs.crash_image().length(), 2)
  assert_eq(fs.crash_image()[1].0, "b")
  assert_eq(fs.crash_image()[1].1, b"new")

  try! fs.rename("a", "c")
  assert_eq(fs.exists("c"), true)
  assert_eq(fs.exists("a"), false)
  // Rename is a directory operation: the old durable name survives a crash.
  assert_eq(fs.crash_image()[0].0, "a")
  fs.sync_dir()
  assert_eq(fs.crash_image()[0].0, "b")
  assert_eq(fs.crash_image()[1].0, "c")
  assert_eq(fs.crash_image()[1].1, b"old")
}

///|
test "crashfs: remove and recreate can resurrect only the old durable name" {
  let fs = @mooncrash.CrashFs::new([("a", b"old")])
  try! fs.remove("a")
  try! fs.create("a")
  try! fs.write("a", 0, b"new")
  assert_eq(fs.read("a"), b"new")
  // No directory sync: the durable entry is still the old inode and bytes.
  assert_eq(fs.crash_image()[0].1, b"old")
  try! fs.sync_file("a")
  // fsync affects the new inode; the old durable entry still points to old.
  assert_eq(fs.crash_image()[0].1, b"old")
  fs.sync_dir()
  assert_eq(fs.crash_image()[0].1, b"new")
}

///|
test "crashfs: truncate persists only after sync_file and can zero-extend" {
  let fs = @mooncrash.CrashFs::new([("a", b"hello")])
  try! fs.truncate("a", 2)
  assert_eq(fs.read("a"), b"he")
  assert_eq(fs.crash_image()[0].1, b"hello")
  try! fs.sync_file("a")
  assert_eq(fs.crash_image()[0].1, b"he")
  try! fs.truncate("a", 4)
  assert_eq(fs.read("a"), b"he\x00\x00")
  try! fs.sync_file("a")
  assert_eq(fs.crash_image()[0].1, b"he\x00\x00")
}
