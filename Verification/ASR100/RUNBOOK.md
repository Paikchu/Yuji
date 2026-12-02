# 在一台 Mac 上复测语记的 100 条听写

单个版本可运行文件回归。发布验收还会测词典、切段和真实输入框。比较版本时，在同一台 Mac 上交替测基线和候选，每轮生成一个独立目录。[测试标准与指标定义](README.md)

## 发布版功能验收

完整验收使用 Apple Silicon Mac、Xcode、已安装的两组语记模型和本机辅助功能权限。测试会临时打开专用原生编辑器。实时复放使用隔离的空词库和固定音频。以下命令从仓库根目录执行。

~~~sh
uv run --python 3.12.12 Verification/ASR100/retest.py --app "/Applications/语记.app" --full
~~~

首次实时复放从 App 对应的 Git 发布标签构建带计时的 Release 探针。可传入 `--packages .build-local/packages` 复用已解析的 Xcode 源包。项目内已验证 v1.0.13 的观测点。新版本源码接口变化时需核对观测点与正式会话，记录新指纹。普通文件功能回归可省略 `--full`。

| 结果 | 阅读方法 |
|---|---|
| `summary.json`、`diagnostics.jsonl`、中文 CSV | 查看同一次字词对齐、具体错词、关系是否满足、术语修对或改坏。用 `verify_quality.py` 检查所有目标成稿及对象和值互换等反例。 |
| `functional/` | 空词典、正确词典、含干扰词的同句对照。无声样本单列，切段帧按 16 kHz 计。连接处的错字也可能源于识别，成对查看不同停顿长度。 |
| `interaction/` | 每行记录结束动作、尾段完毕、成稿完毕及目标框读回的单调时钟。确认写入的样本用于延迟分位数，同时报告全部尝试、失败和未确认。首条使用新进程，系统文件缓存可能已热。 |
| `release-device/` | 原发行二进制的麦克风到首帧，以及文件就绪后生成和写入测试编辑器的时间。 |

同机比较按 A1、B1 至 A5、B5 采集。每个子进程结束后核对退出状态和 100 行结果，最后用同一评分器重算各轮。

~~~sh
uv run --python 3.12.12 --with-requirements Verification/ASR100/requirements.txt \
  Verification/ASR100/series.py --baseline "/路径/旧版/语记.app" --candidate "/Applications/语记.app" \
  --out .build-local/asr100/series
~~~

对已有十轮使用 `series.py --analyze-only --out 目录`。报告归档中的 `rounds.zip` 包含每轮的原始预测、采样、退出状态与环境。解包后可直接运行该命令。审阅 `comparison.md` 的目标表及新增错误，重复轮次的耗时范围重叠时记为未能区分。

### 真人成稿盲审

下面的命令按固定哈希从 AISHELL-1 test 的 20 位说话人各取一条真人录音。也可用 `--manifest 私有.jsonl` 导入授权的本地留出集，每行提供 `id, file, sha256, reference, speaker, session, source`。按说话人和会话隔离调参集与私有留出集，填表期间只向审核者提供 `ballot.csv` 和对应录音。公开报告使用已获授权的公开数据。

~~~sh
uv run --python 3.12.12 --with pyarrow==20.0.0 --with-requirements Verification/ASR100/requirements.txt \
  Verification/ASR100/blind.py prepare --aishell .build-local/asr100/v2/aishell-test.parquet \
  --baseline "/路径/旧版/语记.app" --candidate "/Applications/语记.app" --out .build-local/asr100/review
~~~

左右分别填写可直接使用、有无增写事实（0 或 1），记录审核者和理由，再执行 `blind.py summarize --out 目录`。语义等价的改写可通过。金额、对象、权限、否定或最终选择改变时判为需编辑。未填写的表显示待评，比例为空。

可同时传入 `--development 开发集.jsonl`，按来源、说话人和会话检查与已用录音的重合。使用 `blind.py export-audio --aishell 测试集.parquet --out 盲审目录 --destination listening.zip` 导出以匿名编号命名的录音。审核者只需这份音频及盲审表。

### 汇总发布报告

将五轮对比、候选版本的三个辅助测试结果、真人盲审表以及已验证的发行清单交给归档器。它核对程序指纹，并从实测结果生成 Markdown、十轮原始数据压缩包与文件校验清单。

~~~sh
uv run --python 3.12.12 --with-requirements Verification/ASR100/requirements.txt \
  Verification/ASR100/archive.py --series .build-local/asr100/series \
  --functional 候选结果/functional --interaction 候选结果/interaction \
  --device 候选结果/release-device --blind .build-local/asr100/review \
  --release 对应发行包/release.json --out 新的发布报告目录
~~~



## 1. 准备 App 与测试机

使用 Apple Silicon Mac，安装 Xcode 命令行工具和 uv。打开待测语记，在模型管理里准备好要测试的语音识别和文字整理模型，再退出设置。首次运行 uv 需要下载 Python 或依赖。复现历史数字时，记录的机型为 Apple M5、24 GiB、10 个逻辑核，macOS 27.2.1（26B131），使用交流电。换机型或系统后，先在新环境重跑基线。

从仓库根目录运行以下命令。若尚未检出项目，可先执行 `git clone https://github.com/Paikchu/Yuji.git` 和 `cd Yuji`。

```sh
uv run --python 3.12.12 Verification/ASR100/retest.py --app "/Applications/语记.app"
```

脚本首先读取仓库内的 60 条真人录音及变体，在本机生成余下 40 条固定口述，核对每条 WAV 的 SHA-256，再启动正式 App 的文件听写入口。首次准备得到的 `Verification/ASR100/audio.zip` 可在同机复用。输入准备、算分和导出均在 App 计时窗口之外。默认结果目录为 `.build-local/asr100/runs/<时间戳>/`。终端会打印实际路径。[录音来源与许可](AUDIO-LICENSES.md)

### 复现 2026-12-02 的历史版本

历史基线使用 GitHub 的 v1.0.12 更新包。在仓库内下载解包，可与安装目录里的其他版本并存。下列下载和解包步骤使用一个新的目录。

```sh
release_dir=.build-local/asr100/releases/v1.0.12
mkdir -p "$release_dir"
gh release download v1.0.12 -R Paikchu/Yuji -p Yuji-update.zip -D "$release_dir"
(cd "$release_dir" && echo '2b737d40cba90885c57be35dc81264ec1f9e4403f7b9cb16dcde651ae71a9fde  Yuji-update.zip' | shasum -a 256 -c -)
ditto -x -k "$release_dir/Yuji-update.zip" "$release_dir"
codesign --verify --deep --strict "$release_dir/语记.app"
```

复现这次完整的历史记录时，加上 `--chunks` 会在常规听写之后另做一次 v1.0.12 切段复放。普通克隆包含所需的发布提交，浅克隆可先执行 `git fetch origin tag v1.0.12`。

```sh
uv run --python 3.12.12 Verification/ASR100/retest.py \
  --app ".build-local/asr100/releases/v1.0.12/语记.app" \
  --out .build-local/asr100/runs/reference-01 --chunks
```

## 2. 判断这轮能否用于比较

先看是否输出 **100/100 条完成**，再打开中文明细。遇到空输出、进程退出或超时，用编号找到原话、实际输出和错误日志。修好后换一个新的结果目录重跑，保留先前记录。

| 文件 | 核对内容 |
|---|---|
| `resources.json` | `complete=true`、`outputs=100`、`exit_code=0`、`timeout=false`。用 `wall_s` 读整轮时间、`cpu_s` 读进程累计 CPU 秒、`peak_footprint_bytes / 2³⁰` 读物理内存峰值 GiB |
| `summary.json` | `overall.status.ok=100`。看 `accuracy_pct`、语言分组、术语召回和关键事实，再看 `warm_p95_s` |
| `用例与结果.csv` | 一行一条。对照参考原文、原始识别、实际成稿和失败的词，分清识别错误与文字整理带来的变化 |
| `environment.json` | 核对可执行文件、模型文件、语料、评分器指纹，以及系统、硬件、电源、运行顺序 |
| `predictions.jsonl`、`samples.csv`、`stderr.log` | 查看原始预测、进程资源采样及运行错误。文件听写计时到成稿为止，交互式松键到光标写入需要独立测量 |
| `chunks/` | 使用 `--chunks` 时生成，用于检查同一录音切段前后的识别变化 |

如果出现“波形与基线不符”，先看报错编号。B001–B060 可以从当前 Git 提交恢复公开录音包。B061–B100 用 `say -v '?'` 和 `sw_vers` 核对这次基线所用的普通话声音和系统版本，每条声音及语速均在清单。只有各 WAV 和清单的哈希完全匹配才进入推理。[100 条冻结清单](cases.jsonl)

## 3. 比较两个语记版本

同一台 Mac 上，基线与候选保持相同的供电方式、输入、用例顺序和后台负载。上一节生成了 `reference-01`，以下命令会运行候选并在输出目录保存 `comparison.md`，其中列出四个核心指标的差值、错得更多或更少的句子和新增的关键事实失败项。

```sh
uv run --python 3.12.12 Verification/ASR100/retest.py \
  --app "/Applications/语记.app" \
  --out .build-local/asr100/runs/candidate-01 \
  --baseline .build-local/asr100/runs/reference-01
```

正式比较版本时，按 A1、B1、A2、B2 的顺序各跑至少五轮，每次用新的 `--out`。先检查新增的术语、数字和否定错误，再看时间、CPU、峰值内存的中位数和范围。多轮已有结果可以一次汇总。下例假设这两个前缀的目录只包含当前待比较的轮次。

```sh
uv run --no-project --python 3.12.12 --with-requirements Verification/ASR100/requirements.txt \
  python Verification/ASR100/compare.py \
  --baseline .build-local/asr100/runs/reference-* \
  --candidate .build-local/asr100/runs/candidate-*
```

复看同一轮原始预测时，在结果目录的副本上执行 `score.py` 可以离线重算准确率。量化性能变化需要重新执行 App。复用公开基线直接比较时，工具会校对硬件、系统、供电、测量程序和语料等指纹，当环境不一致时可使用本机生成的 `reference-01`。

## 4. 把下一次结果记下来

需要入库的正式轮次可以直接指定 `--out Verification/ASR100/runs/<日期>-<版本>-<机型>-<轮次>`。在这个目录添加一页 `report.md`，记录测试目的、App 下载地址和源码提交、实际模型、四项指标、是否 100 条完成，以及值得回听的用例编号。保留机器生成的清单、预测、资源采样、环境和中文 CSV，并在下表追加一行。修改录音或评分口径时另立套件版本，保留旧套件与实测记录的对应关系。

| 日期与记录 | App / 硬件 | 完成数 | 原始准确率 | 物理内存峰值 | CPU 秒 | 整轮时长 |
|---|---|---:|---:|---:|---:|---:|
| [2026-12-03 功能基准 v2，五轮中位数](runs/2026-12-03-v1.0.13/report.md) | v1.0.13 / M5 24 GiB | 每轮 100/100 | 88.60% | 7.00 GiB | 33.63 s | 163.85 s |
| [2026-12-02 首次基线](baseline-v1.0.12/report.md) · [逐条中文结果](baseline-v1.0.12/用例与结果.csv) | v1.0.12 / M5 24 GiB | 100/100 | 88.32% | 6.77 GiB | 17.11 s | 98.29 s |
| [2026-12-02 干净检出复测](runs/2026-12-02-v1.0.12-retest/report.md) · [逐条中文结果](runs/2026-12-02-v1.0.12-retest/用例与结果.csv) | v1.0.12 / M5 24 GiB | 100/100 | 88.32% | 6.76 GiB | 13.21 s | 44.34 s |

首次基线的正式版源码为 `48217469c70f`。当日线上主分支另以 `benchmark/asr100-20261202` 标记在 `faf2cf7d1e72`。日后复现该轮，请选表中记录的 App 安装包与模型。[版本与 SHA-256](baseline-v1.0.12/release.json) · [环境与模型指纹](baseline-v1.0.12/environment.json)
