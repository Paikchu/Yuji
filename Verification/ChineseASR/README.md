# 公共中文语音识别基准

语记的通用识别使用第三方测试集和公开评分代码。这份报告衡量已发布 App 在空词典、只输出原始识别的条件下听对了多少内容。成稿、词典和输入框交付另由 ASR100 评估。[本次完整测试报告](runs/2026-12-03-v1.0.13/report.md) · [语记功能回归](../ASR100/README.md)

| 公开测试集 | 测试范围 | 评分 |
|---|---|---|
| AISHELL-1 test | 全部 7,176 段，20 位说话人。安静室内普通话朗读。使用 Hugging Face Open ASR Leaderboard 提供的官方 test 分割 Parquet 镜像 | 采用固定提交的 WeNet `compute-wer.py` 的 `characterize` 和 `normalize`（默认不区分大小写），以总编辑数除以总参考单元数计算 CER。 |
| ASCEND test | 全部 1,315 段，自发对话，包含中文、英文和混说。所选官方 test 涵盖两位说话人 | 使用作者的 `CHARS_TO_IGNORE`、小写化和两种分词函数，报告混合字词错误率 MER 与字符错误率 CER。按参考单元数加权，另报语言和说话人分项。 |

两侧使用相同的参考和预测归一化，空预测按全部删除计错。每个输出批次检查编号、顺序、行数。ASCEND 的 35 条原音也出现在语记的功能回归集中，报告保留整个官方分割及其真实分母。公开集是否进入某个模型的预训练，需由模型提供方说明。[AISHELL-1 与 Apache 2.0 许可](https://www.openslr.org/33/) · [AISHELL-1 测试集镜像说明](https://huggingface.co/datasets/hf-audio/open-asr-leaderboard-multilingual-datasets) · [ASCEND 数据和 CC BY-SA 4.0 许可](https://huggingface.co/datasets/CAiRE/ASCEND)

## 复测

需要 Apple Silicon、已安装模型的语记及 uv。首次运行会下载并核对数据文件和评分程序，两个语料文件合计约 1.24 GB。音频分批从 Parquet 读取，原始 WAV 只在本批次的临时目录中存在。每批原子写入，重跑同一命令可继续。程序核对引擎、模型、数据与评分器指纹。

~~~sh
for dataset in ascend aishell; do
  uv run Verification/ChineseASR/run.py --set "$dataset" \
    --app "/Applications/语记.app" --cache .build-local/chinese-asr \
    --out ".build-local/chinese-asr/results/yuji-$dataset"
done
~~~

外部参照使用多语言 Whisper base 及 whisper.cpp。按固定哈希从每个“说话人 × 语言”组选最多 8 段，公开整套语记预测中有对应的 `anchor` 切片。两个引擎的参照结果使用完全相同的录音、评分程序与分母。Whisper 语言参数为 `auto`，双方均不提供词典。运行器逐项保存正确分母、空输出和真实预测。

~~~sh
curl -fL --retry 3 \
  https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-base.bin \
  -o .build-local/chinese-asr/ggml-base.bin
for dataset in ascend aishell; do
  uv run Verification/ChineseASR/run.py --set "$dataset" --anchor-only \
    --whisper-model .build-local/chinese-asr/ggml-base.bin --cache .build-local/chinese-asr \
    --out ".build-local/chinese-asr/results/whisper-$dataset"
done
~~~

每条预测含上游编号、说话人、参考、原始输出、时长、错误数及分母。归档压缩这些文本记录，音频按原作者许可从数据源取得。ASCEND 转写保留作者 CAiRE / HKUST 的署名和 CC BY-SA 4.0 许可。AISHELL-1 由 Beijing Shell Shell Technology 提供。公开评分采用作者的分词和计数方法，报告分数属于本机运行。[ASCEND 评分代码](https://github.com/HLTCHKUST/ASCEND/blob/8c50c2e2c65f8555eb1d7655310dd585dc1f6710/utils.py) · [WeNet 评分代码](https://github.com/wenet-e2e/wenet/blob/be6ad97fdb512589df113042f7ff3a29d392fb38/tools/compute-wer.py)

四个结果目录齐备后，可用以下命令逐条复核预测与官方参考，独立运行 WeNet 命令行，并生成含两个完整测试集和两个配对参照结果的报告。示例使用本次已验证的发行包指纹。

~~~sh
uv run Verification/ChineseASR/archive.py --runs .build-local/chinese-asr/results \
  --cache .build-local/chinese-asr --release Verification/ASR100/runs/2026-12-03-v1.0.13/release.json \
  --whisper-version "whisper.cpp 1.9.1" --out .build-local/chinese-asr/report/2026-12-03-v1.0.13
~~~
