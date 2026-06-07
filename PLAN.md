# Koko — Fujifilm 实时 GPS Geotag

让富士相机(X-S20 等)在**拍照那一刻**就把手机的 GPS 坐标写进 RAF/JPEG 的 EXIF。
Koko 通过 BLE 常驻连接,持续把坐标喂给相机——和官方 FUJIFILM XApp 同一套机制,但**配对一次以后每次打开自动连接,零点击**。

> 本文件是工程实施计划与协议参考。代码实现见 `Koko/`。

---

## 1. 工作原理

富士相机没有 GPS 模块,靠手机经 BLE 喂坐标:

1. 手机和相机建立 BLE 连接(配对后常驻)。
2. 相机周期性通过 `GEOTAG_UPDATE` characteristic 通知手机「给我坐标」(`{0x01,0x00}`)。
3. 手机把当前坐标打成 23 字节 `geotag` 包,写入 `Geotag` characteristic。
4. 相机缓存坐标,**按快门时写进 RAF/JPEG 的 GPS EXIF**。

因此坐标是相机自己写的,SD 卡原图直接带 GPS——不需要事后改文件,也不依赖把照片导进手机。

---

## 2. 协议(已验证)

来源:开源项目 [furble](https://github.com/gkoh/furble) 的逆向实现。
**全部 UUID 已与官方 FUJIFILM XApp 2.7.5 二进制逐一比对命中**,协议可靠。

富士分两种 BLE 变体:

| | Basic(老固件) | Secure(2025-07 起新固件) |
|---|---|---|
| 加密 | 无 | 需 BLE bonding(iOS 系统配对弹窗) |
| 识别身份 | 写 4 字节 token | 读 STATUS → 回写 ack |
| 广播厂商数据长度 | 7 字节,type=0x02 | 8 字节 |
| 广播服务 | `af854c2e…` / `117c4142…`(XApp) | `a9d2b304…` |

> X-S20 大概率是 Secure(需真机确认)。Koko **优先实现 Secure,同时保留 Basic** 以支持更多机型。

### 厂商识别
- Manufacturer company id = `0x04D8`(Microchip)。

### 共用 UUID(`Fujifilm.h`)
| 名称 | UUID |
|---|---|
| 配对 Service | `91f1de68-dff6-466e-8b65-ff13b0f16fb8` |
| 配对 Char(Basic 写 token) | `aba356eb-9633-4e60-b73f-f52516dbd671` |
| 身份 Char | `85b9163e-62d1-49ff-a6f5-054b4630d4a1` |
| 配置 Service | `4c0020fe-f3b6-40de-acc9-77d129067b14` |
| Indicator1 | `a68e3f66-0fcc-4395-8d4c-aa980b5877fa` |
| Indicator2 | `bd17ba04-b76b-4892-a545-b73ba1f74dae` |
| Notify1(就绪→`{0x02,0x00}`) | `f9150137-5d40-4801-a8dc-f7fc5b01da50` |
| Indicator3 | `049ec406-ef75-4205-a390-08fe209c51f0` |
| Shutter Char | `7fcf49c6-4ff0-4777-a03d-1a79166af7a8` |
| **GeotagUpdate**(请求→`{0x01,0x00}`) | `ad06c7b7-f41a-46f4-a29a-712055319122` |
| **Geotag Service** | `3b46ec2b-48ba-41fd-b1b8-ed860b60d22b` |
| **Geotag Char**(写坐标) | `0f36ec14-29e5-411a-a1b6-64ee8383f090` |

### Secure 专属 UUID(`FujifilmSecure.h`)
| 名称 | UUID |
|---|---|
| 广播 Service | `a9d2b304-e8d6-4902-8336-352b772d7597` |
| Primary Service | `731893f9-744e-4899-b7e3-174106ff2b82` |
| 配对 Service | `123d8f06-62a1-4935-9322-833c531ee225` |
| STATUS Char(读后回 ack) | `f557d96b-8284-4667-8793-b971c1deca2a` |
| 身份 Char | `85b9163e-62d1-49ff-a6f5-054b4630d4a1` |
| Shutter Service | `6514eb81-4e8f-458d-aa2a-e691336cdfac` |
| 其它通知 Service(NOTX) | `4e941240-d01d-46b9-a5ea-67636806830b` |
| Geotag 同步间隔 Char | `c95d91ae-b247-4d6d-8661-7dd5d6a0f85b` |
| NOT3 Service / Char | `804daa8e-…` / `7170fd5a-…` |

### Basic 专属 UUID(`FujifilmBasic.h`)
| 名称 | UUID |
|---|---|
| 主 Service | `af854c2e-b214-458e-97e2-912c4ecf2cb8` |
| XApp Service | `117c4142-edd4-4c77-8696-dd18eebb770a` |
| Shutter Service | `6514eb81-4e8f-458d-aa2a-e691336cdfac` |

### 坐标包 `geotag`(23 字节,packed,小端,WGS-84,UTC)
```
int32  latitude    纬度 × 1e7
int32  longitude    经度 × 1e7
int32  altitude    海拔(米)
uint8  pad[4]      0(实验:可填 speed)
uint16 year         UTC
uint8  month, day, hour, minute, second
```
⚠️ **必须送真 WGS-84,绝不做 GCJ-02 偏移**——EXIF 标准就是 WGS-84。

### 握手流程
**Secure**:连接 → 发现服务/特征 → 读 STATUS(触发 iOS bonding)→ 回写 `[s0,s1,s2,0x20]` → 写身份串 → 订阅 Notify1 + GeotagUpdate → 写同步间隔(10s=`0x0A 0x00`)→ 就绪。
**Basic**:连接 → 写 4 字节 token 到配对 Char → 写身份串 → 订阅 Notify1 + GeotagUpdate → 就绪。
**就绪后**:收到 GeotagUpdate `{0x01,0x00}` → 写 23 字节坐标包到 Geotag Char。

---

## 3. App 架构

- **平台**:iOS 16.0+,Swift / SwiftUI。iOS 26 用 Liquid Glass,旧系统优雅降级(`if #available`)。
- **后台**:Background Modes = `location` + `bluetooth-central`;CoreBluetooth state restoration 在相机重新出现时把 App 拉回后台续传坐标。
- **自动连接**:配对一次后持久化 peripheral 标识;每次启动自动 `retrievePeripherals` + `connect`,无需任何点击。

### 多品牌支持

参考 furble,Koko 现支持所有具备 BLE geotag 能力的相机品牌(Nikon 无 GPS,故不含):

| 品牌 | 代表机型 | 喂坐标方式 | 驱动 |
|---|---|---|---|
| **Fujifilm** X & GFX | X-S20 / X-T5 / GFX100 II … | pull:相机请求,App 应答(Secure/Basic 两种握手) | `FujifilmDriver` |
| **Sony** Alpha & ZV | ZV-1F / α7 IV … | push:开启 location 服务后定时推送 | `SonyDriver` |
| **Canon** EOS & PowerShot | EOS R6 II / RP / M6 … | push:机身确认配对 → 切拍摄模式 → 推送 | `CanonDriver` |

品牌差异封装在 `CameraDriver` 之后;`GeotagCameraService` 持有统一的 CBCentralManager 与连接状态机,把 BLE 回调路由给当前驱动。Settings → Supported Cameras 列出全部支持机型(数据源 `SupportedDevices`)。

### 模块
| 文件 | 职责 |
|---|---|
| `Models/CameraBrand.swift` | 品牌枚举 + 显示辅助 + 支持机型目录 |
| `Models/FujifilmProtocol.swift` / `SonyProtocol.swift` / `CanonProtocol.swift` | 各品牌 UUID 与坐标包编码 |
| `Models/PairedCamera.swift` | 已配对相机的持久化模型(含品牌) |
| `Services/PairedCameraStore.swift` | UserDefaults 存取 |
| `Services/LocationService.swift` | CoreLocation(Always + 后台)|
| `Services/CameraScanner.swift` | 广播解析 → `DiscoveredCamera`(多品牌匹配) |
| `Services/CameraDriver.swift` | 驱动协议、`DriverHost`、工厂、基类 |
| `Services/Drivers/*Driver.swift` | 各品牌握手与喂坐标实现 |
| `Services/GeotagCameraService.swift` | CBCentralManager:扫描/配对/重连 + 连接状态机,路由给驱动 |
| `State/AppModel.swift` | 编排 BLE + 定位 + Live Activity |
| `Activity/GeotagActivityAttributes.swift` | Live Activity 数据(App 与 Widget 共享) |
| `Activity/LiveActivityController.swift` | App 侧启动/更新/结束 Live Activity |
| `App/KokoApp.swift` / `App/AppDelegate.swift` | 入口 + 后台启动引导 |
| `UI/*` | 全新设计的界面(含 `SupportedDevicesView`) |

---

## 4. 路线图

- **v1(当前)**:Secure geotag + 自动连接 + Liquid Glass UI + Live Activity。Basic 代码保留。导照片继续用官方 XApp。
- **Step 0(待真机)**:用 Koko 的扫描页确认 X-S20 是 Secure 还是 Basic、核对 GATT、跑通配对握手。
- **v2(后续)**:自建 PTP/IP over Wi-Fi 传图。

### 已知未知
- X-S20 究竟 Secure 还是 Basic → 真机确认(扫描页已内置探测)。
- Secure 的 STATUS ack / 身份串细节 → furble 多机型验证过,真机兜底。
- iOS 后台 BLE 回收边界 → state restoration 缓解。
- Sony / Canon 驱动按 furble 协议实现,iOS 上的 bonding 触发与写入类型待真机验证(Canon 需机身确认配对;Sony 需相机开启 “位置信息链接”)。
- 同一时刻只能一个 central 连相机 → geotag 用 Koko,传图切回 XApp(至 v2)。

---

## 5. Live Activity Widget Extension(唯一手动步骤)

Live Activity 需要一个 Widget Extension target,这一步需在 Xcode 里点一次:
1. File → New → Target → **Widget Extension**,命名如 `KokoLiveActivity`,**勾选 Include Live Activity**。
2. 把仓库 `KokoLiveActivity/` 下的源文件加入该 target;并把 `Koko/Activity/GeotagActivityAttributes.swift` 的 Target Membership 同时勾上 Widget target(App 与 Widget 共享同一 Attributes 类型)。
3. 在 App target 的 Info 里确认 `NSSupportsLiveActivities = YES`(已通过构建设置注入)。

完成后 Live Activity 即生效;在此之前 App 正常运行,只是锁屏不显示实时卡片。
