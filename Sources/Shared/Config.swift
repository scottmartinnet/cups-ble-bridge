// The printers set up for Bluetooth: kept by the app, read by the bridge for each job.

import Foundation

struct PrinterSetup: Codable, Identifiable, Equatable {
  /// The CUPS queue's name.
  var queue: String
  /// The printer's Bluetooth LE name.
  var printer: String
  /// The local port its queue sends jobs to (one of Config.ports).
  var port: Int
  /// Extra address options (service=…&characteristic=…&chunk=…&timeout=…), or empty.
  var options: String = ""

  var id: String { queue }

  var target: Target {
    get throws {
      let name = printer.addingPercentEncoding(withAllowedCharacters: .urlHostAllowed) ?? printer
      return try Target(uri: "ble://\(name)\(options.isEmpty ? "" : "?\(options)")")
    }
  }
}

enum Config {
  /// The ports the bridge's launchd agent listens on (Resources/agent.plist): one per printer.
  static let ports = Array(9124...9131)

  static let directory = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/cups-ble-bridge")
  static let file = directory.appendingPathComponent("printers.json")
  static let log = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/cups-ble-bridge.log")

  static func load() -> [PrinterSetup] {
    guard let data = try? Data(contentsOf: file) else { return [] }
    return (try? JSONDecoder().decode([PrinterSetup].self, from: data)) ?? []
  }

  static func save(_ printers: [PrinterSetup]) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(printers).write(to: file, options: .atomic)
  }

  /// The first port no printer uses, or nil when all are taken.
  static func freePort(_ printers: [PrinterSetup]) -> Int? {
    ports.first { p in !printers.contains { $0.port == p } }
  }
}
