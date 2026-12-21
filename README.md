# Koma

**A minimalist, Fujifilm-only iOS companion app — real-time BLE GPS geotagging, Wi-Fi & USB-C photo transfer, film simulation analytics, custom C1–C7 recipes, in-camera RAW conversion, and BLE settings backups.**

- **Bundle ID**: `net.danielz.Koma` (`net.danielz.Koma.KomaLiveActivity`)
- **Platform**: iOS 18.0+ · SwiftUI · Powered by [maam00/fujikit](https://github.com/maam00/fujikit)

## Capabilities

1. **Camera (Live BLE Geotag + Live Activity)**
   - Persistent background CoreBluetooth connection (Secure 1.30+ bonded & legacy Basic token).
   - Feeds WGS-84 coordinates directly into camera EXIF at shutter time + Lock Screen / Dynamic Island Live Activity.
2. **Transfer (Single-BLE Wi-Fi Wake + Multi-Route Import)**
   - **Wi-Fi**: Wakes the camera's access point over Koma's *existing* BLE link (`KomaGATTBridge` → `FujiWifiWake`), joins hidden/open AP via `HotspotWifiJoiner` (`NEHotspotConfiguration`), and browses/downloads JPEGs & videos over `ReadOnlyPTP`.
   - **USB-C**: Connects via `ImageCaptureFileSource` (`USB CARD READER`) for full `.RAF` RAW + JPEG + video transfer.
   - **SD Card / Folder & Apple Photos**: Imports & deduplicates with `ImportLibrary`, displaying decoded Fujifilm EXIF & Film Simulation badges (`ExifReader` + `ShotLook`).
3. **Studio (Full FujiKit Creative Suite)**
   - **Recipes (C1–C7 & Live C0)**: Read/backup/write custom film simulation slots over USB-C with read-back verification (`CameraLink`) and try looks live (`LiveControl`), plus `MockCameraLink` preview mode.
   - **In-Camera RAW Conversion**: Upload `.RAF` files over USB-C to render authentic JPEGs on the camera's X-Processor (`FujiRawConverter`).
   - **Look Analytics**: Frame counts per film simulation and shooting day (`LookCounts`).
   - **BLE Settings Backup & `.dat` Inspector**: Downloads `FUJIFILMX-BACKUP` over Koma's live BLE link (`FujiBLEFlows.backupSettings`) and probes header, checksums, and C1–C7 slot names/looks (`FujiSettingsFile`).

## Building

- Open `Koma.xcodeproj` in Xcode (iOS 18+ deployment target) and select your Apple Developer Team for signing (required for `Hotspot Configuration` entitlement on device).
