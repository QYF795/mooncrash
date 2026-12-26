///|
/// CRC-32 (IEEE 802.3): reflected polynomial 0xEDB88320, initial value
/// 0xFFFFFFFF, final XOR 0xFFFFFFFF. Used only for WAL record integrity;
/// it is not a cryptographic hash.
let crc_table : Array[UInt32] = {
  let table : Array[UInt32] = []
  for i = 0; i < 256; i = i + 1 {
    let mut c = i.reinterpret_as_uint()
    for _j = 0; _j < 8; _j = _j + 1 {
      if (c & 1U) == 1U {
        c = 0xEDB88320U ^ (c >> 1)
      } else {
        c = c >> 1
      }
    }
    table.push(c)
  }
  table
}

///|
pub fn crc32(data : BytesView) -> UInt32 {
  let mut c = 0xFFFFFFFFU
  for i = 0; i < data.length(); i = i + 1 {
    let idx = (c ^ data[i].to_int().reinterpret_as_uint()) & 0xFFU
    c = crc_table[idx.reinterpret_as_int()] ^ (c >> 8)
  }
  c ^ 0xFFFFFFFFU
}
