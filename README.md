<a href="https://github.com/Paikchu/Yuji/releases/latest"><img src="docs/media/yuji-cover.jpg" alt="语记 Yuji：按下 Fn，在光标处听写。Apple Silicon Mac 的离线语音输入、翻译与个人词典。" width="100%"></a>

<p align="center"><strong><a href="https://github.com/Paikchu/Yuji/releases/latest">下载 macOS 版 ↗</a></strong>　 ·　 <a href="#安装">安装</a>　 ·　 <a href="docs/performance.md">实测数据</a>　 ·　 <a href="docs/development.md">开发文档</a></p>

**语记是一个住在 macOS 菜单栏里的语音输入工具。** 点进正在写的消息、邮件或文档，按一下 <kbd>Fn</kbd>，说完再按一下，成稿就写进光标处。说中文写中文，说英文写英文，句子里的英文产品名可以原样保留。两套模型随 App 一起安装，断网可用，无需账号。

## 一次听写

| 你说 | 光标里得到 |
| :--- | :--- |
| 嗯，会议定在周四下午三点，不对，改到周五下午三点。请带上第二版预算。 | 会议定在周五下午三点，请带上第二版预算。 |
| 今天有三件事。第一，确认接口。第二，更新文档。第三，通知同事。 | 今天有三件事：<br>1. 确认接口。<br>2. 更新文档。<br>3. 通知同事。 |

<p align="center"><img src="docs/media/recording.gif" alt="语记原生录音条实录，左侧取消，波形跟随声音，右侧完成" width="200"></p>

| 功能 | 用法 |
| :--- | :--- |
| **离线听写** | <kbd>Fn</kbd> 开始，再按 <kbd>Fn</kbd> 完成。清楚的短句直接落字，明确改口和列举会整理成稿。<kbd>Esc</kbd> 取消。 |
| **中英互译** | <kbd>Fn</kbd> + <kbd>左 Shift</kbd> 开始，<kbd>Fn</kbd> 完成。根据口述的主要语言选择目标语言，保留专名、数值与否定。 |
| **识别历史** | 从菜单栏查看每次听写或翻译的识别原文、成稿及捕捉到的修改。可以纠正、复制或删除单条记录。 |
| **个人词典** | 从菜单栏添加人名、品牌、模型名或导入 CSV。语记也会从刚写回片段里的明确纠正中学习拼写，按应用积累写作偏好。 |
| **跨应用写入** | 已在 TextEdit、Chrome 网页输入框及 Codex 消息框核对写回。找不到输入框、焦点改变或无法确认写入时，成稿自动复制到剪贴板。录音条提示「成稿已复制到剪贴板」，按 ⌘V 即可粘贴。 |

## 安装

**需要 Apple Silicon Mac 和 macOS 15 或以上。** 当前安装后的 App 约 3.03 GB，包含语音识别和文字模型。

1. 下载 **[主镜像 Yuji-arm64.dmg](https://github.com/Paikchu/Yuji/releases/latest/download/Yuji-arm64.dmg)** 和 **[第二卷 Yuji-arm64.002.dmgpart](https://github.com/Paikchu/Yuji/releases/latest/download/Yuji-arm64.002.dmgpart)**。把两份文件放在同一文件夹，保留原名。GitHub 的单附件上限为 2 GiB，Finder 会自动读取分卷。
2. 双击 **Yuji-arm64.dmg**，将「语记」拖到 **Applications**，从「应用程序」打开。
3. 按系统提示允许 **麦克风** 和 **辅助功能**。点进一个输入框，用 <kbd>Fn</kbd> 开始。

当前公开构建使用临时签名，未经 Apple 公证。如果 Gatekeeper 拦截，先核对 Release 中的 SHA256SUMS.txt，再在「系统设置 → 隐私与安全性」为这份应用选择「仍要打开」。如果 Fn 弹出输入法面板，可在「系统设置 → 键盘」将单按地球仪键的动作设为「不执行任何操作」。备用听写键为 <kbd>⌃</kbd> + <kbd>⌥</kbd> + <kbd>空格</kbd>。

## 在 App 内更新

从 1.0.4 起，点菜单栏波形图标，选择 **检查更新…**，选择「安装更新」（Install Update），再选「安装并重新启动」（Install and Relaunch）。更新检查由你手动发起；日常听写和翻译继续在本机完成。已有 1.0.3 或更早版本的用户需要先安装一次带有此入口的版本。

首次安装仍用完整 DMG，安装后可以直接断网。应用内更新会核对模型文件，复用本机已有的权重；常规更新仅下载程序包。新版需要不同模型时，会显示还需下载的大小并征得确认。更新使用 Ed25519 验签，程序通过 Sparkle 安装。macOS 的隐私授权另由系统管理，临时签名构建升级后可能需要再次确认权限。如果 App 放在受保护的「文稿」目录，系统也可能要求确认更新器对该目录的访问。

## 在 M5 上有多快？

| 从哪里计时 | P95 |
| :--- | ---: |
| 启动应用 → 菜单栏就绪 | **156 ms** |
| 模拟按下 Fn → 屏幕可见录音条 | **65 ms** |
| 短句录音就绪 → 听写成稿写入外部编辑器 | **0.36 s** |
| 短句录音就绪 → 中译英 / 英译中写入 | **1.30 s / 1.22 s** |

Apple M5、24 GB 内存。出字时间来自固定 5–10 秒录音的热态重复测试，每项 100 次。另有 180 段真人中英混说，原始识别的混合错误率为 **15.2%**；人名和技术词建议结合个人词典使用。[测量口径、准确率与限制](docs/performance.md)

## 本地运行

原生界面由 AppKit 与 SwiftUI 实现。Core Audio 采集声音，MLX 在本机运行 Qwen3-ASR-0.6B 和 Qwen3-4B-Instruct-2507 的 4-bit 权重。识别历史与个人词典保存在本机 SQLite，只保存文本，不留录音。听写后 35 秒内，在同一个可读取的输入框改正专名，近期学到的拼写会提示给下一次听写。剪贴板交付、稍后修改或无法读取的编辑器，可在「识别历史 → 纠正文字」中补记。源码构建时的依赖和模型下载与安装后的离线使用分别进行。[构建与发布](docs/development.md) · [模型及第三方许可](Support/Notices/Models.txt)
