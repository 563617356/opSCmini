# AirCast for iOS

An AirPlay mirroring and audio receiver for iOS devices, based on UxPlay and RPiPlay.

## Features

- **Screen Mirroring**: Hardware-accelerated H.264 decoding via VideoToolbox and `AVSampleBufferDisplayLayer`.
- **Audio Streaming**: Real-time audio playback supporting AAC-ELD, ALAC, and PCM via `AudioQueue`.
- **Bonjour Discovery**: Zero-configuration service advertising (`_airplay._tcp`, `_raop._tcp`).
- **Responsive UI**: Supports iPhone and iPad in portrait and landscape orientations.

## Requirements

- iOS 14.0 or later (arm64)
- Sideloading tool (TrollStore, AltStore, Sideloadly) or a jailbroken environment

## Building

This project is built using [Theos](https://theos.dev).

```bash
export THEOS=/path/to/theos
make clean
make ipa
```

The output `AirCast.ipa` will be generated in the project root directory.

## Installation

- **TrollStore** (Recommended): Install `AirCast.ipa` directly without resigning.
- **AltStore / Sideloadly**: Sign and install using an Apple ID.
- **Jailbreak**: Run `make package` to produce a `.deb` package.

## What's different in this fork

- **简体中文 / 日文 UI**：系统语言为中文时自动切换，日文为回退语言（`Resources/zh-Hans.lproj`）。
- **接收模式切换**：界面可切换「画面＋声音」与「仅画面」两种模式，选择持久化到 `NSUserDefaults`。
- **Modern iPhone 适配**：加入 `LaunchScreen.storyboard`，修复旧版以 320×480 兼容模式拉伸的问题；放大字号/图标并按屏幕自适应。
- **云端构建**：GitHub Actions 自动产出未签名 IPA，无需本地 Theos。
- **崩溃修复**：`logger.c` 中日志回调未初始化时的断言崩溃已修复。

## Cloud build (GitHub Actions)

Push to `main` or trigger the **Build Unsigned IPA** workflow manually. The runner
installs Theos, links the available iOS SDK, compiles arm64, and uploads an
**unsigned** `AirCast-unsigned.ipa` as a workflow artifact (keep 90 days).

Download the artifact and sideload it with TrollStore / AltStore / Sideloadly.
No certificate or provisioning profile is included in this repository.

## Local unsigned build

```bash
git clone https://github.com/563617356/opSCmini.git
cd opSCmini
git clone --depth 1 https://github.com/theos/theos.git "$HOME/theos"
export THEOS="$HOME/theos"
./build_unsigned_ipa.sh
```

## Credits

- [UxPlay](https://github.com/FDH2/UxPlay)
- [RPiPlay](https://github.com/fd-/rpiplay)
- [AirAP](https://github.com/neon443/AirAP)

## License

GPL-3.0 License. See [LICENSE](LICENSE) for details.
