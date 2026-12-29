import Foundation
import FujiKit
import Testing

/// Test-only counter over a concrete simulator. No USB discovery or RAF upload.
private actor CountedSlotRehearsal: PTPTransport {
    private let simulated = RehearsalSlotCamera()
    private(set) var opens = 0
    private(set) var closes = 0

    func open(timeout: Duration) async throws {
        try await simulated.open(timeout: timeout)
        opens += 1
    }

    func close() async {
        await simulated.close()
        closes += 1
    }

    func transact(_ operation: UInt16, params: [UInt32], dataOut: Data?,
                  timeout: Duration?) async throws -> PTPResult {
        try await simulated.transact(operation, params: params, dataOut: dataOut, timeout: timeout)
    }
}

/// Verifies the FujiKit 0.9.1 `SharedCameraSession` ownership contract
/// on a simulated USB transport without invoking Koma's services.
@MainActor
struct FujiKitSharedUSBTests {
    @Test("Recipes and RAW Lab take turns on one simulated USB connection")
    func recipesThenRAWLab() async throws {
        let transport = CountedSlotRehearsal()
        let session = SharedCameraSession(transport: transport, slotTiming: .immediate)
        do {
            let backup = try await session.withSlots { link in
                let slots = try await link.readSlots()
                await link.disconnect()
                return slots
            }
            #expect(backup.slots.map(\.slot).sorted() == Array(1...7))
            #expect(await transport.opens == 1)
            #expect(await transport.closes == 0)

            let info = try await session.withRAW { converter, camera in
                await converter.disconnect()
                return camera
            }
            #expect(info.model == "X100VI")
            #expect(info.usbMode == 6)
            #expect(await transport.opens == 1)
            #expect(await transport.closes == 0)
        } catch {
            await session.close()
            throw error
        }

        await session.close()
        await session.close()
        #expect(await transport.closes == 1)
        await #expect(throws: SharedCameraSessionError.closed) {
            try await session.withRAW { _, info in info.model }
        }
        #expect(await transport.opens == 1)
    }
}
