<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/icon-dark.png" />
  <source media="(prefers-color-scheme: light)" srcset="docs/screenshots/icon-light.png" />
  <img alt="Koma App Icon" src="docs/screenshots/icon-light.png" width="96" />
</picture>

# Koma

**A minimalist native companion app for Fujifilm X & GFX cameras.**

<p>
  <a href="https://github.com/danielzmeow/Koma/tags">
    <img alt="Latest Version" src="https://img.shields.io/github/v/tag/danielzmeow/Koma?style=flat&logo=github&label=Release&color=22A06B" />
  </a>
  <img alt="iOS & iPadOS 18.0+" src="https://img.shields.io/badge/iOS%20%7C%20iPadOS-18.0%2B-1C1C1E?style=flat&logo=apple&logoColor=white" />
  <img alt="macOS 15.0+" src="https://img.shields.io/badge/macOS-15.0%2B-1C1C1E?style=flat&logo=apple&logoColor=white" />
  <img alt="SwiftUI" src="https://img.shields.io/badge/SwiftUI-Swift-F05138?style=flat&logo=swift&logoColor=white" />
  <a href="https://github.com/maam00/fujikit">
    <img alt="Powered by FujiKit" src="https://img.shields.io/badge/FujiKit-0.9.1-22A06B?style=flat" />
  </a>
</p>

<p>
  <a href="https://github.com/danielzmeow/Koma/stargazers">
    <img alt="GitHub Stars" src="https://img.shields.io/github/stars/danielzmeow/Koma?style=flat&logo=github&color=555555" />
  </a>
  <a href="https://github.com/danielzmeow/Koma/commits/main">
    <img alt="Last Commit" src="https://img.shields.io/github/last-commit/danielzmeow/Koma?style=flat&color=555555" />
  </a>
  <a href="https://github.com/danielzmeow/Koma/issues">
    <img alt="Open Issues" src="https://img.shields.io/github/issues/danielzmeow/Koma?style=flat&color=555555" />
  </a>
</p>

<p>
  <a href="#screenshots">Screenshots</a> ·
  <a href="#features">Features</a> ·
  <a href="#platform-support">Platform Support</a> ·
  <a href="#getting-started">Getting Started</a> ·
  <a href="#development">Development</a> ·
  <a href="#acknowledgements">Acknowledgements</a>
</p>

</div>

---

## Screenshots

<div align="center">
<table>
  <tr>
    <td align="center" width="33%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/ios-camera-dark.png" />
        <source media="(prefers-color-scheme: light)" srcset="docs/screenshots/ios-camera-light.png" />
        <img alt="Koma Camera and BLE Geotagging" src="docs/screenshots/ios-camera-light.png" width="250" />
      </picture>
      <br />
      <strong>Camera &amp; Geotagging</strong>
      <br />
      <sub>Live BLE status, WGS-84 fix &amp; map</sub>
    </td>
    <td align="center" width="33%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/ios-transfer-dark.png" />
        <source media="(prefers-color-scheme: light)" srcset="docs/screenshots/ios-transfer-light.png" />
        <img alt="Koma Photo Transfer and Library" src="docs/screenshots/ios-transfer-light.png" width="250" />
      </picture>
      <br />
      <strong>Transfer &amp; Library</strong>
      <br />
      <sub>Wi-Fi / USB-C import &amp; emulsion tags</sub>
    </td>
    <td align="center" width="33%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/ios-studio-dark.png" />
        <source media="(prefers-color-scheme: light)" srcset="docs/screenshots/ios-studio-light.png" />
        <img alt="Koma Studio Workspace" src="docs/screenshots/ios-studio-light.png" width="250" />
      </picture>
      <br />
      <strong>Studio</strong>
      <br />
      <sub>C1–C7 slots, RAW Lab &amp; Film Stats</sub>
    </td>
  </tr>
</table>
<sub>Screenshots automatically follow GitHub’s light and dark themes (captured in Koma’s built-in Demo Mode).</sub>
</div>

## Features

- **Camera & Geotagging** — Geotag photos in-camera over Bluetooth with acknowledged GPS updates, motion-aware stationary intervals for lower battery draw, and Lock Screen / Dynamic Island Live Activities.
- **Transfer & Library** — Wake the camera’s Wi-Fi hotspot over BLE to browse and download JPEGs and videos via PTP/IP, or connect over USB-C Card Reader mode for `.RAF`, JPEG, and video imports. Archive from SD cards, folders, or Apple Photos with deduplication and Fujifilm MakerNote EXIF / Film Simulation labels.
- **Studio & Recipes** — Back up, edit, and write C1–C7 custom recipes and preview live C0 looks over USB-C; convert `.RAF` files in-camera with the X-Processor (including Look Bracketing); track shot counts by Film Simulation and date; and back up or inspect `.dat` camera settings over Bluetooth.
- **iCloud Recipe Sync** — Sync saved recipes, favorites, categories, and cover images across iPhone, iPad, and Mac via private CloudKit (`CKSyncEngine`).

## Platform Support

| Capability | iPhone & iPad (`Koma`) | Mac (`KomaMac`) |
| --- | :---: | :---: |
| BLE Geotagging & Live Activities | ✅ | — |
| Wi-Fi Photo Transfer (BLE Wake + PTP/IP) | ✅ | — |
| USB-C Card Reader, SD Card & Photos Import | ✅ | ✅ |
| C1–C7 Recipes & Live C0 Control (USB-C) | ✅ | ✅ |
| In-Camera X-Processor RAW Lab (USB-C) | ✅ | ✅ |
| Film Simulation Stats & EXIF Inspector | ✅ | ✅ |
| BLE Camera Settings Backup (`.dat`) | ✅ | — |
| iCloud Recipe Sync (CloudKit) | ✅ | ✅ |

## Getting Started

1. Clone the repository and open `Koma.xcodeproj` in Xcode.
2. Let Swift Package Manager resolve [FujiKit](https://github.com/maam00/fujikit).
3. Select the `Koma` scheme (iOS / iPadOS 18.0+) or `KomaMac` scheme (macOS 15.0+) and configure your signing team.
4. Run on a simulator or device. You can enable **Settings → Demo Mode** on iOS to explore sample frames and simulated C1–C7 slots without a physical camera.

## Development

See [AGENTS.md](AGENTS.md) for targets, entitlements, wireless / USB-C / CloudKit architecture ownership, automated tests (`KomaTests`), and physical device verification checklists.

## Acknowledgements

Koma builds on [Koko](https://github.com/missuo/Koko) for Bluetooth geotagging and Live Activities, and [FujiKit](https://github.com/maam00/fujikit) for camera transfer, recipes, RAW conversion, and settings backup.

## Disclaimer

Koma is an independent, unofficial open-source project and is not affiliated with, endorsed by, sponsored by, or associated with FUJIFILM Corporation or any of its subsidiaries. "Fujifilm", camera model names, and film simulation names are trademarks or registered trademarks of FUJIFILM Corporation and are used solely for compatibility and identification purposes.
