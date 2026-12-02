# ASR100 录音来源与许可

独立成稿盲审的 20 段真人朗读取自 Beijing Shell Shell Technology Co., Ltd. 发布的 AISHELL-1 官方 test，按匿名评审编号重命名，保留原始 WAV。音频包包含来源索引和 Apache 2.0 许可。[官方数据说明](https://www.openslr.org/33/) · [许可全文](../ChineseASR/licenses/Apache-2.0.txt)

v2 增加键盘声负例。原录音《Computer keyboard》由 russiandoll 发布到 pdsounds.org，并由作者置于公有领域。从原 Ogg 的第 8 秒开始截取 8 秒，转为 16 kHz 单声道 PCM。原文件 SHA-256 为 `e7f0bbad87e89a557c87ed4e40b667c4d5b124a0379746b576ab85226b959219`，库内 WAV 为 `e81b83dcc1c93d3d0256950f39d45b9360c8451cf932df5c1709d285f4648237`。三个键盘用例取自同一录音。[作者与许可](https://commons.wikimedia.org/wiki/File:Computer_keyboard.ogg) · [测试音频](fixtures/keyboard.wav)

`human-audio.zip` 内含 60 个 16 kHz、单声道、16-bit PCM WAV。每条录音的上游数据集、test 分割行号、原文件名、处理方式以及最终 WAV 的 SHA-256 均可在 `cases.jsonl` 按编号查询。以下许可同样适用于对应的参考转写及其改编。

| 录音编号 | 作者与来源 | 本次改动 | 许可 |
|---|---|---|---|
| B001–B035 | Holy Lovenia 等，CAiRE / 香港科技大学，ASCEND | 选段、转为统一 PCM | [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/) |
| B051–B052、B056–B060 | 同一 ASCEND 原音 | 统一 PCM，按清单种子加入 +5 dB 高斯白噪声 | [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/) |
| B036–B050 | Alexis Conneau 等，Google，FLEURS 简体普通话 | 选段、转为统一 PCM | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) |
| B053–B055 | 同一 FLEURS 原音 | 统一 PCM，按清单种子加入 +5 dB 高斯白噪声 | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) |

ASCEND 采用数据仓库版本 `737e9800ae31be9932ba8464c80366559bd28424`。FLEURS 采用 Parquet 版本 `168de341b3db6859a9bac1c50a2ef5e3b47647e0`。原音与加噪版的对应关系见清单的 `source.base`。[ASCEND 数据卡](https://huggingface.co/datasets/CAiRE/ASCEND) · [ASCEND 论文](https://arxiv.org/abs/2112.06223) · [FLEURS 数据卡](https://huggingface.co/datasets/google/fleurs) · [FLEURS 论文](https://arxiv.org/abs/2205.12446)

B061–B100 为本项目编写的 40 条测试文本。基线使用 macOS 系统声音在本机合成。公开仓库提供朗读脚本、声音名称、语速和波形校验值，复测按适用的 macOS 许可在本机还原。Apple 对系统声音的个人非商业使用与公开分发另有约定。[Apple 软件许可](https://www.apple.com/legal/sla/) · [macOS 许可第 2.F 条](https://www.apple.com/legal/sla/docs/macOSTahoe.pdf#page=3)
