<div align="center">

# Koko

**Write your phone's GPS into every photo's EXIF — the instant you press the shutter.**

Koko keeps a persistent BLE link to your camera and feeds it your live
coordinates — the same mechanism the official apps use, but **pair once and it
auto-connects every time, with zero taps.**

</div>

---

## What is this

Most mirrorless cameras have no GPS chip. To geotag photos, they rely on a phone
feeding coordinates over Bluetooth. The official apps (FUJIFILM XApp, Sony
Creators' App, Canon Camera Connect) can all do this — but usually you have to
open the app and connect by hand every time.

Koko does the same thing, but aims to be **completely invisible**:

1. The phone keeps a BLE connection to the camera (persistent after pairing).
2. When the camera needs coordinates, Koko packs up your current location and
   writes it to the camera.
3. The camera **bakes the coordinates into the RAF / JPEG GPS EXIF at shutter time.**

The coordinates are written by the camera itself, so the originals on the SD card
already carry GPS — no post-processing, and no need to import photos to your phone.

## Features

- 🛰️ **GPS at capture time** — coordinates land directly in the camera's original
  files. What you shoot is what you get.
- 🔌 **Zero-tap auto-connect** — pair once, reconnect automatically on every launch.
- 🌙 **Keeps running in the background** — via CoreBluetooth state restoration and
  background location, it keeps feeding coordinates while locked or backgrounded.
- 📍 **Live Activity** — a Lock Screen card shows connection state, current
  location, and sync count in real time.
- 🎞️ **Multi-brand** — Fujifilm, Sony, and Canon (see below).

## Supported cameras

Building on the open-source [furble](https://github.com/gkoh/furble) project's
reverse engineering of each vendor's BLE protocol, Koko supports every brand with
BLE geotag capability (Nikon is excluded — it has no BLE location-feed support):

| Brand | Representative models | How coordinates are fed |
|---|---|---|
| **Fujifilm** X & GFX | X-S20 / X-T5 / X100V / GFX100 II … | Camera requests, app answers (Secure & Basic handshakes) |
| **Sony** Alpha & ZV | ZV-1F / α7 IV / α6700 … | Streamed on a timer once "Location Info. Link" is enabled |
| **Canon** EOS & PowerShot | EOS R6 II / EOS RP / EOS M6 … | Confirm pairing on the body → shoot mode → push |

> Other models in the same family that support smartphone location linking should
> also work. See **Settings → Supported Cameras** in the app for the full list.

> [!NOTE]
> The Fujifilm path is validated. The Sony and Canon drivers are translated from
> furble's protocol and still need on-device validation — bonding triggers and
> write types may need tweaks on iOS. When using them, remember:
> **Canon requires confirming the pairing prompt on the camera body**, and
> **Sony requires enabling "Location Info. Link" on the camera.**

## Usage

1. Turn on the camera's Bluetooth and put it in pairing / registration mode.
2. Open Koko, tap **Pair a Camera**, and select your camera.
3. Complete pairing per the brand's flow (Canon: confirm on the body;
   Sony: enable Location Info. Link).
4. Done. From then on, whenever the camera powers on and Koko is open, it
   reconnects and feeds coordinates automatically.

> Grant **Always** location permission and Bluetooth access on first run so
> background feeding works.

## How it works

```
 ┌─────────┐        BLE          ┌──────────┐   shutter   ┌──────────┐
 │  iPhone │ ──coordinate packet▶│  Camera   │ ──────────▶ │ RAF/JPEG │
 │  (Koko) │ ◀──"give me coords"─│  (GATT)   │  write EXIF │ with GPS │
 └─────────┘                     └──────────┘             └──────────┘
```

Brand differences live behind `CameraDriver`. `GeotagCameraService` owns the
single CoreBluetooth central plus the connect / reconnect state machine, and
routes BLE callbacks to the active brand driver.

See [`PLAN.md`](PLAN.md) for the full protocol and architecture notes.

## Project layout

```
Koko/
├─ Models/        Brands, per-vendor protocol UUIDs & packet encoders, paired-camera model
├─ Services/
│  ├─ GeotagCameraService.swift   CBCentralManager: scan/pair/reconnect/state machine
│  ├─ CameraScanner.swift         Advertisement parsing → DiscoveredCamera (multi-brand)
│  ├─ CameraDriver.swift          Driver protocol + DriverHost + factory + base class
│  ├─ Drivers/                    Per-brand handshakes & coordinate delivery
│  └─ LocationService.swift       CoreLocation (Always + background)
├─ State/         AppModel: orchestrates BLE + location + Live Activity
├─ Activity/      Live Activity data & controller
└─ UI/            SwiftUI screens (incl. SupportedDevicesView)
KokoLiveActivity/  Live Activity Widget Extension
```

## Building

- Xcode (iOS 26 SDK), deployment target iOS 26.4+.
- Open `Koko.xcodeproj`, pick the `Koko` scheme, and run on a real device
  (BLE and location can't be tested in the Simulator).

> The Live Activity needs a Widget Extension target; setup steps are in
> `PLAN.md` (section 5).

## The name

**Koko** comes from the Japanese word **ここ (koko)**, meaning *"here."* That's
exactly what the app stamps onto every frame — *you were here* — written into the
photo at the moment you press the shutter. Short, soft, and it fits a tool that
quietly answers one question: where was this taken?

## Acknowledgements

- The camera BLE geotag protocols are based on the reverse engineering in
  [**furble**](https://github.com/gkoh/furble). Many thanks.

## Disclaimer

Koko is not affiliated with Fujifilm, Sony, or Canon. The camera protocols come
from community reverse engineering and are provided for personal study and use
only — use at your own risk.
