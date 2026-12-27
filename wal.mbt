///|
/// Durability policy of the reference WAL.
pub(all) enum Durability {
  SyncEach
  NoSync
  /// Adversarial negative control: a batch is split into one synced record
  /// per operation. Whole-step boundaries pass; only an in-flight check can
  /// notice that the supposedly atomic batch was partially committed.
  SplitBatch
}

///|
pub fn Durability::label(self : Durability) -> String {
  match self {
    SyncEach => "sync_each"
    NoSync => "no_sync"
    SplitBatch => "split_batch"
  }
}

///|
/// The result of scanning a WAL image from byte zero.
/// `valid_bytes` is the length of the complete, checksum-valid prefix that
/// recovery applied. Everything after it is ignored as a torn/corrupt tail.
pub(all) struct ScanResult {
  records : Int32
  valid_bytes : Int32
  state : State
}

///|
/// Reference WAL framing (all integers little-endian):
///
///   magic[4] = "MCR1" | payload_len:u32 | crc32(payload):u32 | payload
///   payload  = op_count:u32 | repeated(op_kind:u8, key_len:u32,
///                                   value_len:u32, key, value)
///
/// A payload is one atomic commit. CRC covers the whole payload, so a torn
/// or edited payload is rejected before any of its operations are applied.
let wal_magic : Bytes = b"MCR1"

///|
fn write_u32_le(buf : @buffer.Buffer, value : UInt32) -> Unit {
  for i = 0; i < 4; i = i + 1 {
    buf.write_byte(((value >> (i * 8)) & 0xFFU).reinterpret_as_int().to_byte())
  }
}

///|
fn read_u32_le(bytes : BytesView, at : Int32) -> UInt32 {
  let b0 = bytes[at].to_int().reinterpret_as_uint()
  let b1 = bytes[at + 1].to_int().reinterpret_as_uint()
  let b2 = bytes[at + 2].to_int().reinterpret_as_uint()
  let b3 = bytes[at + 3].to_int().reinterpret_as_uint()
  b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
}

///|
fn encode_payload(ops : Array[WalOp]) -> Bytes {
  let buf = @buffer.Buffer()
  write_u32_le(buf, ops.length().reinterpret_as_uint())
  for op in ops {
    match op {
      Set(key, value) => {
        let key_bytes = @utf8.encode(key)
        let value_bytes = @utf8.encode(value)
        buf.write_byte(0)
        write_u32_le(buf, key_bytes.length().reinterpret_as_uint())
        write_u32_le(buf, value_bytes.length().reinterpret_as_uint())
        buf.write_bytesview(key_bytes)
        buf.write_bytesview(value_bytes)
      }
      Remove(key) => {
        let key_bytes = @utf8.encode(key)
        buf.write_byte(1)
        write_u32_le(buf, key_bytes.length().reinterpret_as_uint())
        write_u32_le(buf, 0U)
        buf.write_bytesview(key_bytes)
      }
    }
  }
  buf.to_bytes()
}

///|
/// Encode one atomic commit as one self-delimiting, checksummed WAL frame.
pub fn encode_record(ops : Array[WalOp]) -> Bytes {
  let payload = encode_payload(ops)
  let buf = @buffer.Buffer()
  buf.write_bytesview(wal_magic)
  write_u32_le(buf, payload.length().reinterpret_as_uint())
  write_u32_le(buf, crc32(payload))
  buf.write_bytesview(payload)
  buf.to_bytes()
}

///|
fn decode_payload(payload : BytesView) -> Array[WalOp]? {
  if payload.length() < 4 {
    return None
  }
  let count_u = read_u32_le(payload, 0)
  if count_u > payload.length().reinterpret_as_uint() {
    return None
  }
  let count = count_u.reinterpret_as_int()
  let mut p = 4
  let ops : Array[WalOp] = []
  for _i = 0; _i < count; _i = _i + 1 {
    if p >= payload.length() {
      return None
    }
    let kind = payload[p].to_int()
    p = p + 1
    if p + 8 > payload.length() {
      return None
    }
    let key_len_u = read_u32_le(payload, p)
    let value_len_u = read_u32_le(payload, p + 4)
    p = p + 8
    if key_len_u > (payload.length() - p).reinterpret_as_uint() {
      return None
    }
    let key_len = key_len_u.reinterpret_as_int()
    if value_len_u > (payload.length() - p - key_len).reinterpret_as_uint() {
      return None
    }
    let value_len = value_len_u.reinterpret_as_int()
    if kind != 0 && kind != 1 {
      return None
    }
    if kind == 1 && value_len != 0 {
      return None
    }
    let key = @utf8.decode(payload[p:p + key_len]) catch { _ => return None }
    p = p + key_len
    let value = @utf8.decode(payload[p:p + value_len]) catch {
      _ => return None
    }
    p = p + value_len
    if kind == 0 {
      ops.push(WalOp::Set(key, value))
    } else {
      ops.push(WalOp::Remove(key))
    }
  }
  if p != payload.length() {
    return None
  }
  Some(ops)
}

///|
/// Scan a WAL image. Complete valid records are applied atomically and in
/// order. The first short header, wrong magic, bad checksum, or malformed
/// payload ends the valid prefix; nothing from that frame is applied.
pub fn scan_wal(bytes : BytesView) -> ScanResult {
  let total = bytes.length()
  let state : State = []
  let mut records = 0
  let mut p = 0
  while p < total {
    let remaining = total - p
    if remaining < 12 {
      break
    }
    for i = 0; i < 4; i = i + 1 {
      if bytes[p + i] != wal_magic[i] {
        return { records, valid_bytes: p, state, }
      }
    }
    let payload_len_u = read_u32_le(bytes, p + 4)
    if payload_len_u > (remaining - 12).reinterpret_as_uint() {
      break
    }
    let payload_len = payload_len_u.reinterpret_as_int()
    let end = p + 12 + payload_len
    let stored_crc = read_u32_le(bytes, p + 8)
    let payload = bytes[p + 12:end]
    if crc32(payload) != stored_crc {
      return { records, valid_bytes: p, state, }
    }
    guard decode_payload(payload) is Some(ops) else {
      return { records, valid_bytes: p, state, }
    }
    for op in ops {
      apply_wal_op(state, op)
    }
    records = records + 1
    p = end
  }
  { records, valid_bytes: p, state, }
}

///|
/// A reference append-only key/value WAL over CrashFs. It is intentionally
/// small: one `commit` is one checksummed frame, and one record carries one
/// atomic action. It exists to make the harness executable; it is not meant
/// to replace a production storage engine.
pub(all) struct WalStore {
  fs : CrashFs
  mode : Durability
}

///|
pub fn WalStore::create(mode : Durability) -> WalStore {
  let fs = CrashFs::new([("wal", b"")])
  { fs, mode, }
}

///|
pub fn WalStore::commit(
  self : WalStore,
  ops : Array[WalOp],
) -> Unit raise FsError {
  match self.mode {
    SyncEach => {
      let old = self.fs.read("wal")
      self.fs.write("wal", old.length(), encode_record(ops))
      self.fs.sync_file("wal")
    }
    NoSync => {
      let old = self.fs.read("wal")
      self.fs.write("wal", old.length(), encode_record(ops))
    }
    SplitBatch =>
      for op in ops {
        let old = self.fs.read("wal")
        self.fs.write("wal", old.length(), encode_record([op]))
        self.fs.sync_file("wal")
      }
  }
}

///|
pub fn WalStore::flush(self : WalStore) -> Unit raise FsError {
  self.fs.sync_file("wal")
}

///|
pub fn WalStore::image(self : WalStore) -> Array[(String, Bytes)] {
  self.fs.crash_image()
}

///|
pub fn WalStore::wal_bytes(self : WalStore) -> Bytes raise FsError {
  self.fs.read("wal")
}

///|
pub fn WalStore::recover(self : WalStore) -> State raise FsError {
  scan_wal(self.fs.read("wal")).state
}

///|
/// Recover only the reference WAL from a CrashFs image. A missing WAL is
/// treated as an empty WAL (the logical state is empty).
pub fn recover_wal_image(image : Array[(String, Bytes)]) -> State {
  for entry in image {
    let (path, bytes) = entry
    if path == "wal" {
      return scan_wal(bytes).state
    }
  }
  []
}
