// Bluetooth LE printing, shared by the app and the bridge: finding printers, and sending a job to one.

import CoreBluetooth
import Foundation

struct BLEError: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

/// Service and write characteristic pairs of common Bluetooth LE printer modules, tried in this order when the
/// address names none; after them, the printer's first writable characteristic.
let knownPairs: [(service: CBUUID, characteristic: CBUUID)] = [
  ("FF00", "FF02"),
  ("18F0", "2AF1"),
  ("49535343-FE7D-4AE5-8FA9-9FAFD205E455", "49535343-8841-43F4-A8D4-ECBE34729BB3"),
  ("E7810A71-73AE-499D-8C15-FAA9AEF0C3F2", "BEF8D6C9-9C21-4C9E-B632-BD58C1009F9F"),
].map { (CBUUID(string: $0.0), CBUUID(string: $0.1)) }

/// Services that printer modules advertise: a device advertising one is very likely a printer. (Printers that
/// advertise none of these still work; they're just not recognised as printers before connecting.)
let printerServices: Set<CBUUID> = Set(knownPairs.map(\.service))

/// A printer's address: ble://<advertised name>[?service=…&characteristic=…&chunk=…&timeout=…].
struct Target {
  let name: String
  var service: CBUUID?
  var characteristic: CBUUID?
  var chunk = 100
  var timeout: TimeInterval = 20

  init(name: String) { self.name = name }

  init(uri: String) throws {
    guard let url = URLComponents(string: uri), url.scheme == "ble", let host = url.host, !host.isEmpty else {
      throw BLEError("The printer address \(uri) isn’t ble://<printer name>.")
    }
    let q = Dictionary((url.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 })
    name = host.removingPercentEncoding ?? host
    service = q["service"].map { CBUUID(string: $0) }
    characteristic = q["characteristic"].map { CBUUID(string: $0) }
    chunk = q["chunk"].flatMap { Int($0) } ?? chunk
    timeout = q["timeout"].flatMap { TimeInterval($0) } ?? timeout
  }
}

/// How a job is (or would be) written: the characteristic chosen, and the others that could be.
struct WritePlan {
  let service: CBUUID
  let characteristic: CBUUID
  let acknowledged: Bool
  let chunk: Int
  let writable: [(service: CBUUID, characteristic: CBUUID, acknowledged: Bool)]

  var summary: String {
    "service \(service.uuidString), characteristic \(characteristic.uuidString), \(acknowledged ? "acknowledged" : "unacknowledged") writes of \(chunk) bytes"
  }
}

/// One job: finds the printer by name, connects, chooses the characteristic, writes the data in chunks, and
/// disconnects; then calls completion (on the main queue) with the plan it used. With no data, it only plans
/// (a probe). Holds itself until done.
final class BLEJob: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
  private static var running = Set<BLEJob>()

  let target: Target
  let data: Data
  let log: (String) -> Void
  private let completion: (Result<WritePlan, Error>) -> Void
  private var central: CBCentralManager!
  private var peripheral: CBPeripheral?
  private var plan: WritePlan?
  private var writer: CBCharacteristic?
  private var pendingServices = 0
  private var offset = 0
  private var result: Result<WritePlan, Error>?
  private var finishing = false

  @discardableResult
  init(target: Target, data: Data = Data(), log: @escaping (String) -> Void = { _ in }, completion: @escaping (Result<WritePlan, Error>) -> Void) {
    self.target = target
    self.data = data
    self.log = log
    self.completion = completion
    super.init()
    Self.running.insert(self)
    central = CBCentralManager(delegate: self, queue: .main)
    DispatchQueue.main.asyncAfter(deadline: .now() + target.timeout) { [weak self] in
      guard let self, self.writer == nil, self.result == nil else { return }
      self.end(.failure(BLEError("\(target.name) wasn’t found or didn’t connect in \(Int(target.timeout)) s. Is it on, in range, and not connected to another app?")))
    }
  }

  /// Records the outcome and disconnects; completion follows the disconnect (or comes now, if not connected).
  private func end(_ outcome: Result<WritePlan, Error>) {
    guard result == nil else { return }
    result = outcome
    central.stopScan()
    if let peripheral, peripheral.state != .disconnected {
      central.cancelPeripheralConnection(peripheral)
    } else {
      complete()
    }
  }

  private func complete() {
    guard let result else { return }
    Self.running.remove(self)
    completion(result)
  }

  func centralManagerDidUpdateState(_ c: CBCentralManager) {
    switch c.state {
    case .poweredOn:
      log("Looking for \(target.name)…")
      c.scanForPeripherals(withServices: nil)  // by name: printers often don't advertise the service they print on
    case .unauthorized: end(.failure(BLEError("Not allowed to use Bluetooth (System Settings → Privacy & Security → Bluetooth).")))
    case .poweredOff: end(.failure(BLEError("Bluetooth is off.")))
    case .unsupported: end(.failure(BLEError("This Mac has no Bluetooth LE.")))
    default: break
    }
  }

  func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData ad: [String: Any], rssi: NSNumber) {
    guard peripheral == nil, advertisedName(p, ad) == target.name else { return }
    c.stopScan()
    peripheral = p  // held, or CoreBluetooth drops the connection
    p.delegate = self
    log("Connecting to \(target.name)…")
    c.connect(p)
  }

  func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
    end(.failure(BLEError("Couldn’t connect to \(target.name): \(error?.localizedDescription ?? "no reason given").")))
  }

  func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
    if result == nil { result = .failure(BLEError("\(target.name) disconnected after \(offset) of \(data.count) bytes.")) }
    complete()
  }

  // Connected → its services (the one named, or all) → their characteristics → choose.
  func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
    p.discoverServices(target.service.map { [$0] })
  }

  func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
    let services = p.services ?? []
    guard !services.isEmpty else {
      return end(.failure(BLEError("\(target.name) has no \(target.service.map { "service \($0.uuidString)" } ?? "services").")))
    }
    pendingServices = services.count
    for s in services { p.discoverCharacteristics(target.characteristic.map { [$0] }, for: s) }
  }

  func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
    pendingServices -= 1
    if pendingServices == 0 { choose(p) }
  }

  /// The characteristic named in the address, else the first known printer pair the printer has, else its first
  /// writable characteristic.
  private func choose(_ p: CBPeripheral) {
    let writable = (p.services ?? []).flatMap { s in
      (s.characteristics ?? []).filter { !$0.properties.isDisjoint(with: [.write, .writeWithoutResponse]) }
    }
    let pick = target.characteristic.flatMap { wanted in writable.first { $0.uuid == wanted } }
      ?? (target.characteristic == nil
        ? knownPairs.lazy.compactMap { k in writable.first { $0.service?.uuid == k.service && $0.uuid == k.characteristic } }.first ?? writable.first
        : nil)
    guard let ch = pick, let service = ch.service else {
      return end(.failure(BLEError("\(target.name) has no writable characteristic\(target.characteristic.map { " \($0.uuidString)" } ?? "").")))
    }
    let acknowledged = ch.properties.contains(.write)
    let plan = WritePlan(
      service: service.uuid, characteristic: ch.uuid, acknowledged: acknowledged,
      chunk: min(target.chunk, p.maximumWriteValueLength(for: acknowledged ? .withResponse : .withoutResponse)),
      writable: writable.compactMap { c in c.service.map { ($0.uuid, c.uuid, c.properties.contains(.write)) } })
    self.plan = plan
    if data.isEmpty { return end(.success(plan)) }
    writer = ch
    log("Sending \(data.count) bytes (\(plan.summary))…")
    writeNext()
  }

  /// One chunk at a time: the next goes when the printer acknowledges this one (acknowledged writes), or when
  /// CoreBluetooth can take another (unacknowledged).
  private func writeNext() {
    guard let p = peripheral, let ch = writer, let plan, !finishing, result == nil else { return }
    while offset < data.count {
      if !plan.acknowledged && !p.canSendWriteWithoutResponse { return }  // resumed by peripheralIsReady
      let next = min(offset + plan.chunk, data.count)
      p.writeValue(data.subdata(in: offset..<next), for: ch, type: plan.acknowledged ? .withResponse : .withoutResponse)
      offset = next
      if plan.acknowledged { return }  // resumed by didWriteValueFor
    }
    // All written (and acknowledged, if acknowledged). Unacknowledged writes may still be queued in CoreBluetooth:
    // give them a moment before disconnecting.
    finishing = true
    DispatchQueue.main.asyncAfter(deadline: .now() + (plan.acknowledged ? 0 : 1)) { self.end(.success(plan)) }
  }

  func peripheral(_ p: CBPeripheral, didWriteValueFor ch: CBCharacteristic, error: Error?) {
    if let error { return end(.failure(BLEError("Writing to \(target.name) failed: \(error.localizedDescription)"))) }
    writeNext()
  }

  func peripheralIsReady(toSendWriteWithoutResponse p: CBPeripheral) {
    writeNext()
  }
}

/// Lists the named Bluetooth LE devices in range, each once, with its signal strength and whether it advertises a
/// printer service, until stopped.
final class BLEScanner: NSObject, CBCentralManagerDelegate {
  private var central: CBCentralManager?
  private var seen = Set<String>()
  var onFound: (_ name: String, _ rssi: Int, _ isPrinter: Bool) -> Void = { _, _, _ in }
  var onProblem: (String) -> Void = { _ in }

  func start() {
    seen.removeAll()
    central = CBCentralManager(delegate: self, queue: .main)
  }

  func stop() {
    central?.stopScan()
    central = nil
  }

  func centralManagerDidUpdateState(_ c: CBCentralManager) {
    switch c.state {
    case .poweredOn: c.scanForPeripherals(withServices: nil)
    case .unauthorized: onProblem("Not allowed to use Bluetooth: allow it in System Settings → Privacy & Security → Bluetooth.")
    case .poweredOff: onProblem("Bluetooth is off.")
    case .unsupported: onProblem("This Mac has no Bluetooth LE.")
    default: break
    }
  }

  func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData ad: [String: Any], rssi: NSNumber) {
    guard let name = advertisedName(p, ad), !name.isEmpty, !seen.contains(name) else { return }
    seen.insert(name)
    let services = Set((ad[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? [])
    onFound(name, rssi.intValue, !services.isDisjoint(with: printerServices))
  }
}

private func advertisedName(_ p: CBPeripheral, _ ad: [String: Any]) -> String? {
  (ad[CBAdvertisementDataLocalNameKey] as? String) ?? p.name
}
