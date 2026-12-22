# Koma development guide

## Build and signing

- Koma uses SwiftUI and targets iOS 18.0+.
- The app bundle ID is `net.danielz.Koma`. The Live Activity bundle ID is `net.danielz.Koma.KomaLiveActivity`.
- Open `Koma.xcodeproj` in Xcode (iOS 18+ deployment target). Xcode will automatically resolve the `FujiKit` Swift Package dependency.
- Sign the app with both `Hotspot Configuration` and `Access Wi-Fi Information`. The latter lets FujiKit [check the current network](https://developer.apple.com/documentation/networkextension/nehotspotnetwork/fetchcurrent%28completionhandler%3A%29) when iOS provides it.

## Wireless ownership

Koma keeps the single CoreBluetooth central inherited from Koko. Creating a second `FujiBluetoothLink` would give discovery, restoration and reconnect two independent owners. Koma instead runs FujiKit’s protocol flows on the existing peripheral.

| Owner | Responsibility |
| --- | --- |
| `GeotagCameraService` | Scan, select, restore and reconnect the paired peripheral. Persist a new selection only after registration and invalidate its bridge at disconnect. |
| `KomaGATTBridge` | One connection's characteristic table, ATT requests, deadlines and notification queues. Discard late replies to cancelled requests. |
| `RegisteredCamera` | Run `FujiBLEFlows.register` and expose mutually exclusive `FujiWifiWake` and settings backup through `ReadOnlyGATT`. Registration can succeed without GPS support. |
| `FujifilmDriver` | Koko’s geotag requests and fresh fixes. Use `FujiBLE.encodeLocation`, coalesce pending updates and report success only after acknowledgement. |
| `CameraWifiSession` | Own one optional hotspot join and a `FujiWifiCamera`. FujiKit handles hidden/open networks, read-only PTP/IP, retries and download resumption. |
| `PhotoTransferService` | Serialize gallery changes and thumbnail/import work. Finish the previous session’s close and leave before another join. An empty manual SSID uses the existing network without joining or leaving. |

The client name is frozen at BLE registration and reused for PTP/IP. Profile selection uses the discovered characteristics. Firmware version numbers vary by model. The original Koko [plan](PLAN.md) describes the pre-integration app.

### Wireless validation

Run the Koma scheme’s tests on an iOS simulator. [WirelessTests](KomaTests/WirelessTests.swift) uses FujiKit’s simulated BLE body and a loopback PTP/IP server, with hotspot operations injected. It does not change the phone’s Wi-Fi network.

On a physical iPhone, check these paths separately.

- Pair from the camera’s registration screen. Confirm the code on a Secure body, then power-cycle it while the phone is locked. Confirm reconnection, an acknowledged fix and GPS metadata on a new photograph.
- Start a gallery from the paired camera, approve the hotspot and camera prompts, browse thumbnails and download a JPEG. Stop during join and immediately retry the same SSID. End the gallery and verify normal network access returns.
- Run a settings backup on the same registration. Pause, forget or switch cameras while waiting for a reply. Check that the old camera cannot update the new session.
- For a Basic body, verify pairing with the advertised key and test an open hotspot. For manual access, first join the camera in Settings and leave the SSID field empty.

## FujiKit integration

Xcode resolves [FujiKit](https://github.com/maam00/fujikit) through Swift Package Manager.

- **BLE & Wi-Fi Orchestration**: `FujiWifiWake` (waking the camera's Wi-Fi AP over Koma's existing BLE link via `KomaGATTBridge`) and `FujiBLEFlows` (BLE camera settings backup).
- **Transfer & EXIF**: `ReadOnlyPTP` (Wi-Fi PTP/IP browsing and download), `ImageCaptureFileSource` (USB-C card reader import), `ImportLibrary` (deduplication), and `ExifReader` / `ShotLook` (Fujifilm MakerNote EXIF & Film Simulation decoding).
- **Studio & RAW Processing**: `CameraLink` & `LiveControl` (USB-C C1–C7 / live C0 recipe management with read-back verification, plus `MockCameraLink`), `FujiRawConverter` (in-camera X-Processor `.RAF` conversion), `LookCounts` (film simulation analytics), and `FujiSettingsFile` (`.dat` backup inspection).
