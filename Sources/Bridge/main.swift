// cups-ble-bridge: sends print jobs to Bluetooth LE printers.
//
// Each Bluetooth printer has a CUPS queue whose device is socket://127.0.0.1:<port>. The app's launchd agent
// (Resources/agent.plist) listens on those ports and starts `cups-ble-bridge serve` when a job arrives; it reads
// the job, looks up which printer the port is for (Config), sends the job over Bluetooth LE, and exits once idle.
// CUPS can't do the Bluetooth part itself: macOS refuses Bluetooth to CUPS backends (as _lp or root).
//
//   cups-ble-bridge                      list Bluetooth LE devices in range
//   cups-ble-bridge probe ble://<name>   show how it would write to that printer, sending nothing
//   cups-ble-bridge send ble://<name>    send stdin to that printer
//   cups-ble-bridge serve                (launchd) take jobs from the agent's sockets

import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
setvbuf(stderr, nil, _IOLBF, 0)

let stamp = ISO8601DateFormatter()
func log(_ message: String) {
  FileHandle.standardError.write("\(stamp.string(from: Date())) \(message)\n".data(using: .utf8)!)
}

func target(_ uri: String) -> Target {
  do { return try Target(uri: uri) } catch { log(error.localizedDescription); exit(1) }
}

func list() -> Never {
  print("Bluetooth LE devices in range (10 s); a printer that's connected to another app won't show:")
  let scanner = BLEScanner()
  scanner.onFound = { name, rssi, isPrinter in
    print("  ble://\(name.addingPercentEncoding(withAllowedCharacters: .urlHostAllowed) ?? name)    signal \(rssi) dBm\(isPrinter ? "    printer" : "")")
  }
  scanner.onProblem = { log($0); exit(1) }
  scanner.start()
  DispatchQueue.main.asyncAfter(deadline: .now() + 10) { exit(0) }
  dispatchMain()
}

func probe(_ uri: String) -> Never {
  BLEJob(target: target(uri), log: log) { result in
    switch result {
    case .success(let plan):
      print("Would write with \(plan.summary).")
      print("Writable characteristics:")
      for w in plan.writable {
        print("  service \(w.service.uuidString)  characteristic \(w.characteristic.uuidString)  \(w.acknowledged ? "acknowledged" : "unacknowledged")")
      }
      exit(0)
    case .failure(let error):
      log(error.localizedDescription)
      exit(1)
    }
  }
  dispatchMain()
}

func send(_ uri: String) -> Never {
  let t = target(uri)
  let data = FileHandle.standardInput.readDataToEndOfFile()
  if data.isEmpty { exit(0) }
  BLEJob(target: t, data: data, log: log) { result in
    switch result {
    case .success: log("Sent \(data.count) bytes to \(t.name)."); exit(0)
    case .failure(let error): log(error.localizedDescription); exit(1)
    }
  }
  dispatchMain()
}

// MARK: serve

/// Jobs waiting for the printer, sent one at a time: (port, data, connection).
var waiting: [(port: Int, data: Data, connection: Int32)] = []
var sending = false
var reading = 0
var idleCheck = 0
var listeners: [DispatchSourceRead] = []

func serve() -> Never {
  try? FileManager.default.createDirectory(at: Config.log.deletingLastPathComponent(), withIntermediateDirectories: true)
  freopen(Config.log.path, "a", stderr)

  let fdsOut = UnsafeMutablePointer<UnsafeMutablePointer<Int32>>.allocate(capacity: 1)
  var count = 0
  let err = launch_activate_socket("Listeners", fdsOut, &count)
  guard err == 0 else { log("Not started by launchd with its sockets (error \(err))."); exit(1) }
  let fds = Array(UnsafeBufferPointer(start: fdsOut.pointee, count: count))
  free(fdsOut.pointee)
  fdsOut.deallocate()

  for fd in fds {
    let port = localPort(fd)
    let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
    source.setEventHandler { accept(on: fd, port: port) }
    source.resume()
    listeners.append(source)
  }
  exitWhenIdle()
  dispatchMain()
}

/// A job arriving: read it whole (CUPS sends it, then closes its side), then queue it.
func accept(on fd: Int32, port: Int) {
  let connection = Darwin.accept(fd, nil, nil)
  guard connection >= 0 else { return }
  _ = fcntl(connection, F_SETFL, fcntl(connection, F_GETFL) & ~O_NONBLOCK)
  reading += 1
  DispatchQueue.global().async {
    let data = readAll(connection)
    DispatchQueue.main.async {
      reading -= 1
      if data.isEmpty { close(connection); exitWhenIdle(); return }
      waiting.append((port, data, connection))
      sendNext()
    }
  }
}

func sendNext() {
  guard !sending, !waiting.isEmpty else { return exitWhenIdle() }
  let job = waiting.removeFirst()
  let finish = { (message: String) in
    log(message)
    close(job.connection)  // CUPS counts the job done when the connection closes
    sending = false
    sendNext()
  }
  guard let setup = Config.load().first(where: { $0.port == job.port }) else {
    return finish("A job of \(job.data.count) bytes came on port \(job.port), which no printer uses.")
  }
  let t: Target
  do { t = try setup.target } catch { return finish("\(setup.queue): \(error.localizedDescription)") }
  sending = true
  log("\(setup.queue): job of \(job.data.count) bytes for \(t.name).")
  BLEJob(target: t, data: job.data, log: { log("\(setup.queue): \($0)") }) { result in
    switch result {
    case .success: finish("\(setup.queue): sent \(job.data.count) bytes.")
    case .failure(let error): finish("\(setup.queue): ERROR: \(error.localizedDescription)")
    }
  }
}

/// Exits after 30 s with nothing to read or send; launchd starts it again for the next job.
func exitWhenIdle() {
  idleCheck += 1
  let check = idleCheck
  DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
    if check == idleCheck && !sending && waiting.isEmpty && reading == 0 { exit(0) }
  }
}

func readAll(_ fd: Int32) -> Data {
  var timeout = timeval(tv_sec: 60, tv_usec: 0)
  setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
  var data = Data()
  var buffer = [UInt8](repeating: 0, count: 65536)
  while true {
    let n = read(fd, &buffer, buffer.count)
    if n <= 0 { break }
    data.append(buffer, count: n)
  }
  return data
}

func localPort(_ fd: Int32) -> Int {
  var address = sockaddr_in()
  var length = socklen_t(MemoryLayout<sockaddr_in>.size)
  _ = withUnsafeMutablePointer(to: &address) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
  }
  return Int(UInt16(bigEndian: address.sin_port))
}

// MARK: main

let args = Array(CommandLine.arguments.dropFirst())
switch (args.first, args.count) {
case (nil, _): list()
case ("probe", 2): probe(args[1])
case ("send", 2): send(args[1])
case ("serve", 1): serve()
default:
  log("Usage: cups-ble-bridge [probe ble://<name> | send ble://<name> | serve]")
  exit(1)
}
