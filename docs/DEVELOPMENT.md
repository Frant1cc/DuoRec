# 构建与开发

[← 返回 DuoRec](../README.md)

## 环境要求

- **macOS 26+** 与完整安装的 **Xcode 26+**（仅 Command Line Tools 无法构建）。
- 依赖通过 Swift Package 管理：本地 `Packages/WhisperCpp`（官方 whisper.cpp XCFramework）与 Sparkle 2。首次构建需联网解析依赖。

## 源码结构

- `DuoRec/App/`：应用入口、主窗口、录音列表、菜单栏、多语言切换与更新。
- `DuoRec/Recording/`：采集生命周期、权限协调、录音库管理与退出保存。
- `DuoRec/Audio/`：音频采集、电平/增益处理、双轨写入、MP4 导出与轨道识别。
- `DuoRec/Transcription/`：转写任务调度、时间线合并与视图。
- `DuoRec/Whisper/`：模型下载校验、管理界面与 `whisper.cpp` 推理封装。
- `DuoRec/Resources/`：图标、本地化字符串与第三方许可。
- `Packages/WhisperCpp/`：Whisper 本地 Swift Package。
- `Tests/`：独立回归检查脚本与用例。

## 构建

### Xcode

打开 `DuoRec.xcodeproj`，选择 `DuoRec` Scheme 与 `My Mac`，在 `Signing & Capabilities` 中选择 `Sign to Run Locally` 或自己的开发团队，按 **⌘R** 运行。

### 命令行

```sh
xcodebuild \
  -project DuoRec.xcodeproj \
  -scheme DuoRec \
  -configuration Release \
  -destination 'platform=macOS' \
  -derivedDataPath .build/WhisperBuild \
  CODE_SIGN_IDENTITY=- \
  CODE_SIGN_STYLE=Manual \
  build

open .build/WhisperBuild/Build/Products/Release/DuoRec.app
```

> 如需日常使用，将产物复制到 `/Applications/DuoRec.app` 并固定从该路径启动，避免多副本造成系统权限状态混乱。

## 回归测试

在项目根目录运行（需要 Xcode、Python 3 及可用的本机音频编码服务，与命令行构建共用 `.build/WhisperBuild`）：

```sh
sh Tests/run.sh
```

覆盖状态机、权限、退出保存、MP4 双轨安全与中断恢复、下载断点续传、转写时间线与选区等检查，产物输出至 `.build/Tests`。

如需额外使用真实 Whisper `small` 模型验证中/英/日多语言识别与切换（需本机具备 Samantha、Tingting、Kyoko 语音）：

```sh
DUOREC_LANGUAGE_MODEL=/path/to/ggml-small.bin sh Tests/run.sh
```

## 发布更新（维护者）

应用内更新基于 Sparkle 2，依赖本地 `.local-signing/` 中的私钥与专用自签名钥匙串（已被 `.gitignore` 忽略，请务必在项目外做好安全备份；普通开发者构建源码无需运行）。

```sh
# 1. 首次初始化签名材料（仅执行一次）
python3 scripts/updates.py init

# 2. 构建通用版更新包与已签名的 appcast.xml（输出至 .build/updates/<version>-<build>/）
python3 scripts/updates.py build --version 1.1.0 --build-number 2

# 3. 本地校验双架构、签名、沙盒与更新包完整性
python3 scripts/check_update_release.py .build/updates/1.1.0-2
```

发布时在 GitHub 创建对应版本标签的 Release，上传生成的 ZIP 与 `appcast.xml` 并设为 Latest 即可。
