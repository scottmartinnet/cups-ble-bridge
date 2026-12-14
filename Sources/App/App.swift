// CUPS BLE Bridge: sets up print queues for Bluetooth LE printers, and the background agent that sends their
// jobs over Bluetooth (the bridge, Sources/Bridge).

import AppKit
import ServiceManagement
import SwiftUI

@main
struct BridgeApp: App {
  @NSApplicationDelegateAdaptor private var delegate: AppDelegate

  var body: some Scene {
    WindowGroup("CUPS BLE Bridge") {
      PrintersView().frame(minWidth: 560, minHeight: 380)
    }
    .windowResizability(.contentSize)
  }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
  func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
}

@MainActor
final class Model: ObservableObject {
  static let agent = SMAppService.agent(plistName: "io.github.scottmartinnet.cups-ble-bridge.agent.plist")

  @Published var printers = Config.load()
  @Published var problem: String?
  @Published var busy = false

  /// Also makes sure the background service is registered while there are printers (e.g. after an update).
  func refresh() {
    printers = Config.load()
    if !printers.isEmpty && Self.agent.status != .enabled { ensureAgent() }
  }

  /// The background agent, registered while any printer is set up. macOS may want it approved in Login Items.
  func ensureAgent() {
    if Self.agent.status != .enabled {
      do { try Self.agent.register() } catch { problem = "The background service couldn’t start: \(error.localizedDescription)" }
    }
    if Self.agent.status == .requiresApproval {
      problem = "Turn on CUPS BLE Bridge in System Settings → General → Login Items, so it can print."
      SMAppService.openSystemSettingsLoginItems()
    }
  }

  func add(printer: String, copying existing: String, options: String) async -> Bool {
    let queue = System.queueName(for: printer)
    guard let port = Config.freePort(printers) else { problem = "All \(Config.ports.count) printer slots are in use."; return false }
    busy = true
    defer { busy = false }
    do {
      try await Task.detached { try System.addQueue(queue, port: port, copying: existing, description: "\(printer) (Bluetooth)") }.value
      var all = Config.load().filter { $0.queue != queue }
      all.append(PrinterSetup(queue: queue, printer: printer, port: port, options: options))
      try Config.save(all)
      ensureAgent()
      refresh()
      return true
    } catch {
      problem = error.localizedDescription
      return false
    }
  }

  func remove(_ setup: PrinterSetup) async {
    busy = true
    defer { busy = false }
    do {
      if System.queues().contains(where: { $0.name == setup.queue }) {
        try await Task.detached { try System.removeQueue(setup.queue) }.value
      }
      let rest = Config.load().filter { $0.queue != setup.queue }
      try Config.save(rest)
      if rest.isEmpty { try? await Self.agent.unregister() }
      refresh()
    } catch {
      problem = error.localizedDescription
    }
  }

  func testPage(_ setup: PrinterSetup) {
    do { try System.printTestPage(setup.queue) } catch { problem = error.localizedDescription }
  }
}

struct PrintersView: View {
  @StateObject private var model = Model()
  @State private var adding = false

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if model.printers.isEmpty {
        Spacer()
        Text("No printers yet.").foregroundStyle(.secondary).frame(maxWidth: .infinity)
        Spacer()
      } else {
        List(model.printers) { setup in
          HStack {
            VStack(alignment: .leading) {
              Text(setup.queue).font(.headline)
              Text(setup.printer).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Print Test Page") { model.testPage(setup) }
            Button("Remove") { Task { await model.remove(setup) } }
          }
          .padding(.vertical, 2)
        }
        .listStyle(.inset(alternatesRowBackgrounds: true))
      }

      HStack {
        Button("Add Printer…") { adding = true }.keyboardShortcut("n")
        Button("Show Log") { NSWorkspace.shared.open(Config.log) }
          .disabled(!FileManager.default.fileExists(atPath: Config.log.path))
        Spacer()
        if model.busy { ProgressView().controlSize(.small) }
      }
    }
    .padding(20)
    .disabled(model.busy)
    .sheet(isPresented: $adding) { AddPrinterView(model: model) }
    .alert("Something went wrong", isPresented: Binding(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })) {
      Button("OK") { model.problem = nil }
    } message: {
      Text(model.problem ?? "")
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.refresh() }
  }
}

/// Adding a printer: find it, see how it would be written to, choose its driver.
struct AddPrinterView: View {
  @ObservedObject var model: Model
  @Environment(\.dismiss) private var dismiss

  @State private var found: [(name: String, rssi: Int, isPrinter: Bool)] = []  // strongest signal first
  @State private var showAll = false
  @State private var scanner = BLEScanner()
  @State private var scanProblem: String?
  @State private var printer: String?
  @State private var plan: Result<WritePlan, Error>?
  @State private var queues: [Queue] = []
  @State private var existing: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Add a Bluetooth printer").font(.title3.bold())

      section("1. Printer", "Turn it on, and close its maker’s app: a printer only shows while nothing else is connected to it.") {
        List(found.filter { showAll || $0.isPrinter }, id: \.name, selection: $printer) { Text($0.name) }
        .frame(height: 110)
        Toggle("Show all Bluetooth devices", isOn: $showAll)
          .font(.caption)
        if let scanProblem { Text(scanProblem).foregroundStyle(.red) }
      }

      section("2. Connection", nil) {
        switch plan {
        case nil: Text(printer == nil ? "Choose a printer." : "Connecting…").foregroundStyle(.secondary)
        case .success(let p)?: Text("Writes to \(p.summary).")
        case .failure(let e)?: Text(e.localizedDescription).foregroundStyle(.red)
        }
      }

      section("3. Driver", "Its Mac driver, copied with its settings from the printer as already set up on this Mac (e.g. over USB). Not listed? Set it up first in System Settings → Printers & Scanners.") {
        List(queues.filter { !$0.isBridge }, id: \.name, selection: $existing) { Text($0.description) }
          .frame(height: 90)
      }

      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Add Printer") {
          guard let printer, let existing else { return }
          Task {
            if await model.add(printer: printer, copying: existing, options: "") { dismiss() }
          }
        }
        .keyboardShortcut(.defaultAction)
        .disabled(!canAdd)
      }
    }
    .padding(20)
    .frame(width: 520)
    .disabled(model.busy)
    .onAppear(perform: start)
    .onDisappear { scanner.stop() }
    .onChange(of: printer) { name in probe(name) }
  }

  private var canAdd: Bool {
    if printer != nil, existing != nil, case .success? = plan { return true }
    return false
  }

  private func start() {
    scanner.onFound = { name, rssi, isPrinter in
      guard !found.contains(where: { $0.name == name }) else { return }
      found.append((name, rssi, isPrinter))
      found.sort { $0.rssi > $1.rssi }
    }
    scanner.onProblem = { scanProblem = $0 }
    scanner.start()
    Task.detached {
      let q = System.queues()
      await MainActor.run { queues = q }
    }
  }

  private func probe(_ name: String?) {
    plan = nil
    guard let name else { return }
    scanner.stop()  // one connection at a time; the list stays
    BLEJob(target: Target(name: name)) { result in
      if printer == name { plan = result }
      scanner.start()
    }
  }

  @ViewBuilder
  private func section<Content: View>(_ title: String, _ hint: String?, @ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(title).font(.headline)
      if let hint { Text(hint).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
      content()
    }
  }
}
