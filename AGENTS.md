# Koma development guide

## Targets, build and signing

Open `Koma.xcodeproj` in Xcode. Xcode resolves [FujiKit](https://github.com/maam00/fujikit) through Swift Package Manager.

| Target | Bundle ID | Platform | Scope |
| --- | --- | --- | --- |
| `Koma` | `net.danielz.Koma` | iOS / iPadOS 18.0+ | Full app: BLE geotagging, Wi-Fi & USB-C transfer, Studio, iCloud recipe sync. |
| `KomaLiveActivityExtension` | `net.danielz.Koma.KomaLiveActivity` | iOS 18.0+ | Lock Screen and Dynamic Island geotag status. |
| `KomaMac` | `net.danielz.Koma.mac` | macOS 15.0+ | Native macOS companion (Library, Recipes, RAW Lab, Film Stats; no BLE geotagging or Wi-Fi hotspot). |
| `KomaTests` | `net.danielz.KomaTests` | iOS Simulator | Swift Testing unit and simulated-hardware suite (run via the `Koma` scheme). |

`Koma/Models` and `Koma/Services` are shared by `Koma` and `KomaMac`, using `#if os(iOS)` / `#if os(macOS)` to gate iOS-only APIs (BLE, Live Activities, Wi-Fi hotspot, CoreLocation/CoreMotion). `KomaMac/` contains macOS-only UI.

- **iOS signing (`Koma.entitlements`, `KomaInfo.plist`)**: Enable `Hotspot Configuration`, `Access Wi-Fi Information` (lets FujiKit [check the current network](https://developer.apple.com/documentation/networkextension/nehotspotnetwork/fetchcurrent%28completionhandler%3A%29) when iOS provides it), CloudKit container `iCloud.net.danielz.Koma`, push (`aps-environment`), background modes (`bluetooth-central`, `location`, `remote-notification`), and `NSMotionUsageDescription`.
- **macOS signing (`KomaMac/KomaMac.entitlements`)**: App Sandbox with USB (`com.apple.security.device.usb`), user-selected files, Pictures, Photos library, network client, and CloudKit container `iCloud.net.danielz.Koma`.

## Wireless and geotagging ownership

Koma keeps the single CoreBluetooth central inherited from Koko. Creating a second `FujiBluetoothLink` would give discovery, restoration and reconnect two independent owners. Koma instead runs FujiKit’s protocol flows on the existing peripheral.

| Owner | Responsibility |
| --- | --- |
| `GeotagCameraService` | Scan, select, restore and reconnect the paired peripheral. Persist a new selection only after registration and invalidate its bridge at disconnect. |
| `KomaGATTBridge` | One connection’s characteristic table, ATT requests, deadlines and notification queues. Discard late replies to cancelled requests. |
| `RegisteredCamera` | Run `FujiBLEFlows.register` and expose mutually exclusive `FujiWifiWake` and settings backup through `ReadOnlyGATT`. Registration can succeed without GPS support. |
| `FujifilmDriver` | Koko’s geotag requests and fresh fixes. Use `FujiBLE.encodeLocation`, coalesce pending updates and report success only after acknowledgement. |
| `LocationService` & `GeotagFixSchedule` | One-shot background GPS with cache reuse, `CMMotionActivityManager`-driven stationary intervals, `Always` vs. `WhenInUse` (`CLBackgroundActivitySession`) lifecycle, and Live-Activity-gated background reverse geocoding. |
| `CameraWifiSession` | Own one optional hotspot join and a `FujiWifiCamera`. FujiKit handles hidden/open networks, read-only PTP/IP, retries and download resumption. |
| `PhotoTransferService` | Serialize gallery changes and thumbnail/import work. Finish the previous session’s close and leave before another join. An empty manual SSID uses the existing network without joining or leaving. |

The client name is frozen at BLE registration and reused for PTP/IP. Profile selection uses the discovered characteristics. Firmware version numbers vary by model.

## USB-C ownership

Koma wraps `ImageCaptureCore` in `KomaUSBTransport.swift` instead of using FujiKit’s default ImageCapture wrappers directly:

- `KomaImageCaptureTransport` (`PTPTransport`) and `KomaUSBPhotoSource` (`PhotoSource`) run `ICPrefManager` authorization checks off `@MainActor` (avoiding main-thread semaphore deadlocks), defer iOS authorization prompts until a camera attaches, match Fujifilm bodies by USB Vendor ID `0x04CB` with strict model-name fallback when iOS reports `vendorID == 0`, execute PTP commands on a dedicated queue with Swift `Task` cancellation, explicitly stop `ICDeviceBrowser` on close, and report removals via `USBDisconnectNotifying`.
- `CameraStudioService` owns a single FujiKit `SharedCameraSession` (over `KomaImageCaptureTransport`) shared between Recipes (`withSlots`: C1–C7 & live C0) and RAW Lab (`withRAW`: in-camera `.RAF` conversion). Any escaping error or cancellation retires the session so partial PTP state is never reused.
- USB Card Reader (`PhotoTransferService`) and USB RAW CONV. (`CameraStudioService`) are mutually exclusive via `onWillConnectUSB`: connecting either side closes the other’s active USB session first.

## CloudKit recipe sync

- `RecipeSyncStore` is the local source of truth, tracking stable UUIDs, separate recipe vs. note timestamps, cover image hashes/files, and archived `CKRecord` system fields for optimistic-concurrency conflict resolution.
- `RecipeCloudSyncService` drives `CKSyncEngine` against private zone `RecipesZone` (`RecipeEntry` records in `iCloud.net.danielz.Koma`) across iOS, iPadOS and macOS.

## FujiKit integration

Xcode resolves [FujiKit](https://github.com/maam00/fujikit) through Swift Package Manager.

- **BLE & Wi-Fi orchestration**: `FujiWifiWake` (waking the camera’s Wi-Fi AP over Koma’s existing BLE link via `KomaGATTBridge`), `FujiBLEFlows` (BLE registration and settings backup), and `FujiBLE.encodeLocation`.
- **Transfer & EXIF**: `ReadOnlyPTP` (Wi-Fi PTP/IP browsing and download), `ImportLibrary` (deduplication), and `ExifReader` / `ShotLook` (Fujifilm MakerNote EXIF, embedded RAF JPEG, and Film Simulation decoding). USB-C card reader access uses Koma’s `KomaUSBPhotoSource`.
- **Studio & RAW processing**: `SharedCameraSession` (backed by `KomaImageCaptureTransport`), `CameraLink` & `LiveControl` (C1–C7 / live C0 recipe management with read-back verification, plus `MockCameraLink`), `FujiRawConverter` (in-camera X-Processor `.RAF` conversion), `LookCounts` (film simulation analytics), and `FujiSettingsFile` (`.dat` backup inspection).

## UI and copy

- Never write out details that users already know. Keep UI copy minimal—prefer short status labels, figures, and controls over explanatory subtitles, footnotes, or tutorial hints.

## Validation

### Automated tests

Run the `Koma` scheme’s `KomaTests` suite on an iOS simulator. All suites use injected or simulated transports and never alter Wi-Fi, USB hardware, or live CloudKit state:

- **Wireless & reconnect**: [WirelessTests](KomaTests/WirelessTests.swift), [CameraReconnectTests](KomaTests/CameraReconnectTests.swift)
- **Location & motion**: [GPSQualityTests](KomaTests/GPSQualityTests.swift), [GeotagFixScheduleTests](KomaTests/GeotagFixScheduleTests.swift), [ReverseGeocodePolicyTests](KomaTests/ReverseGeocodePolicyTests.swift)
- **USB-C Studio**: [USBSlotTests](KomaTests/USBSlotTests.swift), [FujiKitSharedUSBTests](KomaTests/FujiKitSharedUSBTests.swift)
- **CloudKit sync**: [RecipeSyncTests](KomaTests/RecipeSyncTests.swift)

When editing shared code in `Koma/Models` or `Koma/Services`, also build the `KomaMac` scheme to verify macOS compilation.

### Physical device checks

On physical hardware, verify these paths separately:

- **BLE pairing & geotagging**: Pair from the camera’s registration screen. Confirm the code on a Secure body, then power-cycle it while the phone is locked. Confirm reconnection, an acknowledged fix, and GPS metadata on a new photograph.
- **Wi-Fi transfer**: Start a gallery from the paired camera, approve the hotspot and camera prompts, browse thumbnails, and download a JPEG. Stop during join and immediately retry the same SSID. End the gallery and verify normal network access returns.
- **BLE settings backup**: Run a settings backup on the same registration. Pause, forget or switch cameras while waiting for a reply, and confirm the old camera cannot update the new session.
- **Basic body & manual Wi-Fi**: For a Basic body, verify pairing with the advertised key and test an open hotspot. For manual access, first join the camera in Settings and leave the SSID field empty.
- **USB-C (iPhone/iPad & Mac)**: Test Card Reader import and USB RAW CONV. (C1–C7 read/write, live C0, `.RAF` render), switching between the two modes and unplugging mid-session to confirm clean teardown and reconnect.
- **iCloud recipe sync**: Create, edit (including cover image), favorite and delete a recipe across iOS and macOS, confirming clean convergence without duplicates.
