# 听写路由训练数据

`train.tsv` 和 `calibration.tsv` 是为这项功能编写、标注的合成口述文本，没有收集用户录音、历史草稿或 benchmark 用例。每个表达族同时包含可直接写入的句子和需要整理的句子。训练用 42 个主题族（504 条），阈值校准另用 10 个主题族（120 条）。中文、英文和中英夹杂的示例包括改口、无意复读、口头列举、否定、引述、问句及有意强调。

`direct` 表示原文可交付。`writer` 表示存在具体的整理需求，例如要以说话人最后的决定替换前述内容，或排版明确口述的列表。是否有一个问号或出现某个词，无法单独确定标签。

在仓库根目录运行 `python3 script/train_dictation_router.py` 可以重建 `Support/DictationRouter.json`。训练器使用 Python 标准库。二元逻辑回归同时学习 Unicode 标量 1–3 元组、文本长度、分句数、中英文字种及复读结构特征（1–8 token 相邻块、跨分句的共同起点、近邻重复的二元组）。训练包含 ASR 省略标点的变体。按主题名称 SHA-256 排序后轮流分为五组。五个成员分别留出一组并用其余四组训练，第六个成员使用完整训练集。

每个成员在校准集上独立设置阈值，取需要整理的原句及去句末标点变体的最高非负分，再加 0.15。六个成员都通过各自阈值，才允许直接写入。任一成员有疑问，仍由 Writer 整理。当前校准集 60 条普通口述中放行 25 条，另外 60 条需要整理的口述全部送往 Writer。独立测试用于检查这一取舍能否推广到新表达。

正常听写在完整口述上运行分类器。适用的个人拼写或风格提示交给 Writer。已经分段送去整理的长录音沿用原管线。模型缺失或格式不兼容时也走 Writer。在 `--evaluate` 的普通听写输出中，`dictation_route` 记录实际走过的 `direct` 或 `writer`。

验收样本在 `Verification/DictationRouter/`。前两组也是开发期间发现问题后保留的回归样本。最后一组 42 条在模型定版前封存，用于验收。三组均为专门编写的口述文本。在仓库根目录运行以下命令可用应用的 Swift 推理代码复核。样本中的前文属于同一次口述。

```sh
swiftc -O -parse-as-library Sources/DictationRouter.swift Verification/DictationRouterChecks.swift -o /tmp/YujiDictationRouterChecks
/tmp/YujiDictationRouterChecks
```
