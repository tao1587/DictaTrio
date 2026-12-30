# DictaTrio

[下载最新版](https://github.com/tao1587/DictaTrio/releases/latest) · [English](README.en.md) · [从源码运行](#从源码运行) · [语音输入指南](docs/TYPELESS_DICTATION_PLAN.md) · [MIT 许可](LICENSE)

DictaTrio 是一款原生 macOS 菜单栏应用。看外语视频时，把双语字幕浮在画面上。写消息时，按住右 Option 说话，松开就能输入。想追问刚才听到的内容，可以切换到 Gemini Live 对话。

![实时翻译浮窗显示两组英文原文与中文译文，顶部可切换语言、行数和显示方式](docs/screenshots/subtitles.png)

## 三种模式

在主窗口左上角切换模式，或在应用内使用快捷键。切换时会结束并保存当前翻译或对话。

| 快捷键 | 模式 | 可以做什么 |
| --- | --- | --- |
| ⌘1 | 语音输入 | 试说、听写到光标或剪贴板，用个人词典纠正专有名词，按语音指令改写草稿。 |
| ⌘2 | 实时翻译 | 选择系统音频、麦克风或两者，显示原文、译文或双语字幕，按需播放译音。 |
| ⌘3 | Live 对话 | 和 Gemini 语音聊天，输入文字或听写草稿，按需共享屏幕画面。 |

### 从口述到清单

在「试说与使用指南」里说一段话，点「试试改写」，再说“整理成三条提醒”。也可以把文字粘贴到「语音改写」，编辑结果或恢复上一版。

| 试说后编辑原文 | 用语音把草稿整理成清单 |
| --- | --- |
| ![浅色模式下的试说结果和右 Option 快捷键指南](docs/screenshots/dictation.png) | ![深色模式下的语音改写草稿，可恢复上一版或复制结果](docs/screenshots/rewrite.png) |

在其他应用里，把光标放进输入框，**按住右 Option 说话，松开完成**。轻点一次可免提，再按一次结束，按 Esc 取消。若光标已经移动，结果会留在剪贴板，按 ⌘V 粘贴。

### 边听边问

在 Live 对话里，可以直接开口，也可以点「听写」先起草问题，确认文字后按回车发送。截图中的观星对话和字幕使用示例内容。

<p align="center">
  <img src="docs/screenshots/conversation.png" width="610" alt="Live 对话浮窗中的星轨问答，底部保留一条尚未发送的草稿">
</p>

## 下载安装

在 [Releases](https://github.com/tao1587/DictaTrio/releases/latest) 下载 **DictaTrio.zip**，解压后把 DictaTrio.app 拖入「应用程序」。支持 macOS 14.6 及以上版本的 Apple 芯片和 Intel Mac。首次使用时，在「API 与模型」中填入自己的 [Gemini API Key](https://aistudio.google.com/)。

**DictaTrioVoice.zip** 是可选的直输输入法。将解压出的 `LiveBuddyVoice.app` 放入 `~/Library/Input Methods/`，重新登录后在「系统设置 → 键盘 → 输入源」中添加 DictaTrio Voice。升级时请同时更新同一发布页的两个组件，主应用只与同一构建证书签名的输入法通信。

发布包采用自签名，未经 Apple 公证。可将两个 ZIP 和 `SHA256SUMS` 放在同一目录，运行 `shasum -a 256 -c SHA256SUMS` 校验下载。

## 从源码运行

主应用的部署目标为 **macOS 14.6**。本地验证环境为 macOS 27.3.1 和 Xcode 27.1。安装完整的 Xcode 后，克隆仓库并打开工程。

```bash
git clone https://github.com/tao1587/DictaTrio.git
cd DictaTrio
open DictaTrio.xcodeproj
```

1. 在 Xcode 选择 **DictaTrio → My Mac**，按 ⌘R 运行。主应用默认使用本机临时签名。
2. 在 [Google AI Studio](https://aistudio.google.com/) 创建自己的 API Key。打开「API 与模型」，填入后点「验证 Key」。三个模式共用这把密钥，可分别选择模型。
3. 试用翻译时，按 ⌘2，选择「系统音频」和目标语言，播放一段视频，再点「开始翻译」。按系统提示允许音频捕获。听写或语音聊天需要麦克风权限。

**可选输入法**　主应用支持复制和按应用授权输入。若要通过 DictaTrio Voice 直接输入，主应用和输入法需要同一张代码签名证书。详见[构建与安装](docs/TYPELESS_DICTATION_PLAN.md#构建与安装)。

<details>
<summary>用命令行构建和测试</summary>

```bash
xcodebuild -project DictaTrio.xcodeproj -scheme DictaTrio \
  -configuration Release -destination 'platform=macOS' \
  -derivedDataPath ./build build

open ./build/Build/Products/Release/DictaTrio.app

xcodebuild test -project DictaTrio.xcodeproj -scheme DictaTrio \
  -destination 'platform=macOS' -only-testing:DictaTrioTests \
  CODE_SIGNING_ALLOWED=NO
```

测试目标的部署版本为 macOS 26.1。单元测试使用独立状态，无需配置 Gemini。

</details>

## 构建与发布

[Swift 工作流](https://github.com/tao1587/DictaTrio/actions/workflows/swift.yml) 在分支推送时运行单元测试，成功后将两个通用 ZIP 和校验文件保存到 `DictaTrio-macOS`。拉取请求只运行测试。

发布时推送新的 `v主版本.次版本.修订号` 标签，或在 **Actions → Swift → Run workflow** 选择 `main`，输入新标签（如 `v1.0.1`）。测试和打包通过后，工作流会将两个安装包、校验文件和更新说明发布到 GitHub Releases。

## 数据与权限

- **云端处理**　DictaTrio 直接连接 Google Gemini。根据所用功能，发送所选音频、个人词典中的识别词、改写原文或对话内容。Live 对话默认关闭屏幕画面共享，开启后每秒发送一帧画面。
- **端侧识别**　可授权 Apple 语音识别来预览听写。开启端侧优先后，设备不支持或识别无结果时，音频仍可能发往 Gemini。语音改写、翻译和部分润色也会使用云端。
- **本机存储**　为兼容旧版，设置和历史记录仍位于 `~/Library/Application Support/LiveBuddy/`。其中 `settings.json` 以明文保存 API Key。分享问题报告时，请勿附上该目录或含私人内容的运行日志。

## 来源与许可

本项目基于 Huy Huynh 的 [Live Translate Buddy](https://github.com/IFA-AP-01/gemini-live-translate-macos/tree/9964ad66919df1f2f108bf791ae107b756b7f68e) 开发，扩展了语音输入、语音改写、双语字幕和 Live 对话。原作及本仓库的修改均采用 [MIT 许可证](LICENSE)。
