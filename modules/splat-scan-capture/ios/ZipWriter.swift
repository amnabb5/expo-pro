import Foundation

/**
 * Minimal ZIP writer (STORED method, no compression).
 *
 * JPEG/PNG/MP4 payloads are already compressed, so STORED keeps the writer
 * tiny and safe (no deflate bugs). Pure streaming implementation with CRC32:
 *   - local file headers + data
 *   - central directory
 *   - end-of-central-directory record
 * Files must be < 4 GiB each (ZIP64 not implemented; captures stay far below).
 */
enum ZipWriter {
  static func write(files: [(url: URL, arcPath: String)], to output: URL,
                    progress: @escaping (Double) -> Void) throws {
    let fm = FileManager.default
    fm.createFile(atPath: output.path, contents: nil)
    guard let out = try? FileHandle(forWritingTo: output) else {
      throw NSError(domain: "SplatScan", code: 600,
                    userInfo: [NSLocalizedDescriptionKey: "Cannot open zip output file"])
    }
    defer { out.closeFile() }

    // DOS timestamp (second resolution, from 1980)
    let now = Date()
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone.current
    let year = max(1980, cal.component(.year, from: now))
    let month = cal.component(.month, from: now)
    let day = cal.component(.day, from: now)
    let hour = cal.component(.hour, from: now)
    let minute = cal.component(.minute, from: now)
    let second = cal.component(.second, from: now)
    let dosTime = UInt32(hour << 11 | minute << 5 | (second / 2))
    let dosDate = UInt32((year - 1980) << 9 | month << 5 | day)

    struct Entry {
      let arcPath: String
      let size: UInt64
      let crc: UInt32
      let offset: UInt64
    }

    var entries: [Entry] = []
    var currentOffset: UInt64 = 0
    let chunkSize = 1 << 20 // 1 MiB

    for (fileIndex, file) in files.enumerated() {
      let attrs = try fm.attributesOfItem(atPath: file.url.path)
      let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
      guard size < 0xFFFF_0000 else {
        throw NSError(domain: "SplatScan", code: 601,
                      userInfo: [NSLocalizedDescriptionKey: "File too large for zip: \(file.arcPath)"])
      }

      guard let input = try? FileHandle(forReadingFrom: file.url) else {
        throw NSError(domain: "SplatScan", code: 602,
                      userInfo: [NSLocalizedDescriptionKey: "Cannot read \(file.arcPath)"])
      }
      defer { input.closeFile() }

      // pass 1: CRC
      var crc: UInt32 = 0xFFFFFFFF
      while let chunk = try? input.read(upToLength: chunkSize), !chunk.isEmpty {
        chunk.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
          crc = CRC32.update(crc, with: raw.bindMemory(to: UInt8.self))
        }
        if chunk.count < chunkSize { break }
      }
      crc ^= 0xFFFFFFFF
      input.seek(toFileOffset: 0)

      let nameBytes = Data(file.arcPath.utf8)
      let entryOffset = currentOffset

      // local file header
      var header = Data()
      BinaryWriter.uint32LE(0x0403_4b50, into: &header)
      BinaryWriter.uint16LE(20, into: &header)      // version needed
      BinaryWriter.uint16LE(0, into: &header)       // flags
      BinaryWriter.uint16LE(0, into: &header)       // method: stored
      BinaryWriter.uint16LE(UInt16(dosTime), into: &header)
      BinaryWriter.uint16LE(UInt16(dosDate), into: &header)
      BinaryWriter.uint32LE(crc, into: &header)
      BinaryWriter.uint32LE(UInt32(size), into: &header)
      BinaryWriter.uint32LE(UInt32(size), into: &header)
      BinaryWriter.uint16LE(UInt16(nameBytes.count), into: &header)
      BinaryWriter.uint16LE(0, into: &header)       // extra len
      header.append(nameBytes)

      out.write(header)
      currentOffset += UInt64(header.count)

      // data
      while let chunk = try? input.read(upToLength: chunkSize), !chunk.isEmpty {
        out.write(chunk)
        currentOffset += UInt64(chunk.count)
        if chunk.count < chunkSize { break }
      }

      entries.append(Entry(arcPath: file.arcPath, size: size, crc: crc, offset: entryOffset))

      progress(Double(fileIndex + 1) / Double(files.count))
    }

    // central directory
    let cdStart = currentOffset
    for e in entries {
      var cd = Data()
      let nameBytes = Data(e.arcPath.utf8)
      BinaryWriter.uint32LE(0x0201_4b50, into: &cd)
      BinaryWriter.uint16LE(20, into: &cd)          // version made by
      BinaryWriter.uint16LE(20, into: &cd)          // version needed
      BinaryWriter.uint16LE(0, into: &cd)           // flags
      BinaryWriter.uint16LE(0, into: &cd)           // method
      BinaryWriter.uint16LE(UInt16(dosTime), into: &cd)
      BinaryWriter.uint16LE(UInt16(dosDate), into: &cd)
      BinaryWriter.uint32LE(e.crc, into: &cd)
      BinaryWriter.uint32LE(UInt32(e.size), into: &cd)
      BinaryWriter.uint32LE(UInt32(e.size), into: &cd)
      BinaryWriter.uint16LE(UInt16(nameBytes.count), into: &cd)
      BinaryWriter.uint16LE(0, into: &cd)           // extra
      BinaryWriter.uint16LE(0, into: &cd)           // comment
      BinaryWriter.uint16LE(0, into: &cd)           // disk start
      BinaryWriter.uint16LE(0, into: &cd)           // internal attrs
      BinaryWriter.uint32LE(0, into: &cd)           // external attrs
      BinaryWriter.uint32LE(UInt32(e.offset), into: &cd)
      cd.append(nameBytes)
      out.write(cd)
      currentOffset += UInt64(cd.count)
    }
    let cdSize = currentOffset - cdStart

    // end of central directory
    var eocd = Data()
    BinaryWriter.uint32LE(0x0605_4b50, into: &eocd)
    BinaryWriter.uint16LE(0, into: &eocd)
    BinaryWriter.uint16LE(0, into: &eocd)
    BinaryWriter.uint16LE(UInt16(entries.count), into: &eocd)
    BinaryWriter.uint16LE(UInt16(entries.count), into: &eocd)
    BinaryWriter.uint32LE(UInt32(cdSize), into: &eocd)
    BinaryWriter.uint32LE(UInt32(cdStart), into: &eocd)
    BinaryWriter.uint16LE(0, into: &eocd)
    out.write(eocd)
  }
}
