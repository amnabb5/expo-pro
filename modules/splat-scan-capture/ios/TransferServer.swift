import Foundation
import Network

/**
 * Small local HTTP server so the dataset zip can be downloaded from a
 * Windows PC browser on the same Wi-Fi (AirDrop does not work with Windows).
 *
 * Endpoints:
 *   GET /         - simple dark HTML page with session name + size + link
 *   GET /download - streams export.zip (Content-Length, Connection: close)
 */
final class TransferServer {
  static let shared = TransferServer()

  private var listener: NWListener?
  private let queue = DispatchQueue(label: "splatscan.transfer")
  private var zipURL: URL?
  private var sessionName = ""
  private(set) var servedCount = 0
  private(set) var port: UInt16 = 0

  func start(sessionId: String, completion: @escaping (Result<[String: Any], Error>) -> Void) {
    stop()
    let dir = FileSystemHelper.capturesRoot.appendingPathComponent("Capture_\(sessionId)")
    let zip = dir.appendingPathComponent("export.zip")
    guard FileManager.default.fileExists(atPath: zip.path) else {
      completion(.failure(NSError(domain: "SplatScan", code: 700,
        userInfo: [NSLocalizedDescriptionKey: "Build the export zip first."])))
      return
    }
    zipURL = zip
    let index = SessionStore.shared.entry(id: sessionId)
    sessionName = (index?["name"] as? String) ?? "capture"
    let ip = localIPAddress() ?? "0.0.0.0"

    queue.async { [weak self] in
      guard let self = self else { return }
      let ports: [UInt16] = [8787, 8788, 8789, 8790, 8080, 8081]
      var index = 0
      var finished = false

      func attempt() {
        guard index < ports.count else {
          if !finished {
            finished = true
            DispatchQueue.main.async {
              completion(.failure(NSError(domain: "SplatScan", code: 701,
                userInfo: [NSLocalizedDescriptionKey: "No free port between 8787 and 8081."])))
            }
          }
          return
        }
        let p = ports[index]
        index += 1
        do {
          let params = NWParameters.tcp
          params.allowLocalEndpointReuse = true
          let l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: p)!)
          l.newConnectionHandler = { [weak self] conn in
            self?.handle(conn)
          }
          l.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .ready:
              guard !finished else { return }
              finished = true
              self.port = p
              let url = "http://\(ip):\(p)"
              SplatScanCaptureModule.transferSink?(true, url, self.servedCount)
              DispatchQueue.main.async {
                completion(.success(["active": true, "url": url, "served": self.servedCount]))
              }
            case .failed:
              l.cancel()
              if !finished { self.queue.async { attempt() } }
            default:
              break
            }
          }
          self.listener = l
          l.start(queue: self.queue)
        } catch {
          self.queue.async { attempt() }
        }
      }
      attempt()
    }
  }

  func stop() {
    listener?.cancel()
    listener = nil
    pendingListener?.cancel()
    pendingListener = nil
    SplatScanCaptureModule.transferSink?(false, "", servedCount)
  }

  // MARK: connection handling

  private func handle(_ conn: NWConnection) {
    conn.start(queue: queue)
    receiveRequest(conn, buffer: Data())
  }

  private func receiveRequest(_ conn: NWConnection, buffer: Data) {
    conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, error in
      guard let self = self else { return }
      if let data = data {
        var buf = buffer
        buf.append(data)
        if let range = buf.range(of: Data("\r\n\r\n".utf8)) {
          let head = String(data: buf.subdata(in: buf.startIndex..<range.lowerBound), encoding: .utf8) ?? ""
          self.route(head, conn: conn)
          return
        }
        if buf.count > 16384 {
          conn.cancel()
          return
        }
        self.receiveRequest(conn, buffer: buf)
      } else if error != nil {
        conn.cancel()
      }
    }
  }

  private func route(_ head: String, conn: NWConnection) {
    let firstLine = head.split(separator: "\r\n").first.map(String.init) ?? ""
    let parts = firstLine.split(separator: " ").map(String.init)
    let path = parts.count > 1 ? parts[1] : "/"

    if path == "/download" || path == "/download/" {
      sendFile(conn)
    } else {
      sendIndex(conn)
    }
  }

  private func sendIndex(_ conn: NWConnection) {
    let size = zipURL.map { FileSystemHelper.directorySize($0.deletingLastPathComponent()) } ?? 0
    let zipSize = zipURL.flatMap { (try? FileManager.default.attributesOfItem(atPath: $0.path)) }
      .map { ($0[.size] as? NSNumber)?.int64Value ?? 0 } ?? 0
    let html = """
    <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
    <title>SplatScan transfer</title><style>
    body{background:#0d0d0f;color:#f2f2f5;font-family:-apple-system,Segoe UI,Roboto,sans-serif;margin:0;padding:48px 24px}
    .wrap{max-width:560px;margin:0 auto}h1{font-size:22px;font-weight:600;margin:0 0 4px}
    .sub{color:#9a9aa0;font-size:14px;margin-bottom:28px}a.btn{display:inline-block;background:#ff9f0a;color:#000;
    font-weight:600;text-decoration:none;padding:12px 22px;border-radius:10px;font-size:16px}
    .row{margin-top:24px;font-size:13px;color:#9a9aa0;line-height:1.6}
    code{background:#1b1b1e;padding:2px 6px;border-radius:4px;color:#e8e8ec}
    </style></head><body><div class="wrap">
    <h1>\(escapeHtml(sessionName))</h1>
    <div class="sub">SplatScan dataset export - zip \(formatBytes(zipSize)), session \(formatBytes(size))</div>
    <a class="btn" href="/download">Download ZIP</a>
    <div class="row">Keep the SplatScan app in the foreground until the download finishes.<br>
    The zip contains the full dataset: <code>transforms.json</code>, <code>images/</code>, <code>depths/</code>,
    <code>sparse/0/</code>, <code>pointcloud.ply</code>, <code>video.mp4</code>, <code>metadata.json</code>.</div>
    </div></body></html>
    """
    let body = Data(html.utf8)
    var response = Data()
    response.append(Data("HTTP/1.1 200 OK\r\n".utf8))
    response.append(Data("Content-Type: text/html; charset=utf-8\r\n".utf8))
    response.append(Data("Content-Length: \(body.count)\r\n".utf8))
    response.append(Data("Connection: close\r\n\r\n".utf8))
    response.append(body)
    conn.send(content: response, completion: .contentProcessed { _ in conn.cancel() })
  }

  private func sendFile(_ conn: NWConnection) {
    guard let url = zipURL,
          let fh = try? FileHandle(forReadingFrom: url) else {
      conn.send(content: Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8),
                completion: .contentProcessed { _ in conn.cancel() })
      return
    }
    let size = (try? FileManager.default.attributesOfItem(atPath: url.path))
      .map { ($0[.size] as? NSNumber)?.int64Value ?? 0 } ?? 0
    var head = Data()
    head.append(Data("HTTP/1.1 200 OK\r\n".utf8))
    head.append(Data("Content-Type: application/zip\r\n".utf8))
    head.append(Data("Content-Length: \(size)\r\n".utf8))
    head.append(Data("Content-Disposition: attachment; filename=\"\(escapeHtml(sessionName)).zip\"\r\n".utf8))
    head.append(Data("Connection: close\r\n\r\n".utf8))

    var sent: Int64 = 0
    let chunkSize = 1 << 20

    func sendChunk() {
      guard let data = try? fh.read(upToLength: chunkSize), !data.isEmpty else {
        fh.closeFile()
        servedCount += 1
        SplatScanCaptureModule.transferSink?(true, "http://\(localIPAddress() ?? "0.0.0.0"):\(port)", servedCount)
        conn.cancel()
        return
      }
      sent += Int64(data.count)
      conn.send(content: data, completion: .contentProcessed { _ in
        sendChunk()
      })
    }
    conn.send(content: head, completion: .contentProcessed { _ in
      sendChunk()
    })
  }

  // MARK: helpers

  private func escapeHtml(_ s: String) -> String {
    s.replacingOccurrences(of: "&", with: "&amp;")
      .replacingOccurrences(of: "<", with: "&lt;")
      .replacingOccurrences(of: ">", with: "&gt;")
      .replacingOccurrences(of: "\"", with: "&quot;")
  }

  private func formatBytes(_ b: Int64) -> String {
    let f = ByteCountFormatter()
    f.countStyle = .file
    return f.string(fromByteCount: b)
  }

  private func localIPAddress() -> String? {
    var ifaddr: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&ifaddr) == 0 else { return nil }
    defer { freeifaddrs(ifaddr) }

    var ptr = ifaddr
    var fallback: String?
    while let p = ptr {
      let iface = p.pointee
      if let sa = iface.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) {
        let name = String(cString: iface.ifa_name)
        if name.hasPrefix("en") {
          var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
          let result = getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count),
                                   nil, 0, NI_NUMERICHOST)
          if result == 0 {
            let ip = String(cString: host)
            if name == "en0" { return ip }
            if fallback == nil { fallback = ip }
          }
        }
      }
      ptr = iface.ifa_next
    }
    return fallback
  }
}
