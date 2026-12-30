# DictaTrio

[Download](https://github.com/tao1587/DictaTrio/releases/latest) · [简体中文](README.md) · [Build from source](#build-from-source) · [MIT license](LICENSE)

DictaTrio is a native macOS menu bar app for dictation, floating bilingual captions and voice conversations with Gemini. The interface is in Simplified Chinese.

![English and Chinese captions in the floating translation window](docs/screenshots/subtitles.png)

## Three ways to use DictaTrio

| Shortcut | Mode | How to use it |
| --- | --- | --- |
| ⌘1 | Dictation | Hold the right Option key to dictate into a text field. Release to finish, or tap once for hands-free input and again to finish. Press Esc to cancel. |
| ⌘2 | Translation | Capture system audio, your microphone or both. Show the original speech, the translation or both, and optionally play the translated voice. |
| ⌘3 | Live chat | Speak to Gemini or dictate a draft and press Return to send. You can also share your screen. |

Use the shortcuts while DictaTrio is active. Switching modes ends and saves the current translation or chat session.

| Dictate a message | Ask for a rewrite and review the draft |
| --- | --- |
| ![Dictation practice and shortcuts](docs/screenshots/dictation.png) | ![A spoken invitation rewritten as a checklist](docs/screenshots/rewrite.png) |

<p align="center">
  <img src="docs/screenshots/conversation.png" width="610" alt="Live chat about photographing star trails with a follow-up question ready to send">
</p>

The screenshots show sample text in the app’s native windows.

## Install

Download **DictaTrio.zip** from the [latest release](https://github.com/tao1587/DictaTrio/releases/latest), unzip it and drag DictaTrio.app to Applications. It runs on Apple silicon and Intel Macs with macOS 14.6 or later. Enter your [Gemini API key](https://aistudio.google.com/) under **API 与模型**.

For optional direct input, unzip **DictaTrioVoice.zip**, place `LiveBuddyVoice.app` in `~/Library/Input Methods/`, sign out and back in, then add DictaTrio Voice in Keyboard settings. Update both components from the same release. The app checks that the input method uses the same signing certificate.

Both apps are self-signed and have not been notarized by Apple. To verify the downloads, put both ZIPs and `SHA256SUMS` in one directory and run `shasum -a 256 -c SHA256SUMS`.

## Build from source

The app targets macOS 14.6 and later. The unit test targets require macOS 26.1 or later. The build and tests were verified with Xcode 27.1 on macOS 27.3.1.

```bash
git clone https://github.com/tao1587/DictaTrio.git
cd DictaTrio
open DictaTrio.xcodeproj
```

1. Select **DictaTrio → My Mac** and press ⌘R. The main app uses ad hoc signing by default.
2. Create an API key in [Google AI Studio](https://aistudio.google.com/). Enter it under **API 与模型** and click **验证 Key**. Each mode has a separate model selection.
3. Press ⌘2, choose **系统音频** and a target language, play a video and click **开始翻译**. Allow audio capture when prompted. Voice input and microphone chat require microphone access.

For direct text entry through the optional DictaTrio Voice input method, sign both components with the same certificate. The [input guide](docs/TYPELESS_DICTATION_PLAN.md#构建与安装) covers installation. Clipboard output works with the main app alone.

```bash
xcodebuild test -project DictaTrio.xcodeproj -scheme DictaTrio \
  -destination 'platform=macOS' -only-testing:DictaTrioTests \
  CODE_SIGNING_ALLOWED=NO
```

## Packaging and releases

The [Swift workflow](https://github.com/tao1587/DictaTrio/actions/workflows/swift.yml) runs unit tests on branch pushes and pull requests. Successful pushes also produce a `DictaTrio-macOS` artifact with both universal ZIPs and their checksums.

Push a new version tag such as `v1.0.1`, or select **Actions → Swift → Run workflow** on `main` and enter a new tag. After testing and packaging, the workflow publishes both ZIPs, checksums and release notes to GitHub Releases.

## Data and permissions

DictaTrio connects directly to Google Gemini. Depending on the feature, it sends selected audio, vocabulary hints, text for rewriting or conversation content. Screen sharing is off by default. Enabling it in Live chat sends one frame per second.

Apple speech recognition can provide local previews. With on-device dictation preferred, the app can still send audio to Gemini if local recognition is unavailable or returns no text. Rewriting, translation and some formatting options also use Gemini.

For compatibility with earlier versions, settings and history remain in `~/Library/Application Support/LiveBuddy/`. The API key is stored in plain text in `settings.json`. Keep that folder and private logs out of bug reports.

## Credits and license

Based on [Live Translate Buddy](https://github.com/IFA-AP-01/gemini-live-translate-macos/tree/9964ad66919df1f2f108bf791ae107b756b7f68e) by Huy Huynh. This version adds dictation, voice editing, bilingual captions and Live chat. The original code and modifications are available under the [MIT license](LICENSE).
