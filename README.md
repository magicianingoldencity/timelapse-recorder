# TimelapseRecorder · 延时录屏

macOS 菜单栏小工具：点一下开始，**每 5 秒截一帧屏幕**；再点一下停止，自动在**桌面**生成 **30 fps 的 MP4** 延时视频。接了多个屏幕时，每个屏幕各生成一个视频。

> **English:** A macOS menu bar app for screen timelapses. Click to start; it grabs one frame of every display every 5 seconds. Click again to stop and get a 30 fps H.264 MP4 per display on your Desktop (1 hour of work → 24 seconds of video). Native Swift (ScreenCaptureKit + AVFoundation), no dependencies. The UI is in Chinese.

## 功能

- 左键点菜单栏图标，或按全局快捷键 **⌃⌥⌘T**，开始/停止录制
- 录 1 小时得到 24 秒视频（720 帧 ÷ 30 fps）
- 多屏幕同时录制，每个屏幕一个文件，保持原生分辨率（例如 3024×1964）
- 屏幕锁定、熄屏、屏保时自动暂停取帧，视频里不会出现黑屏
- 每一帧立即写入磁盘：App 崩溃或被强制退出后，下次启动会自动把视频补出来
- 录制中退出 App，也会先保存视频再退出
- 保存后弹通知，点通知会在 Finder 中定位文件

## 系统要求

- macOS 14 Sonoma 或更新版本（在 macOS 15.7、Apple Silicon 上测试过）
- Xcode Command Line Tools，用来编译（不需要完整的 Xcode）：

  ```bash
  xcode-select --install
  ```

## 安装

```bash
git clone https://github.com/magicianingoldencity/timelapse-recorder.git
cd timelapse-recorder
./install.sh
```

脚本会编译 App，安装到 `~/Applications/TimelapseRecorder.app` 并启动。菜单栏会出现一个 ⏺ 图标（没有 Dock 图标）。

只编译、不安装：`./install.sh --build`（输出到 `build/`）。

## 第一次使用：授权

1. **通知**：启动时询问，建议允许，保存完成会通知你
2. **屏幕与系统录音**：第一次点图标时系统会弹窗。到 系统设置 → 隐私与安全性 → 屏幕与系统录音 打开 TimelapseRecorder，再点「退出并重新打开」
3. **桌面文件夹**：开始录制时询问，允许后视频才能存到桌面。拒绝的话会改存到 `~/Movies`

macOS 15 之后，系统可能每个月提示一次是否继续允许录屏，这是系统行为。

## 使用

| 操作 | 作用 |
|---|---|
| 左键点击图标 / ⌃⌥⌘T | 开始录制；再次点击停止并保存 |
| 右键（或 Control+点击）图标 | 菜单：当前状态、在 Finder 中显示最近的视频、登录时自动启动、退出 |
| 鼠标悬停在图标上 | 显示已录时长、帧数、对应视频长度 |

图标状态：⏺ 空闲 · 🔴 录制中 · 🟠 已暂停（屏幕锁定/熄屏） · ⏳ 正在生成视频

输出文件名：

- 单屏幕：`~/Desktop/延时录屏 2026-11-30 18.20.11.mp4`
- 多屏幕：`~/Desktop/延时录屏 2026-11-30 18.20.11 - 内建视网膜显示器.mp4`、`... - DELL U2720Q.mp4`

## 设置

截图间隔和帧率可以修改，下次开始录制时生效，不用重启：

```bash
defaults write com.local.TimelapseRecorder interval -float 10   # 每 10 秒一帧（默认 5）
defaults write com.local.TimelapseRecorder fps -int 24          # 输出 24 fps（默认 30）
defaults delete com.local.TimelapseRecorder interval            # 恢复默认
```

## 工作原理

- 录制时，每一帧以 JPEG 存在 `~/Library/Application Support/TimelapseRecorder/Sessions/<开始时间>/<屏幕编号>/`
- 停止后用 AVFoundation 编码成 H.264 MP4（BT.709，约 0.12 bit/像素，屏幕上的文字依然清晰），移到桌面，再删掉临时截图
- 磁盘占用：Retina 屏每个屏幕每小时约 1 GB 临时截图，生成视频后删除。录 1 小时得到的视频约 80 MB
- 录制中新接上的屏幕从接上那一刻开始录；中途拔掉的屏幕，视频只到拔掉为止

## 常见问题

**菜单栏里看不到图标？**
带刘海的 MacBook 在菜单栏图标太多时，会把放不下的图标藏到刘海后面。可以按住 ⌘ 把其他图标拖出菜单栏腾出位置；看不到图标时也可以直接用 ⌃⌥⌘T 控制录制。

**重新编译后要重新授权？**
App 用的是本地临时签名（ad-hoc），每次编译签名都会变，macOS 会让之前的录屏授权失效。`install.sh` 会清掉失效的旧授权，第一次点图标时重新授权即可。

**编译报 `redefinition of module 'SwiftBridging'` 或 "this SDK is not supported by the compiler"？**
这是部分 Command Line Tools 安装的问题：`/Library/Developer/CommandLineTools/usr/include/swift/` 里残留了旧的 `module.modulemap`。`install.sh` 检测到后会自动绕过；想彻底修复可以运行：

```bash
sudo rm /Library/Developer/CommandLineTools/usr/include/swift/module.modulemap
```

## 卸载

```bash
osascript -e 'tell application id "com.local.TimelapseRecorder" to quit'
rm -rf ~/Applications/TimelapseRecorder.app ~/Library/Application\ Support/TimelapseRecorder
defaults delete com.local.TimelapseRecorder
tccutil reset ScreenCapture com.local.TimelapseRecorder
```

## 开发

```
Sources/
  main.swift          入口；另有两个用于测试的命令行模式
  AppDelegate.swift   菜单栏 UI、开始/停止、通知、权限、锁屏检测
  Recorder.swift      定时用 ScreenCaptureKit 截取所有屏幕
  Encoder.swift       JPEG 帧 → H.264 MP4（AVAssetWriter）
  SessionStore.swift  临时文件布局、命名、崩溃恢复、保存位置
  HotKey.swift        全局快捷键（Carbon，不需要辅助功能权限）
```

不需要录屏权限的测试模式：

```bash
BIN=build/TimelapseRecorder.app/Contents/MacOS/TimelapseRecorder
$BIN --encode <帧文件夹> out.mp4 [fps]                  # 一个文件夹的 JPEG → 一个视频
$BIN --encode-session <session 文件夹> <输出文件夹> [fps]  # 完整的多屏幕编码、命名、清理流程
```

## License

[MIT](LICENSE)
