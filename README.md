<h1 align="center"><img src="docs/media/yuji-seagull-cover.jpg" width="100%" alt="语记 Yuji · 按下 Fn，说的话就写在光标处"></h1>

<p align="center">Mac 上的离线语音输入工具。回消息、写邮件、记想法，都在你正在用的 App 里完成。</p>

<p align="center"><a href="https://github.com/Paikchu/Yuji/releases/latest/download/Yuji-arm64.dmg"><strong>下载语记 macOS 版 ↓</strong></a><br>适用于 Apple Silicon Mac · macOS 15 或更高版本</p>

## 说到一半改了口，也能接着说

在消息框里按一下 <kbd>Fn</kbd> 开始说话，说完再按一下。普通听写会保留你的问句和引号里的原话。语记会先整理能确定的时间或去向改口，再按需要调整成稿。

> **你说**　嗯，会议定在周四下午三点，不对，改到周五下午三点。请带上第二版预算。<br>
> **写下**　嗯，会议定在周五下午三点。请带上第二版预算。

<p align="center"><img src="docs/media/feature-dictate.gif" width="620" alt="听写演示：说话时从周四改口到周五，写入消息的是周五的会议时间"></p>

## 用中文回英文邮件，用一句话修改草稿

| 中英互译 | 语音改写 |
| :--- | :--- |
| <img src="docs/media/feature-translate.gif" alt="口述中文后，英文译文出现在输入框中"> | <img src="docs/media/feature-rewrite.gif" alt="选中一段文字，说出要求后，原文替换为精简版"> |
| 按 <kbd>Fn</kbd> + <kbd>左 Shift</kbd> 说中文，再按 <kbd>Fn</kbd>，英文就写进邮件里。说英文也能译成中文。 | 选中草稿，按 <kbd>Fn</kbd> + <kbd>空格</kbd>，说「把这封邮件写得更客气」，再按一次组合键，语记就在原处改好。 |

## 让语记记住你的用词和写法

**常叫的人名，常提的项目名。** 把它们加入个人词典，让语记在听写时参考你的拼写。也可以在识别历史里找回一句话，复制它，或纠正其中的用词。

**每周都写的周报，教一次格式。** 在「我的技能」里新建「写周报」，写下「按已完成、风险和下一步整理，保留人名与日期」。以后选中几条工作记录，按技能快捷键，就能按这个格式生成草稿。也可以用语音叫出技能。

## 找回最近复制的内容

按 <kbd>Fn</kbd> + <kbd>V</kbd> 或在语记菜单栏打开「剪贴板」。首次开启系统记录后，跨 App 复制的文字、图片和文件引用会与语记成稿一起保留最近 10 条。输入关键词可搜记录，用方向键选择，按回车粘回原 App；没有辅助功能权限时仍可复制后手动粘贴。可在设置里暂停系统记录、忽略指定 App 或清空历史。

剪贴板历史仅保存在本机。语记跳过已标记的敏感内容和部分密码管理器，但无法识别所有未标记的密码；复制敏感内容前可暂停收录。添加忽略应用后，未声明来源的系统复制也会跳过，避免把后台复制错认成前台应用。置顶只影响展示顺序，不会突破 10 条上限。语记运行时检测剪贴板变化，极快连续复制或应用未运行时的内容可能不会被记录。

## 在自己的 Mac 上，断网也能写

语音识别、翻译、改写和自定义技能都在本机运行。识别文本与剪贴板历史只保存在本机，不保留录音，也无需注册账号。

[下载语记](https://github.com/Paikchu/Yuji/releases/latest/download/Yuji-arm64.dmg)，把它拖进「应用程序」。首次打开时，按引导允许麦克风和辅助功能，下载约 3 GB 的离线模型。准备好后，打开一个输入框，按下 <kbd>Fn</kbd>，说出第一句话。

使用默认快捷键时，请在「系统设置 → 键盘」中，将「按下 🌐 键时」（或「按下 Fn 键时」）设为「不执行任何操作」，避免触发系统听写或表情面板。

语记的成稿与写入体验由 ASR100 验证，通用识别由 AISHELL-1 和 ASCEND 官方测试集评估。[v1.0.13 Benchmark 结果总报告](benchmark/2026-12-03-v1.0.13.md) · [Benchmark 复测与发布流程](benchmark/README.md) · [参数与效果对比](benchmark/COMPARISON.md) · [版本对比页](benchmark/index.html) · [Agent 评测指引](benchmark/AGENT-GUIDE.md)
