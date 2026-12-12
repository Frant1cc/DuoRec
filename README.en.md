<p align="center">
  <img src="DuoRec/Resources/Assets.xcassets/AppIcon.appiconset/DuoRecIcon-256.png" alt="DuoRec app icon" width="112" height="112">
</p>

<h1 align="center">DuoRec</h1>

<p align="center"><strong>Your Mac's audio. Your voice. Recorded together.</strong></p>
<p align="center">Dual-track recording for macOS · Single-file MP4 · On-device Whisper transcription</p>

<p align="center"><a href="README.md">简体中文</a> · English</p>

<p align="center">
  <a href="#install">Install</a> ·
  <a href="#quick-start">Quick start</a> ·
  <a href="docs/USER_GUIDE.md">User guide (Chinese)</a> ·
  <a href="docs/DEVELOPMENT.md">Development (Chinese)</a>
</p>

---

DuoRec is a lightweight, native macOS app built for meetings, interviews, and study sessions. Both recording and transcription run locally on your Mac, with no API key required.

- **Dual-source recording**: Capture system audio and your microphone together with live input waveforms.
- **Single-file MP4**: Plays a mix of both sources by default while keeping independent source tracks inside the same file for transcription.
- **Recording library**: Preview, rename, trash, or transcribe saved recordings directly from the Recording List.
- **On-device Whisper transcription**: Automatically detects spoken languages without translation (Simplified Chinese for Chinese), labeled by System Audio and Microphone.
- **Safe saving**: Pick any output folder, wait for saving on quit, and attempt recovery after unexpected interruptions.

## Install

Requires **macOS 26+** (universal binary for Apple silicon and Intel; Metal acceleration is used on Apple silicon).

Download the DMG or ZIP from [GitHub Releases](https://github.com/Frant1cc/DuoRec/releases/latest), move `DuoRec.app` into **Applications**, and launch it from there.

> The build is not notarized with an Apple Developer ID. If macOS blocks the first launch and you trust the source, follow [Apple's instructions](https://support.apple.com/en-us/102445) under **System Settings > Privacy & Security > Open Anyway**.

<details>
<summary>Build from source (requires a full installation of Xcode 26+)</summary>

```sh
git clone https://github.com/Frant1cc/DuoRec.git
cd DuoRec
open DuoRec.xcodeproj
```

Select the `DuoRec` scheme and `My Mac`, configure local signing, and press **⌘R** to run. See [Development](docs/DEVELOPMENT.md) (Chinese) for command-line builds.

</details>

## Quick start

1. **Grant access**: Allow **Screen & System Audio Recording** and **Microphone** access (reopen the app if macOS prompts you to).
2. **Record**: Choose a microphone (headphones recommended to avoid echo), click **Test Input** to check waveforms, then **Start Recording** and **Stop and Save** (defaults to `Downloads/DuoRec`).
3. **Download a model**: Before transcribing, open **Language Recognition** and download a Whisper model (`large-v3-turbo` is recommended; local ggml `.bin` import is also supported).
4. **Transcribe**: Click **Transcribe** in the **Recording List** or import an audio file in **Transcription**, then filter by source and copy the text you need.

Switch between **System Language**, **English**, and **简体中文** anytime in **Settings (⌘,)**.

## Learn more

- [User guide](docs/USER_GUIDE.md) (Chinese): recording settings, models, recovery, and FAQ
- [Development](docs/DEVELOPMENT.md) (Chinese): building, tests, and release workflow
- [Issues](https://github.com/Frant1cc/DuoRec/issues): bug reports and pull requests are welcome

Licensed under the [MIT License](LICENSE). Speech recognition uses [whisper.cpp](https://github.com/ggml-org/whisper.cpp) and OpenAI Whisper; see [WhisperNotices.txt](DuoRec/Resources/WhisperNotices.txt).
