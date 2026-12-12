<p align="center">
  <img src="DuoRec/Resources/Assets.xcassets/AppIcon.appiconset/DuoRecIcon-256.png" alt="DuoRec 应用图标" width="112" height="112">
</p>

<h1 align="center">DuoRec</h1>

<p align="center"><strong>电脑的声音，你的声音，一起记下来。</strong></p>
<p align="center">macOS 双路录音 · 单文件 MP4 · 本机 Whisper 多语言转写</p>

<p align="center">简体中文 · <a href="README.en.md">English</a></p>

<p align="center">
  <a href="#安装">安装</a> ·
  <a href="#快速上手">快速上手</a> ·
  <a href="docs/USER_GUIDE.md">使用指南</a> ·
  <a href="docs/DEVELOPMENT.md">构建与开发</a>
</p>

---

DuoRec 是一款轻量的原生 macOS 应用，适合线上会议、远程访谈与课程记录。录音与转写全部在本机完成，无需 API Key。

- **双路同步录制**：同时采集系统声音与麦克风，实时波形确认输入状态。
- **单文件 MP4**：默认播放两路混音，文件内保留独立来源音轨，无需配套文件即可移动或重命名。
- **录音管理与试听**：在「录音列表」中试听、重命名、移到废纸篓或一键转写。
- **本机 Whisper 转写**：自动识别多语言原文（中文统一简体），按「系统声音 / 麦克风」时间线筛选和复制。
- **安全保存**：支持自选保存目录，退出时等待保存，意外中断后自动尝试恢复。

## 安装

需要 **macOS 26+**（支持 Apple 芯片与 Intel，Apple 芯片优先使用 Metal 加速）。

前往 [GitHub Releases](https://github.com/Frant1cc/DuoRec/releases/latest) 下载 DMG 或 ZIP，将 `DuoRec.app` 拖入「应用程序」后打开。

> 当前安装包未使用 Apple Developer ID 公证。首次打开若被拦截，确认来源可信后，请按 [Apple 说明](https://support.apple.com/zh-cn/102445)在「系统设置 > 隐私与安全性」中选择「仍要打开」。

<details>
<summary>从源码构建（需要完整安装 Xcode 26+）</summary>

```sh
git clone https://github.com/Frant1cc/DuoRec.git
cd DuoRec
open DuoRec.xcodeproj
```

选择 `DuoRec` Scheme 与 `My Mac`，配置本地签名后按 **⌘R** 运行。命令行构建见[构建与开发](docs/DEVELOPMENT.md)。

</details>

## 快速上手

1. **授予权限**：允许「屏幕与系统音频录制」和「麦克风」访问（如系统要求，退出后重新打开）。
2. **开始录音**：选择麦克风（建议佩戴耳机避免串音），点击「测试输入」确认波形后开始录音，结束点击「停止并保存」（默认保存至 `下载/DuoRec`）。
3. **下载模型**：首次转写前，在「语言识别」页下载一个 Whisper 模型（默认推荐 `large-v3-turbo`，也支持导入本地 ggml `.bin` 文件）。
4. **转写文字**：在「录音列表」点击「转写」，或在「转写」页导入音频，按来源筛选并复制所需片段。

界面支持简体中文与英语，可在「设置（⌘,）」中即时切换。

## 了解更多

- [使用指南](docs/USER_GUIDE.md)：录音设置、模型说明、中断恢复与常见问题
- [构建与开发](docs/DEVELOPMENT.md)：源码构建、回归测试与发布说明
- [反馈问题](https://github.com/Frant1cc/DuoRec/issues)：欢迎提交 Issue 或 Pull Request

基于 [MIT License](LICENSE) 开源；语音识别使用 [whisper.cpp](https://github.com/ggml-org/whisper.cpp) 与 OpenAI Whisper，许可声明见 [WhisperNotices.txt](DuoRec/Resources/WhisperNotices.txt)。
