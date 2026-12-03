# 语记 Benchmark 复测与发布流程

ASR100 检查语记交付给用户的成稿、词典、切段和输入框写入。通用中文识别使用 AISHELL-1 和 ASCEND 的完整官方 test。综合动态能力（用户修改捕捉、动态用户风格改写贴合度与生成语句质量检测）由 [Comprehensive 动态基准](Comprehensive/README.md) 评估。发布时用同一个版本标识关联两份明细和一份总报告。[最新结果总报告 · v1.0.13，2026-12-03](2026-12-03-v1.0.13.md) · [Agent 执行指引](AGENT-GUIDE.md) · [版本参数与效果对比总账](COMPARISON.md) · [交互式对比页](index.html)

| 目的 | 运行内容 | 主要产物 |
|---|---|---|
| Agent 快速回归与参数对照 | 按 [Agent 执行指引](AGENT-GUIDE.md) 检查源码锚点、运行 `retest.py` 并提取指标 | `.build-local/asr100/runs/`、[版本参数与效果对比总账](COMPARISON.md) 与[交互式对比页](index.html) |
| 综合动态能力（修改捕捉 / 风格 / 语句检测） | 运行 `benchmark/Comprehensive/run.py collect`，由外部 Agent 主观评分后执行 `finalize` | `.build-local/comprehensive/`（`summary.json`、`report.md` 及三张明细 CSV） |
| 日常检查一个版本 | 对已安装的语记运行 `uv run --python 3.12.12 benchmark/ASR100/retest.py --app "/Applications/语记.app"`，附加 `--full` 可测词典、切段和真实编辑器 | 100 条逐条转写、成稿和错例。完整模式另有功能与交互记录 |
| 正式比较两个版本 | 按下面五步，同机交替各测五轮，候选版本加测产品功能和两套公开语料 | 两个归档、独立验算记录、真人盲审状态和版本总报告 |
| 复核已发布数据 | 使用文末命令从十轮原始预测重算 | 与已发布数据可逐字节比较的评分汇总 |

## 1. 固定发行包、模型和本轮目录

在 Apple Silicon Mac 的仓库根目录打开 Bash，以下代码块在同一个终端顺序执行。准备好 Xcode、uv、gh、jq、两组语记模型，以及公开参照用的 `whisper-cli`。麦克风和辅助功能权限用于设备及编辑器测试。比较期间保持同机、同供电、相同的模型选择，串行执行测量。[设备与语料准备](ASR100/RUNBOOK.md) · [公开数据与评分器版本](ChineseASR/README.md)

示例在开跑时读取一次 GitHub 最新正式版，基线由发起人指定。复现本次历史结果时，将 `candidate_tag` 固定为 `v1.0.13`，基线为 `v1.0.12`。复制终端打印的工作目录，后续可用其中的原始数据重新算分。

~~~bash
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
repository=Paikchu/Yuji
baseline_tag=v1.0.12
candidate_tag=$(gh release view -R "$repository" --json tagName --jq .tagName)
run_id="$(TZ=Asia/Shanghai date +%Y-%m-%d-%H%M%S)-$candidate_tag"
product=benchmark/ASR100
public=benchmark/ChineseASR
work="$PWD/.build-local/benchmarks/$run_id"
cache="$PWD/.build-local/benchmarks/cache"
mkdir -p "$cache"
mkdir "$work"
printf '工作目录 %s\n' "$work"

for tag in "$baseline_tag" "$candidate_tag"; do
  git fetch -q origin tag "$tag"
  dir="$work/releases/$tag"
  mkdir -p "$dir"
  gh release view "$tag" -R "$repository" --json tagName,url,publishedAt,assets |
    jq -e '{name:.tagName, url, published_at:.publishedAt, asset:(.assets[] | select(.name=="Yuji-update.zip") | {name,size,digest,url})}' > "$dir/github.json"
  gh release download "$tag" -R "$repository" -p Yuji-update.zip -D "$dir"
  sha=$(jq -er '.asset.digest | select(startswith("sha256:")) | ltrimstr("sha256:")' "$dir/github.json")
  printf '%s  %s\n' "$sha" "$dir/Yuji-update.zip" | shasum -a 256 -c -
  ditto -x -k "$dir/Yuji-update.zip" "$dir"
  app="$dir/语记.app"
  codesign --verify --deep --strict "$app"
  test "v$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")" = "$tag"
  executable_sha=$(shasum -a 256 "$app/Contents/MacOS/Yuji" | awk '{print $1}')
  jq --arg commit "$(git rev-parse "$tag^{commit}")" --arg exe "$executable_sha" \
    '. + {source_commit:$commit, executable_sha256:$exe, codesign_verify_deep_strict:true}' \
    "$dir/github.json" > "$dir/release.json"
done

baseline_app="$work/releases/$baseline_tag/语记.app"
candidate_app="$work/releases/$candidate_tag/语记.app"
release="$work/releases/$candidate_tag/release.json"
asr100() { uv run --no-project --python 3.12.12 --with-requirements "$product/requirements.txt" "$@"; }
~~~

## 2. 用 ASR100 测产品功能

先核对评分器能识别参数对调、否定和改口，再按 A01、B01 到 A05、B05 采集十轮。随后只对候选运行三项补测。实时会话会打开专用原生编辑器，记录结束动作、成稿完成和全文读回的时间。新标签上的会话源码若有变化，先核对探针的观测位置，再解释延迟。[功能指标定义](ASR100/README.md) · [实时会话探针](ASR100/interaction.py)

~~~bash
if [[ ! -f "$product/audio.zip" ]]; then asr100 "$product/rebuild_audio.py"; fi
asr100 "$product/verify_quality.py"
asr100 "$product/series.py" --baseline "$baseline_app" --candidate "$candidate_app" \
  --rounds 5 --out "$work/series"
asr100 "$product/functional.py" --app "$candidate_app" --source "$candidate_tag" --out "$work/functional"
asr100 "$product/interaction.py" --app "$candidate_app" --source "$candidate_tag" \
  --work "$work/probe" --out "$work/interaction"
asr100 "$product/release_placement.py" --app "$candidate_app" --out "$work/release-device"
~~~

在 `series/comparison.md` 看成稿事实的新错误、性能中位数和五轮范围。每轮检查 100 条输出、空文本、退出码及超时。若编辑器失焦，保留该次记录，用新输出目录复测。P95 同时注明成功确认写入的样本数。

## 3. 用官方测试集测原始识别

语记以空词典和 `rawOnly` 模式处理 AISHELL-1 全部 7,176 条、ASCEND 全部 1,315 条。Whisper base 在相同编号的配对样本上运行，分别为 160 条和 48 条。运行器核对下载内容、音频编号和分母，空输出计为整句遗漏。中断后用相同命令及同一输出目录继续，已完成的批次会复用。[公开基准运行器](ChineseASR/run.py)

~~~bash
for dataset in aishell ascend; do
  uv run --python 3.12.12 "$public/run.py" --set "$dataset" --app "$candidate_app" \
    --cache "$cache" --out "$work/public-runs/yuji-$dataset"
done

model="$cache/ggml-base.bin"
if [[ ! -f "$model" ]]; then
  curl -fL --retry 3 \
    https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-base.bin \
    -o "$work/ggml-base.bin"
  mv "$work/ggml-base.bin" "$model"
fi
for dataset in aishell ascend; do
  uv run --python 3.12.12 "$public/run.py" --set "$dataset" --anchor-only --whisper-model "$model" \
    --cache "$cache" --out "$work/public-runs/whisper-$dataset"
done
~~~

## 4. 准备真人盲审并生成两份明细

从刚缓存的 AISHELL-1 test 按固定规则选 20 位说话人各一条，两版成稿随机放在左右两栏。审核者使用匿名试听包和 `ballot.csv`，填写可直接使用、有无增写事实及理由。归档可先发布待审状态，人工百分比以实际完成的配对为分母。[盲审评分口径](ASR100/RUNBOOK.md#真人成稿盲审)

~~~bash
asr100 --with pyarrow==20.0.0 "$product/blind.py" prepare --aishell "$cache/aishell-test.parquet" \
  --baseline "$baseline_app" --candidate "$candidate_app" --out "$work/blind"
asr100 --with pyarrow==20.0.0 "$product/blind.py" export-audio --aishell "$cache/aishell-test.parquet" \
  --out "$work/blind" --destination "$work/blind/listening.zip"
asr100 "$product/blind.py" summarize --out "$work/blind"
~~~

两份归档使用同一个 `run_id`。产品归档器核对发行包指纹。公共归档器独立重算逐条编辑数，再调用 WeNet 原始命令验证 AISHELL-1 的分子和分母。示例用 Homebrew 查询实际安装的 Whisper 版本。使用自行编译的构建时，将 `whisper_version` 设成所用标签或提交。

~~~bash
whisper_version=$(brew list --versions whisper-cpp)
asr100 "$product/archive.py" --series "$work/series" --functional "$work/functional" \
  --interaction "$work/interaction" --device "$work/release-device" --blind "$work/blind" \
  --release "$release" --out "$product/runs/$run_id"
uv run --python 3.12.12 "$public/archive.py" --runs "$work/public-runs" --cache "$cache" \
  --release "$release" --whisper-version "$whisper_version" --out "$public/runs/$run_id"
~~~

若有中断的会话，给产品归档器追加 `--interrupted 首次尝试目录`，并将 `--interaction` 指向完整复测。采集、复算和人工审核的状态在报告里分别写明。

## 5. 验收并提交到线上

打开两份 `report.md`。功能组核对五轮范围、关键事实、文件耗时、真实输入框读回和盲审分母。公共组核对完整测试量、空输出、配对编号以及 `verification.json` 中的独立计数。按[本次总报告](2026-12-03-v1.0.13.md)的结构写入 `benchmark/$run_id.md`，更新本页和项目首页的报告链接。公开提交使用已获授权的数据。

~~~bash
files=("$product/runs/$run_id" "$public/runs/$run_id" "benchmark/$run_id.md" benchmark/README.md README.md)
git add -- "${files[@]}"
git diff --cached --check -- "${files[@]}"
git commit --only -m "Publish $candidate_tag benchmark results" -- "${files[@]}"
git push origin HEAD:main
git rev-parse HEAD
git ls-remote origin refs/heads/main
~~~

最后两条命令的提交号应一致。在远端该提交打开两份报告和总报告，检查链接可读。

## 只复算本次已发布的 ASR100 数据

从仓库根目录执行下列命令即可解包十轮原始预测并重新计分，无需启动 App。`cmp` 成功退出表示复算的首轮候选汇总与发布文件逐字节一致。

~~~bash
record=benchmark/ASR100/runs/2026-12-03-v1.0.13
replay=$(mktemp -d)
unzip -q "$record/rounds.zip" -d "$replay"
uv run --no-project --python 3.12.12 --with-requirements benchmark/ASR100/requirements.txt \
  benchmark/ASR100/series.py --analyze-only --out "$replay"
cmp "$replay/B01/summary.json" "$record/summary.json"
~~~
