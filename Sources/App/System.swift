// What the app asks of macOS: the print system (CUPS) and administrator rights.

import AppKit
import Foundation

/// A CUPS queue, as `lpstat -v` and `lpstat -l -p` list it.
struct Queue: Hashable {
  let name: String
  let device: String
  /// What print dialogs call it (printer-info), e.g. "RP425(ZPL 203DPI)".
  var description: String
  var isBridge: Bool { device.hasPrefix("socket://127.0.0.1:") }
}

enum System {
  @discardableResult
  static func run(_ path: String, _ args: [String]) throws -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let out = Pipe()
    p.standardOutput = out
    p.standardError = out
    try p.run()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    let text = String(decoding: data, as: UTF8.self)
    guard p.terminationStatus == 0 else { throw BLEError(text.isEmpty ? "\(path) failed." : text) }
    return text
  }

  static func queues() -> [Queue] {
    // printer <name> is …  /  \tDescription: <description>
    var descriptions: [String: String] = [:]
    var current: String?
    for line in ((try? run("/usr/bin/lpstat", ["-l", "-p"])) ?? "").split(separator: "\n") {
      if line.hasPrefix("printer ") { current = line.split(separator: " ").dropFirst().first.map(String.init) }
      else if let current, let r = line.range(of: "Description: ") { descriptions[current] = String(line[r.upperBound...]) }
    }
    // device for <name>: <uri>
    return ((try? run("/usr/bin/lpstat", ["-v"])) ?? "").split(separator: "\n").compactMap { line in
      guard line.hasPrefix("device for "), let colon = line.range(of: ": ") else { return nil }
      let name = String(line[line.index(line.startIndex, offsetBy: 11)..<colon.lowerBound])
      let description = descriptions[name].flatMap { $0.isEmpty ? nil : $0 } ?? name
      return Queue(name: name, device: String(line[colon.upperBound...]), description: description)
    }
  }

  /// Runs a command as root, after macOS asks for an administrator's password.
  static func runAsAdmin(_ args: [String]) throws {
    let shell = args.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
    let script = "do shell script \"\(shell.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\" with administrator privileges"
    var error: NSDictionary?
    NSAppleScript(source: script)?.executeAndReturnError(&error)
    if let error {
      if (error[NSAppleScript.errorNumber] as? Int) == -128 { throw BLEError("Cancelled.") }
      throw BLEError(error[NSAppleScript.errorMessage] as? String ?? "The command failed.")
    }
  }

  /// A queue for the bridge, using the driver (and settings) of a printer already set up on this Mac.
  static func addQueue(_ name: String, port: Int, copying existing: String, description: String) throws {
    try runAsAdmin(["/usr/sbin/lpadmin", "-p", name, "-E", "-v", "socket://127.0.0.1:\(port)",
                    "-P", "/etc/cups/ppd/\(existing).ppd", "-D", description, "-o", "printer-is-shared=false"])
  }

  static func removeQueue(_ name: String) throws {
    try runAsAdmin(["/usr/sbin/lpadmin", "-x", name])
  }

  static func printTestPage(_ queue: String) throws {
    try run("/usr/bin/lp", ["-d", queue, "-t", "Test page", "/usr/share/cups/data/testprint"])
  }

  /// A queue name from a printer's name: letters, digits and _ only.
  static func queueName(for printer: String) -> String {
    String(printer.map { $0.isLetter || $0.isNumber ? $0 : "_" })
  }
}
