import CoreBluetooth
import Foundation
import FujiKit

/// CoreBluetooth callbacks carry a characteristic but no request ID.
/// A cancelled ATT operation retains its slot until its reply or a link reset.
/// A notification wait, in contrast, never submitted an ATT operation.
@MainActor
final class GATTRequests {
    enum Key: Hashable {
        case read(String), write(String), subscribe(String), value(String)
    }

    private struct Pending {
        let id: UUID
        var reply: CheckedContinuation<Data, Error>?
        let deadline: Task<Void, Never>
    }

    private var requests: [Key: Pending] = [:]
    private var closed = false
    var onTimeout: ((Key) -> Void)?

    func perform(_ key: Key, timeout: Duration, send: () -> Void = {}) async throws -> Data {
        try Task.checkCancellation()
        guard !closed else { throw FujiBLEError.disconnected("session ended") }
        guard requests[key] == nil else { throw FujiBLEError.busy }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { reply in
                let deadline = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: timeout) } catch { return }
                    guard let self, self.requests[key]?.id == id else { return }
                    self.finish(key, .failure(FujiBLEError.timeout("waiting for \(key)")))
                    if case .value = key { return }
                    self.onTimeout?(key)
                }
                requests[key] = Pending(id: id, reply: reply, deadline: deadline)
                send()
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.requests[key]?.id == id else { return }
                if case .value = key {
                    self.finish(key, .failure(CancellationError()))
                } else {
                    self.requests[key]?.reply?.resume(throwing: CancellationError())
                    self.requests[key]?.reply = nil
                }
            }
        }
    }

    @discardableResult
    func finish(_ key: Key, _ result: Result<Data, Error>) -> Bool {
        guard let pending = requests.removeValue(forKey: key) else { return false }
        pending.deadline.cancel()
        pending.reply?.resume(with: result)
        return true
    }

    func invalidate(_ reason: String) {
        closed = true
        for key in requests.keys {
            finish(key, .failure(FujiBLEError.disconnected(reason)))
        }
    }
}

/// Per-connection adapter. The central routes only callbacks for the current
/// peripheral. Characteristic object identity also rejects stale discoveries.
@MainActor
final class KomaGATTBridge: GATTClient {
    private var peripheral: CBPeripheral?
    private var table: [String: CBCharacteristic]
    private let requests = GATTRequests()
    private var buffered: [String: [Data]] = [:]

    init(peripheral: CBPeripheral, table: [String: CBCharacteristic], onTimeout: @escaping (GATTRequests.Key) -> Void) {
        self.peripheral = peripheral
        self.table = table
        requests.onTimeout = onTimeout
    }

    func invalidate(_ reason: String) {
        peripheral = nil
        table.removeAll()
        requests.invalidate(reason)
        buffered.removeAll()
    }

    var isLinkUp: Bool { peripheral?.state == .connected }
    var maximumWriteLength: Int? { peripheral?.maximumWriteValueLength(for: .withResponse) }

    func has(_ characteristic: String) async -> Bool {
        isLinkUp && table[FujiBLE.normalize(characteristic)] != nil
    }

    private func resolve(_ key: String) throws -> (CBPeripheral, CBCharacteristic) {
        guard let peripheral, isLinkUp else { throw FujiBLEError.disconnected("no active link") }
        guard let characteristic = table[key] else { throw FujiBLEError.missingCharacteristic(key) }
        return (peripheral, characteristic)
    }

    func read(_ characteristic: String) async throws -> Data {
        let key = FujiBLE.normalize(characteristic)
        let (p, c) = try resolve(key)
        guard c.properties.contains(.read) else { throw FujiBLEError.unsupported("Cannot read \(key)") }
        return try await requests.perform(.read(key), timeout: .seconds(30)) { p.readValue(for: c) }
    }

    func write(_ characteristic: String, _ value: Data) async throws {
        let key = FujiBLE.normalize(characteristic)
        let (p, c) = try resolve(key)
        guard c.properties.contains(.write) else { throw FujiBLEError.unsupported("Cannot write \(key)") }
        guard value.count <= p.maximumWriteValueLength(for: .withResponse) else {
            throw FujiBLEError.transfer("Write exceeds the negotiated Bluetooth payload size.")
        }
        _ = try await requests.perform(.write(key), timeout: .seconds(10)) {
            p.writeValue(value, for: c, type: .withResponse)
        }
    }

    func subscribe(_ characteristic: String) async -> Bool {
        let key = FujiBLE.normalize(characteristic)
        guard let (p, c) = try? resolve(key),
              c.properties.contains(.notify) || c.properties.contains(.indicate) else { return false }
        if c.isNotifying { return true }
        let result = try? await requests.perform(.subscribe(key), timeout: .seconds(10)) {
            p.setNotifyValue(true, for: c)
        }
        return result != nil && c.isNotifying
    }

    func nextValue(_ characteristic: String, timeout: Duration) async -> Data? {
        guard isLinkUp, !Task.isCancelled else { return nil }
        let key = FujiBLE.normalize(characteristic)
        if buffered[key]?.isEmpty == false { return buffered[key]?.removeFirst() }
        return try? await requests.perform(.value(key), timeout: timeout)
    }

    func drain(_ characteristic: String) async -> [Data] {
        buffered.removeValue(forKey: FujiBLE.normalize(characteristic)) ?? []
    }

    /// Return only unsolicited updates to the geotag/battery observer. Never
    /// cache identity reads, GPS requests or arbitrary subscription traffic.
    func didUpdate(_ c: CBCharacteristic, error: Error?) -> (String, Data)? {
        let key = FujiBLE.normalize(c.uuid.uuidString)
        guard table[key] === c else { return nil }
        let data = c.value ?? Data()
        let result: Result<Data, Error> = error.map { .failure($0) } ?? .success(data)
        if requests.finish(.read(key), result) || requests.finish(.value(key), result) { return nil }
        guard error == nil else { return nil }
        switch key {
        case FujiBLE.apState, FujiBLE.fileTransactionState, FujiBLE.backupState:
            if buffered[key]?.count == 128 { buffered[key]?.removeFirst() }
            buffered[key, default: []].append(data)
            return nil
        default:
            return (key, data)
        }
    }

    func didWrite(_ c: CBCharacteristic, error: Error?) {
        let key = FujiBLE.normalize(c.uuid.uuidString)
        guard table[key] === c else { return }
        requests.finish(.write(key), error.map { .failure($0) } ?? .success(Data()))
    }

    func didSubscribe(_ c: CBCharacteristic, error: Error?) {
        let key = FujiBLE.normalize(c.uuid.uuidString)
        guard table[key] === c else { return }
        requests.finish(.subscribe(key), error.map { .failure($0) } ?? .success(Data()))
    }
}
