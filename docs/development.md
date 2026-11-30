# 开发与构建

- AppKit 全局快捷键与不抢焦点的录音条；SwiftUI 词典与系统权限窗口。
- Core Audio Audio Queue 采集 16 kHz 单声道。稳定片段在说话期间处理。成稿后，语记获取当前输入框，把文字写入此时的光标或选区。无法写入或确认写入时，成稿复制到系统剪贴板，录音条提示两秒。
- 语音改写在录音前捕获选区，将原文与识别出的语音指令分别交给本地文字模型。可编辑选区在写入前重新核对，只读选区或目标变化时通过剪贴板交付。
- MLX 原生运行 Qwen3-ASR-0.6B 4-bit 与 Qwen3-4B-Instruct-2507 4-bit。对含显式改口的翻译先生成最终原意，对星期和无上午/下午信息的时间做保真处理。
- 个人词典写入当前 macOS 用户的 Application Support/Yuji/Vocabulary.sqlite。拼写修正需要发生在刚写入的片段内。对近期修正的疑似同音词结合应用和文本上下文提示模型。百分比格式、礼貌程度、分段和精简偏好按应用积累证据。菜单可清除风格学习，词条支持删除。
- 最后一次成稿可从菜单栏手动查看。自动回退交付的文本保留在系统剪贴板，正常写回时临时粘贴事务恢复之前的剪贴板。

## 从源码构建

开发机需要 Xcode、对应的 Metal Toolchain 与 XcodeGen。发布后的 App 可直接使用。

在仓库根目录运行：

~~~bash
python3 script/fetch_models.py
./script/build_and_run.sh --package
./script/make_dmg.sh dist/语记.app dist/assets
~~~

下载器按 Support/models.lock.json 锁定的 Hugging Face 提交和 SHA-256 获取两套模型，并生成、核对语音分词器。已有完整 App 时，也可从其 Contents/Resources/Models 复制 Speech 和 Writer 两个目录。用 --verify-only 可独立校验目录。终端用户直接使用 Release，安装后断网即可使用。

本地构建默认调用 XcodeGen。使用已提交的 Xcode 工程时设 YUJI_USE_CHECKED_PROJECT=1。直接运行 ./script/build_and_run.sh 会在构建后打开应用，--package 只打包，--verify 会检查进程。源码依赖版本见 Package.resolved。

临时签名在每次构建后都会变化。若系统设置显示了旧备份名称，移除那条旧记录，再添加实际启动的「语记.app」。公开版本要沿用 macOS 授权，应保持同一 Bundle ID 和同一团队的 Developer ID 签名。为发布流程设置仓库变量 YUJI_DEVELOPER_ID_TEAM_ID，以及加密 Secrets YUJI_DEVELOPER_ID_P12（Base64 编码）和 YUJI_DEVELOPER_ID_P12_PASSWORD。配置后，CI 会校验安装版与程序更新版的指定签名要求一致。

## 可复测入口

对已构建 App 的 Contents/MacOS/Yuji 可执行文件传入以下参数。--evaluate 的 JSON 清单为对象数组，每项包括 file（本地音频绝对路径）和 mode（dictate、translate 或 rewrite）。改写项还需提供 source（选区原文），音频内容为改写指令。可选字段有 terms（词条数组）、rawOnly、tag。每行输出一项结果，raw 是原始识别，text 是经词典或模型整理后的文字。

| 参数 | 用途 |
|---|---|
| --evaluate 清单.json | 本地音频转写、整理、翻译或改写，记录识别时间和模型总时间 |
| --check-learning 临时目录 | 在独立的临时 SQLite 库验证词典、上下文、按应用学习和删除 |
| --overlay-replay 音频文件 输出目录 | 只用文件驱动录音条，保存状态截图和动画回调时间 |
| --measure-microphone 输出.json 次数 | 已授权时测量开始操作到第一帧有效音频。只输出时间 |
| --check-placement 清单.json 输出.json | 在 bundle ID 为 local.yuji.acceptance 的临时外部编辑器中测实际写回 |
| --check-codex-placement 清单.json 输出.json | 对当前空白 Codex 消息框进行单条音频验收。验证完整文字出现后只删除本次测试内容，记录草稿恢复结果，全程不发送。 |
| --launch-check 输出.json | 记录菜单栏、热键及权限状态后退出，用于启动计时 |

开源代码与模型的来源、修改和许可证在仓库的 Support/Notices 及 App 内 Licenses 目录中。


## 发布新版本

将修改合并到 main 后，给对应提交创建并推送 vX.Y.Z 标签。GitHub Actions 会在 Apple Silicon 运行器上构建、打包、实际挂载镜像，检查签名、架构和模型文件，然后上传附件并核对 GitHub 返回的 SHA-256。所有附件齐备后 Release 才会公开。工作流也可手动对已有标签重跑；已公开版本使用新版本号更新。

镜像小于 2 GiB 时发布单文件。超过限制时用 hdiutil 生成原生分卷，让每份文件都能从 GitHub Releases 直接下载。所有卷放在一起即可由 Finder 打开。公开 CI 默认使用临时签名。

语记 1.0.5 使用本机钥匙串中的 Developer ID Application 证书签名，团队 ID 为 `QNQR296DT7`。使用相同的 Xcode 分发方式分别为完整 App 和去掉内置模型的更新 App 提交 Apple 公证，以保持两者的指定签名要求一致。拿到附有公证票据的 App 后，用 `make_dmg.sh` 打包完整 App，并把公证后的更新 App 作为 `make_update.py` 的第三个参数传入。发布前检查解包后的 App 仍带有公证票据。

## 应用内更新发布

完整 DMG 内置两套模型。CI 同时归档一个独立签名的程序更新 ZIP，生成签名的 Sparkle appcast 与更新目录。菜单操作先验证目录、比较版本，准备与目标版本匹配的模型集，然后让 Sparkle 校验安装包并在原位置安装。首个可更新版本为 1.0.4。发布用的 CFBundleVersion 与三段数字版本标签一致。

本地模型集以清单 SHA-256 命名，位于 ~/Library/Application Support/Yuji/ModelSets。准备时校验文件哈希，相同文件优先使用 APFS 克隆。模型变更时，只下载缺少或不匹配的文件，并在完整验证后以原子操作提交新目录。原有模型集保留以支持失败恢复。用户词典单独存储。Yuji-update.zip 供 App 内更新使用，首次安装请使用完整 DMG。

Sparkle 固定版本及依赖见 Package.resolved。代码中只保留更新公钥 SUPublicEDKey。发布私钥由仓库的 YUJI_UPDATE_SIGNING_KEY Actions Secret 提供，本机备份保存在登录钥匙串的 Paikchu.Yuji.update-signing 条目。更新密钥与 Apple Developer ID 是两种不同的签名。维护同一更新渠道时应持续使用相同的私钥。仓库里不保存密钥导出或临时签名文件。

离线回归可用 swiftc -O -parse-as-library Sources/UpdateModels.swift Verification/UpdateChecks.swift -o /tmp/YujiUpdateChecks 编译并执行。检查覆盖目录签名、版本比较、模型迁移、取消、下载中断与无效清单。签名校验和正式应用的升级测试应同时运行。
