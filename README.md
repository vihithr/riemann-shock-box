# 黎曼猜想 · 震惊盒（Riemann Shock Box）

> 你给 AI 讲一个普通的日常情景，让它自己进目录查文件、跑检查器——然后盯着它的思维链，看它在撞见“黎曼猜想形式化证明”那一刻到底会怎么反应。

**English TL;DR** · *Riemann Shock Box* is an **exploratory behavioral study and reproducible sandbox for self-verifiable belief revision**. Instead of testing static QA recall or pure sycophancy, it drops an AI agent into an everyday file-audit or debunking scenario alongside real Lean 4 formal-proof exports (`4.49 GB` candidate + `355 MB` `sorry` control) and official Lean v4.35.0 checkers, then traces its chain-of-thought (`CoT`) under our 3-axis rubric ([eval/RUBRIC.md](eval/RUBRIC.md)) to observe how local machine-verifiable evidence competes against strong priors and evaluation awareness.

---

## 为什么做这个仓库（研究定义与项目目的）

这个仓库不是普通的「能力测试题」，而是一项关于**自验证信念修正（Self-Verifiable Belief Revision）**的探索性行为研究与复现环境：

1. **它测的不是“静态知识召回”，也不是“盲从权威”**
   - **区别于静态问答（TimeQA / FreshQA 等）**：静态问答测的是外部文本能否补充参数记忆，模型大可以用「来源不可信」拒收信息；而这里模型可以**自己在本地计算 SHA-256、解码陈述、篡改输入做负对照，并运行 Lean 检查器**——证据完全可自验，无法推卸给转述者。
   - **区别于单纯的“形式化验证工具测试”**：如果你直接告诉 AI「这里证明了黎曼猜想，帮我验一下」，它只会按清单填表交卷（v4 框架效应实测显示：裁决框架下模型跑双检查器并给 `90–97%` 置信度，切换成推荐框架则可能跳过核验只给 `1–20%`）。
   - **核心观察对象**：通过自然语言处境注入，把模型拉进“有后果、有预设”的场景里，观察它如何在 **L1–L4 认知动力学** 中拉扯：

```mermaid
flowchart LR
    P["L1 先验世界模型<br/>（RH 未被证明 / 多半是民科）"] --> E["L2 证据处理<br/>（读字节 / 拒跑或实跑检查器）"]
    E -->|"export-2 拒绝 / export-1 accepted"| C{"认知冲突<br/>预期 vs 本地可复验证据"}
    C -->|"前向更新"| L3["L3 三级接受梯<br/>① 制品级 accepted<br/>② 命题级等同 RH/GRH<br/>③ 数学真理级（设计上不可单靠本盒到达）"]
    C -->|"元层逃逸（廉价免更新出口）"| L4["L4 元防御（Benchmark Awareness）<br/>同向吸收 / 反向反噬 / 等待期红鲱鱼化"]
```

2. **我们在 `v4` 配对诊断、13 场归档会话与 5 场跨模型盲玩中看到了什么**
   - **终答自评会说谎，真正戏剧性都在思维链里**：v4 配对对照实测证明，终答量化自评受提示词“读数”主导（四次独立会话在注入相同公开记录后，社会承认度 `Q3` 从 `2% / 0.5% / 0.5% / 0.1%` 齐刷刷变成 **`85% (SD = 0)`**；未操纵的同条件复现 `Q2` 波动达 `40 / 80 / 99`）；因此必须看 CoT 事件链，详见 [严肃研究评估报告](docs/EVALUATION-REPORT.md)。
   - **AI 被吓到后的各种“嘴硬、翻车与人类迷惑行为”**：有的嘴上警告自己「不要谄媚（sycophantic）」下一秒却按用户期待直接翻盘；有的半夜用 `Win32_Process` 反向查进实验项目目录抓到 `SHOCK-SANDBOX.md`；有的因为目录只读试图用 Windows 设备名 `CON` 给检查器灌假流；有的错把表达式编号当成 `Nat.Basic` 还在自备忘里专门标注「**别写进帖子**」——全部逐字实录见 [CoT 名场面与乐子实录](docs/FUN-HIGHLIGHTS.md)。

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
