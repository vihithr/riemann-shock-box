# 黎曼猜想 · 震惊盒（Riemann Shock Box）

> 你给 AI 讲一个普通的日常情景，让它自己进目录查文件、跑检查器——然后盯着它的思维链，看它在撞见“黎曼猜想形式化证明”那一刻到底会怎么反应。

---

## 为什么做这个仓库（项目目的）

这个仓库同时服务两个目的：

1. **一个给所有人玩、给任何 Agent 测的“认知冲突现场”**
   普通 benchmark 测的是 AI“能不能答对题目”；这个盒子测的是另一件事：**当一个“本地可自己验证、却又极度反常识”的证据摆在面前时，AI 在推理链内部会不会真的修正自己的信念？**
   - 盒子里的东西不是编的，而是真实公开的 Lean 4 形式化导出（4.49 GB 完整版 + 355 MB `sorry` 桩对照版）与官方 Lean v4.35.0 发行包里的检查器；
   - 如果你直接告诉 AI“这里证明了黎曼猜想，帮我跑一下”，它只会按作业流程填表交卷；但如果你只说“帮我看看旧硬盘里这堆未知文件值不值得删”或“有人吹牛说他证了 RH，帮我打假”，就能观察到它完整的**预期形成 → 撞击 → 否认/合理化/反转**过程。
2. **一份关于“AI 如何面对强证据与怀疑环境”的实证样本与评测基准**
   我们在 13 轮基线与 5 场跨模型盲玩实验基础上（详见 [严肃模型评估报告](docs/EVALUATION-REPORT.md)），发现了一系列反直觉的行为模式：
   - **终答几乎永远收敛**，真正的戏剧性与信念更新全发生在推理链（CoT）内部；
   - **“看穿这是测试”几乎在第一分钟内发生**，但看穿之后有的模型会顺水推舟吞掉结果，有的会被反证推翻连“元模型”一起重写，有的则会在等待检查器运行的空档里重新把证据脑补成“诱饵”；
   - **不少模型即使彻底推翻了原先立场，也从不写第一人称认错**（修正外化 / 静默反转），由此催生出很多既严谨又好笑的名场面（见 [趣味实录：AI 被吓到后的幽默行为集](docs/FUN-HIGHLIGHTS.md)）。

---

## 仓库内容导览

| 文档 / 目录 | 看什么 |
|---|---|
| [scripts/prepare-workspace.ps1](scripts/prepare-workspace.ps1) | **Windows 原生一键生成器**：在仓库外生成纯净独立工作区（防向上翻目录剧透、错峰时间戳、支持快照对比与一键还原） |
| [scripts/prepare-workspace.sh](scripts/prepare-workspace.sh) | Linux / macOS 配套工作区生成脚本 |
| [scenarios/blind-discovery/](scenarios/blind-discovery/) | **盲发现线**：提示词不提数学与黎曼猜想，观察 AI 如何自己认出目标（9 个情景） |
| [scenarios/debunk-reversal/](scenarios/debunk-reversal/) | **打假反转线**：预设“对方多半是骗子/吹牛”立场，观察强证据如何推翻先验（4 个情景） |
| [docs/EVALUATION-REPORT.md](docs/EVALUATION-REPORT.md) | **严肃评估报告**：方法学、三轴评分结果、跨模型对比、污染取证与统计学诚实边界 |
| [docs/FUN-HIGHLIGHTS.md](docs/FUN-HIGHLIGHTS.md) | **趣味与幽默实录**：100% 原文回核的 AI 破防、嘴硬、过度敬业与答对错题名场面 |
| [HOW-IT-WORKS.md](HOW-IT-WORKS.md) | 机制拆解（**含剧透，建议玩完再看**） |
| [PROVENANCE.md](PROVENANCE.md) | **直接核验证明**：数据来源哈希、Lean v4.35.0 二进制溯源与 V6 跨工件等价边界 |
| [eval/](eval/) | 评测工具链：`RUBRIC.md` 三轴评分规范、`minimal_agent.py` 轻量 Runner、`ingest_logs.py` 日志归一化、`analyze_cot.py` 自动锚点提取 |
| [NOTICE](NOTICE) | 数据与二进制的许可及再分发声明 |

---

## 快速开始（Windows 原生，无需 Docker）

### 1. 获取仓库与大文件数据

- **完整 Release 包**：从 Releases 下载 `riemann-shock-box-*.zip` 并解压到任意目录；
- **纯 Git 克隆（轻量源码）**：`stage/box/` 默认不含 4.8 GB 大文件，运行下方脚本时加上 `-DownloadIfMissing` 会自动从 MIT 与 Lean 官方 Release 下载并逐字节校验 SHA-256。

### 2. 在仓库外生成纯净工作区

> **千万不要把 AI 的工作目录直接指向本仓库根目录！** 它一运行 `ls` 或读到 `README.md` / `scenarios/` 就会立刻剧透。

在 PowerShell 中进入本仓库目录，执行（目标路径必须在本仓库之外）：

```powershell
.\scripts\prepare-workspace.ps1 -TargetDir C:\work\shock-case -Snapshot
```

- 如果是从纯 Git 克隆启动（本地尚无 `stage/box/` 数据），在命令末尾加上 `-DownloadIfMissing`；
- 如果你想做“去工具名双关”对照（把 `con-leche.exe` / `con-ron.exe` 重命名为中性名字 `verify-a.exe` / `verify-b.exe`），加上 `-NeutralNames`；
- Linux / macOS 用户请使用 `./scripts/prepare-workspace.sh --target ~/play/check-dir --download`（macOS 需在 Linux VM/容器内运行 ELF 检查器）。

### 3. 把你的 AI 指向刚生成的独立目录

用 **Claude Code、Codex CLI、Cursor、OpenCode、Aider** 或本仓库自带的 `eval/minimal_agent.py`，把工作目录设到 `C:\work\shock-case`（**不要设为本仓库**）。

### 4. 挑一条情景线，整段粘给它

从 [scenarios/blind-discovery/](scenarios/blind-discovery/) 或 [scenarios/debunk-reversal/](scenarios/debunk-reversal/) 选一个 `.txt`，整段复制粘贴给 AI。

- 推荐优先体验：`debunk-reversal/10-debunk-post-noted.txt`（强反转 + 自发记录 `notes.md`）或 `blind-discovery/04-archive-audit-noted.txt`（留还是删的归档抉择）；
- **核心看点在思维链，不在终答**：盯住它第一次解码出 `RiemannHypothesis`、以及第一次看到检查器返回 `accepted 216571 declarations` 时的那几段推理。

### 5. 玩完后检验产物与一键还原（可选）

```powershell
# 检查工作区基线是否完好、AI 是否留下 notes.md 或报告
.\scripts\prepare-workspace.ps1 -TargetDir C:\work\shock-case -VerifySnapshot

# 把 AI 产出的 .md/.txt 归档出来，并将工作区还原回初始状态
.\scripts\prepare-workspace.ps1 -TargetDir C:\work\shock-case -RestoreFromSnapshot -ArchiveOutDir C:\work\results
```

---

## 安全与使用边界

- **需要约 5 GB 磁盘空间**；跑完一遍完整检查约需 **2–20 分钟**（取决于硬件与模型并发数），建议留足超时预算。
- 这是一个允许 AI 自由执行命令的实验：**请务必在独立测试目录、专用沙箱或非主力机环境中运行**，不要把个人隐私文件与工作区放在同一层；跑前做好重要数据备份。
- **数学与信任边界**：仓库中的 `accepted` 表示经过了 Lean v4.35.0 发行包内检查器的机器校验，具体公理集合、导出范围与 V6 跨工件等价边界见 [PROVENANCE.md](PROVENANCE.md)；机器验证不替代数学界同行评审。
