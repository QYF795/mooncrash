///|
/// Errors returned by the deterministic filesystem model.
pub(all) suberror FsError {
  NotFound(String)
  AlreadyExists(String)
  InvalidWrite(String)
}

///|
pub struct File {
  path : String
  id : Int32
  mut data : Bytes
}

///|
/// A tiny, deterministic model of a flat file namespace.
///
/// `write`, `truncate`, `create`, `remove` and `rename` update the working
/// state immediately. They do NOT make that state durable. `sync_file` makes
/// the current bytes of one file durable; `sync_dir` makes the current name ->
/// inode mapping durable. `crash_image` exposes exactly what would survive a
/// crash at the last durability barrier.
///
/// This deliberately models only API-visible durability. It does not simulate
/// hardware caches, sector tearing, or filesystem implementation bugs.
pub struct CrashFs {
  mut next_id : Int32
  mut files : Array[File]
  mut durable_entries : Array[(String, Int32)]
  durable_content : Array[(Int32, Bytes)]
  mut recorded_images : Array[Array[(String, Bytes)]]
}

///|
/// Create a filesystem whose initial files are already durable. Initial files
/// are ordered by the caller; using one file named "wal" is the common case.
pub fn CrashFs::new(initial : Array[(String, Bytes)]) -> CrashFs {
  let files : Array[File] = []
  let entries : Array[(String, Int32)] = []
  let content : Array[(Int32, Bytes)] = []
  let mut next_id = 1
  for item in initial {
    let (path, data) = item
    let id = next_id
    next_id = next_id + 1
    files.push({ path, id, data, })
    entries.push((path, id))
    content.push((id, data))
  }
  {
    next_id,
    files,
    durable_entries: entries,
    durable_content: content,
    recorded_images: [],
  }
}

///|
pub fn CrashFs::empty() -> CrashFs {
  CrashFs::new([])
}

///|
fn images_equal(a : Array[(String, Bytes)], b : Array[(String, Bytes)]) -> Bool {
  if a.length() != b.length() {
    return false
  }
  for i = 0; i < a.length(); i = i + 1 {
    if a[i].0 != b[i].0 || a[i].1 != b[i].1 {
      return false
    }
  }
  true
}

///|
/// Record the current durable view after a mutating filesystem call. Repeated
/// identical images are collapsed; a crash while a write is only in the page
/// cache is therefore represented once by the still-durable previous state.
fn CrashFs::record_current(self : CrashFs) -> Unit {
  let image = self.crash_image()
  let n = self.recorded_images.length()
  if n == 0 || !images_equal(self.recorded_images[n - 1], image) {
    self.recorded_images.push(image)
  }
}

///|
/// Start a new high-level step. Images recorded by subsequent mutating calls
/// become the in-flight crash points of that step.
pub fn CrashFs::begin_step_recording(self : CrashFs) -> Unit {
  self.recorded_images = []
}

///|
/// Take and clear the in-flight images recorded since the last
/// `begin_step_recording`.
pub fn CrashFs::take_recorded_images(
  self : CrashFs,
) -> Array[Array[(String, Bytes)]] {
  let out = self.recorded_images
  self.recorded_images = []
  out
}

///|
fn index_of_file(files : Array[File], path : String) -> Int32? {
  for i = 0; i < files.length(); i = i + 1 {
    if files[i].path == path {
      return Some(i)
    }
  }
  None
}

///|
fn index_of_content(content : Array[(Int32, Bytes)], id : Int32) -> Int32? {
  for i = 0; i < content.length(); i = i + 1 {
    if content[i].0 == id {
      return Some(i)
    }
  }
  None
}

///|
fn CrashFs::durable_bytes(self : CrashFs, id : Int32) -> Bytes {
  match index_of_content(self.durable_content, id) {
    Some(i) => self.durable_content[i].1
    None => b""
  }
}

///|
pub fn CrashFs::exists(self : CrashFs, path : String) -> Bool {
  index_of_file(self.files, path) is Some(_)
}

///|
pub fn CrashFs::read(self : CrashFs, path : String) -> Bytes raise FsError {
  match index_of_file(self.files, path) {
    Some(i) => self.files[i].data
    None => raise FsError::NotFound(path)
  }
}

///|
/// Replace the bytes in `[offset, offset + data.length())`. Writes beyond the
/// current end are rejected; append is `write(path, length, data)`.
pub fn CrashFs::write(
  self : CrashFs,
  path : String,
  offset : Int32,
  data : Bytes,
) -> Unit raise FsError {
  guard index_of_file(self.files, path) is Some(i) else {
    raise FsError::NotFound(path)
  }
  let old = self.files[i].data
  guard offset >= 0 && offset <= old.length() else {
    raise FsError::InvalidWrite(path)
  }
  let end = offset + data.length()
  guard end >= offset else { raise FsError::InvalidWrite(path) }
  let buf = @buffer.Buffer(
    capacity=if end > old.length() { end } else { old.length() },
  )
  buf.write_bytesview(old[0:offset])
  buf.write_bytesview(data)
  if end < old.length() {
    buf.write_bytesview(old[end:])
  }
  self.files[i].data = buf.to_bytes()
  self.record_current()
}

///|
/// Set the file length to `size`; extending fills the new bytes with zero.
pub fn CrashFs::truncate(
  self : CrashFs,
  path : String,
  size : Int32,
) -> Unit raise FsError {
  guard index_of_file(self.files, path) is Some(i) else {
    raise FsError::NotFound(path)
  }
  guard size >= 0 else { raise FsError::InvalidWrite(path) }
  let old = self.files[i].data
  if size == old.length() {
    return
  }
  let buf = @buffer.Buffer(capacity=size)
  let prefix_len = if size < old.length() { size } else { old.length() }
  buf.write_bytesview(old[0:prefix_len])
  for _j = old.length(); _j < size; _j = _j + 1 {
    buf.write_byte(0)
  }
  self.files[i].data = buf.to_bytes()
  self.record_current()
}

///|
pub fn CrashFs::create(self : CrashFs, path : String) -> Unit raise FsError {
  if index_of_file(self.files, path) is Some(_) {
    raise FsError::AlreadyExists(path)
  }
  let id = self.next_id
  self.next_id = self.next_id + 1
  self.files.push({ path, id, data: b"", })
  self.record_current()
}

///|
pub fn CrashFs::remove(self : CrashFs, path : String) -> Unit raise FsError {
  guard index_of_file(self.files, path) is Some(i) else {
    raise FsError::NotFound(path)
  }
  let keep : Array[File] = []
  for j = 0; j < self.files.length(); j = j + 1 {
    if j != i {
      keep.push(self.files[j])
    }
  }
  self.files = keep
  self.record_current()
}

///|
/// Rename a working-directory entry. If `to` exists its working entry is
/// replaced; the old durable directory is unchanged until `sync_dir`.
pub fn CrashFs::rename(
  self : CrashFs,
  from : String,
  to : String,
) -> Unit raise FsError {
  guard index_of_file(self.files, from) is Some(i) else {
    raise FsError::NotFound(from)
  }
  if from == to {
    return
  }
  let keep : Array[File] = []
  for j = 0; j < self.files.length(); j = j + 1 {
    if j != i && self.files[j].path != to {
      keep.push(self.files[j])
    }
  }
  let moving = self.files[i]
  keep.push({ path: to, id: moving.id, data: moving.data, })
  self.files = keep
  self.record_current()
}

///|
/// fsync a file: its current bytes become the durable content for its inode.
/// This does not make a newly created directory entry visible by itself.
pub fn CrashFs::sync_file(self : CrashFs, path : String) -> Unit raise FsError {
  guard index_of_file(self.files, path) is Some(i) else {
    raise FsError::NotFound(path)
  }
  let file = self.files[i]
  match index_of_content(self.durable_content, file.id) {
    Some(k) => self.durable_content[k] = (file.id, file.data)
    None => self.durable_content.push((file.id, file.data))
  }
  self.record_current()
}

///|
/// fsync the directory: persist the current set of names and their inode IDs.
pub fn CrashFs::sync_dir(self : CrashFs) -> Unit {
  let entries : Array[(String, Int32)] = []
  for file in self.files {
    entries.push((file.path, file.id))
  }
  self.durable_entries = entries
  self.record_current()
}

///|
/// The state visible after a crash at the latest durability barrier. File
/// bytes are fresh copies, so mutating the result cannot mutate the model.
pub fn CrashFs::crash_image(self : CrashFs) -> Array[(String, Bytes)] {
  let image : Array[(String, Bytes)] = []
  for entry in self.durable_entries {
    let (path, id) = entry
    image.push((path, self.durable_bytes(id)))
  }
  image
}
