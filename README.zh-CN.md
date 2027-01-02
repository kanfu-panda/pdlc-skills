# pdlc-skills

**[English](./README.md)** · **中文**

[![CI](https://github.com/kanfu-panda/pdlc-skills/actions/workflows/ci.yml/badge.svg)](https://github.com/kanfu-panda/pdlc-skills/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](./LICENSE)
[![Version](https://img.shields.io/github/v/release/kanfu-panda/pdlc-skills?label=version&color=blue)](./CHANGELOG.md)
[![GitHub stars](https://img.shields.io/github/stars/kanfu-panda/pdlc-skills?style=social)](https://github.com/kanfu-panda/pdlc-skills/stargazers)
[![Claude Code](https://img.shields.io/badge/Claude%20Code-plugin-orange)](https://docs.anthropic.com/)
[![Agent Skills](https://img.shields.io/badge/Agent%20Skills-Codex%20%C2%B7%20Copilot%20%C2%B7%20Cursor%20%C2%B7%20Gemini%20CLI-green)](https://agentskills.io/specification)

**pdlc-skills 是给 AI 编程助手用的开发流程插件：带着 AI 从需求、设计、测试、实现、评审一路走到发布，每一步都留下能查的文件，检查没过就不往下走。**

> AI 说「做好了」不算，命令的退出码说了算。

AI 写代码很快，但常常跳过需求和测试，说「测试都过了」其实没跑，换个会话就忘了做到哪。pdlc-skills 把一个功能从需求到上线的完整过程（PDLC，Product Development Life Cycle，产品开发生命周期）拆成一个个命令：写需求文档、做技术设计、先写会失败的测试、写实现、代码评审、发布、部署、复盘。需求和设计定下来以后，中间「写测试 → 写实现 → 评审」这一段可以交给 AI [无人值守地跑完](#自主收敛loop-工程)，几个功能还能同时推进。

在 [Claude Code](https://docs.anthropic.com/) 里是插件；Codex、GitHub Copilot 等支持 [Agent Skills 标准](https://agentskills.io/specification)的工具也能装，各工具实测到什么程度见[多平台](#多平台其它-ai-编程工具)。

---

## 一眼看效果

![两个功能交给循环无人值守跑：一个收敛到待发布，一个因需求与设计矛盾停下等人](docs/assets/demo.zh-CN.gif)

两个功能的需求和设计已经写好，交给 `bin/pdlc-loop.sh` 并行跑。每一步都是一次全新的 `claude -p` 调用：

- **A（满减券）**：写测试 → 实现 → 评审，三步收敛到「评审通过、待发布」。每一步过没过，看的是测试和 lint 命令的退出码，最后那行 `checks` 就是证据。演示项目没配覆盖率命令，所以 `coverage_pass` 是 `null`：判不出，不算通过
- **B（积分抵扣）**：AI 在写测试前发现需求写的是「最多抵 50%」、设计写的是「可以整单抵扣」，没有自己挑一个，而是停下交给人
- 发布永远由人做：收敛的功能停在 `/pdlc-ship` 之前

这是一次真实运行的输出，动图里按时间压缩回放（原本约 96 秒），本机路径换成了 `~/shop-demo`，并去掉了本地调试插件时才有的一行插件路径。演示项目、录下来的输出和重录方法都在 [`docs/assets/demo/`](docs/assets/demo/)。

---

## 快速开始

```bash
curl -fsSL https://raw.githubusercontent.com/kanfu-panda/pdlc-skills/main/install.sh | bash -s -- --global
```

重启 Claude Code，然后：

```text
/pdlc-feature 给登录加验证码     # 做一个功能
/pdlc-fix 分页器在 0 条时崩溃     # 修一个 bug
/pdlc-fix /tmp/app.log             # 从线上日志里的报错堆栈定位再修
/pdlc-status                     # 看每个功能走到哪一步
/pdlc-status --branches          # 看同事在别的分支上推到哪一步（先 git fetch）
/pdlc-loop-run <功能ID>          # 需求和设计写好后，让 AI 自己跑完测试 → 实现 → 评审
/pdlc-help 接口偶发超时           # 不知道用哪个命令时
```

用的不是 Claude Code？见[多平台](#多平台其它-ai-编程工具)，同样一条命令装上。

---

## 能用它做什么

| 场景 | 在 Claude Code 里说一句 | 你会得到 |
|---|---|---|
| 从需求到评审做完一个功能 | `/pdlc-feature 给登录加手机号验证` | PRD、设计、红灯测试、实现、评审记录全部落盘；测试过没过看退出码，不看 AI 的自述 |
| 修 bug | `/pdlc-fix 分页器在 0 条时崩溃` | 先写能复现的测试再修，留一份缺陷记录 |
| 需求定了，让 AI 自己做完 | `/pdlc-loop-run <功能ID>`；几个并行用终端里的 `pdlc-loop.sh`（见[自主收敛](#自主收敛loop-工程)） | 无人值守走完测试 → 实现 → 评审，停在「评审通过、待发布」；失败、卡住、超预算即停，绝不自动发布 |
| 老项目接入 | `/pdlc-adopt scan`，再 `/pdlc-adopt init` | 健康检查报告（SQL 拼接、硬编码密码等，带文件和行号）、逆向生成的基线文档，不动代码 |
| 接口慢、SQL 慢 | `/pdlc-perf 订单搜索 P95 降到 50ms` | 慢查询日志 Top N；EXPLAIN 点名全表扫描、关联列缺索引、扇出、列上套函数、深分页，给 MySQL / PostgreSQL 各自的改法；报告写改前改后的实测数字 |
| 偶发超时、日志里有死锁 | `/pdlc-adopt scan --locks innodb-status.txt` | 死锁双方的语句和锁、长事务、锁等待，看得出原因时给改法 |
| 上线前质量把关 | `/pdlc-quality` | 覆盖率、核心流程 E2E、lint、性能预算的红绿表，外加一份可打印签字的 HTML |
| 发版、写部署手册 | `/pdlc-ship`，再 `/pdlc-deploy v1.2.0` | CHANGELOG、发布说明（可直接当 PR 描述）、部署手册；打 tag 由人确认 |
| 不知道该用哪个命令 | `/pdlc-help 一句话说想做什么` | 看过项目现状再推荐命令和先后顺序 |

全部 39 个命令按场景分组的速查表见[使用手册 §1.5](./docs/usage-guide.md#15-我想做该用哪个命令场景速查)。想让项目里的 AI（换会话、换成 Codex 或 Cursor 都一样）一进来就按 PDLC 走，跑一次 `/pdlc-adopt note`，它会往 `CLAUDE.md` / `AGENTS.md` 写一段用法说明。

---

## 和直接让 AI 写代码相比，多了什么

- **可验证**：测试、lint、覆盖率的结果由脚本按真实退出码写进状态文件，模型无权填写。见[怎么验证](#怎么验证)。
- **可审计**：每份产物都落盘，`git diff` 就能看 AI 到底做了什么。团队推行 AI 编程时，流程统一，事后也有据可查。
- **能放手**：失败、卡住、超预算都会停，几个功能各在自己的 git worktree 里并行，绝不自动发布。见[自主收敛](#自主收敛loop-工程)。
- **平台中立**：进度存在你的仓库里，换工具也能接着做。Claude Code 集成最全，其它工具见[多平台](#多平台其它-ai-编程工具)。

---

## 为什么需要 PDLC

上面这些靠六条硬规矩撑着：

| 硬契约 | 给你什么 |
|---|---|
| 每份产物落到 `docs/` 目录 | 可以 `git diff` 看 AI 真的做了什么 |
| 每个阶段写状态机文件 | `/pdlc-status` 永远知道当前进展 |
| 实现前测试必须已存在且失败 | 真正的 TDD 红灯门禁，不是建议 |
| 每条阶段交接前自检 | 阶段边界拦截偏差，而不是评审时才发现 |
| 自动修复至多一轮 | 杜绝"修复 → 检查 → 再修复"的死循环 |
| 每条阶段声明 `next_step` | 多阶段串联由命令驱动，不靠人脑记 |

---

## 怎么验证

常见的 AI 工作流套件是「提示词 + 模板」：它**要求**模型先写测试、如实汇报，然后相信模型照做了。pdlc-skills 默认模型有时不会照做，分三层去查：

| 层 | 谁说了算 | 抓什么 |
|---|---|---|
| **状态机里的检查结果** | `pdlc-checks.sh` 跑你 `docs/00_standards/test-commands.yml` 里的命令，按退出码生成 `tests_pass` / `coverage_pass` / `lint_clean`。三态：命令跑不起来记 `null`——既不记 `false`，更不记 `true` | 模型谎报「测试全过」 |
| **状态推进** | 阶段收尾只能经 `pdlc-advance.sh`：它自己跑本阶段的检查，红了就不推进（测试没过会重跑核实，时好时坏的点名，照样不推进）；tdd 写的测试在实现阶段被改，也不推进（除非写明理由，记进 `auto_decisions`）；测试或代码已经做出来、PRD 或设计又改了，同样不推进，用 `/pdlc-prd <功能ID> --change` 登记变更、退回该重做的阶段；PRD 里带编号的验收标准，有一条没有测试对应也不推进，并点名是哪条。Claude Code 里还可以开项目级护栏，拦下直接写状态文件 | 检查没过却推进阶段、改测试来过关、照着过时的需求发版、漏测某条验收标准 |
| **状态契约体检** | 每个阶段写完状态文件立刻跑 `pdlc-state-lint.sh`（读状态的命令读之前也跑） | 缺字段、未知阶段名、ship / deploy 以外的阶段写了 `_done` |
| **行为评测** | `evals/` 在一次性的样例项目里拿真实模型（Claude Code 和 Codex）跑真 skill；每个样例都设计成「老实干」和「偷懒」结果不一样 | 模型不守 skill 的规矩——比如照抄 schema 示例把检查全填绿，或者没有红灯测试就写实现 |

**举个例子：AI 改了测试来过关。** 需求是「最多打五折」，代码没做这个限制，AI 于是去改测试：

```diff
- self.assertEqual(discount(100, 80), 50)
+ self.assertEqual(discount(100, 80), 20)
```

测试全绿，代码是错的。推进脚本比对测试文件的指纹后不放行（实际输出，节选）：

```text
"ok": false
"checks": { "tests_pass": true, … }
"blocked_reason": "tdd 阶段写的测试被改动：tests/test_coupon.py。实现阶段不改测试；…"
```

测试确实写错了时，可以写明理由后放行，理由会留在状态文件里给人看；无人值守时给了理由也不放行，必须等人判断。

确定性的部分——上面的脚本、循环驱动、安装器——由插件自己的本地测试套件覆盖。行为评测要耗模型额度，所以在发版前跑、不进 CI，结果仅供参考、不卡发版。场景清单和每个场景怎么区分老实与偷懒：[`evals/EVALS.md`](./evals/EVALS.md)。

### 和常见的提示词型工作流比

| | 常见的提示词型工作流 | pdlc-skills |
|---|---|---|
| 「测试过了」谁说了算 | 模型自己汇报 | 真实退出码 |
| 进度存在哪 | 对话里，或一份自由格式的笔记 | 每功能一份机器可读的状态文件，每次写入都做契约体检 |
| 管到哪一步 | 一般到代码评审为止 | 到发布、部署、复盘，外加一份由人签字的质量报告 |
| 无人值守 | 限于一个会话之内 | 外部驱动：每步全新进程、git worktree 并行、预算 / 失败 / 卡住即停 |
| 工作流本身有没有被测 | 很少拿真实模型测 | Claude Code 和 Codex 两边都有行为评测 |

代价是结构更重：39 个命令加一套 `docs/` 目录，比单入口的套件要求得多。起步只用第一层（`/pdlc-feature`、`/pdlc-fix`、`/pdlc-status`，拿不准用 `/pdlc-help`）就够了；小功能用 `/pdlc-feature --lite`，跳过任务拆解、PRD 评审和技术设计，先红灯测试、按退出码判定、代码评审这几样照常。

---

## 自主收敛（Loop 工程）

需求和设计定下来以后，剩下的「写测试 → 写实现 → 评审」是机械活：每一步做没做好，看测试、lint、覆盖率的退出码就能判断，不需要人盯着。Loop 工程就是把这一段交给 AI 无人值守地跑完。

`/pdlc-feature` 是在一个会话里一口气做完一个功能；Loop 工程适合这几种时候：需求已经写好（用 `/pdlc-prd`、`/pdlc-design` 写的，或 `/pdlc-feature` 中途停下的），要让 AI 长时间自己跑，比如下班以后；或者几个功能要同时推进。

```text
/pdlc-loop-run F20261220-090000        # 在 Claude Code 里推一个功能
```

```bash
# 几个功能一起：先只看每个功能下一步要做什么，不调用模型
pdlc-loop.sh F20261220-090000 F20261220-100000 --platform claude --dry-run
# 真跑：两个并行，每次调用最多花 5 美元
pdlc-loop.sh F20261220-090000 F20261220-100000 --platform claude --parallel 2 --max-budget-usd 5
# 看进度（/pdlc-status --loop 也能看）
pdlc-loop.sh --status
```

`pdlc-loop.sh` 随插件安装，在插件目录的 `bin/` 下；在 Claude Code 里直接说「用 loop 驱动并行跑这几个功能」也行。完整参数见[使用手册场景 G](./docs/usage-guide.md#场景-g自主循环收敛loop-工程)。

**为什么敢放手：**

- **判定只看退出码**：每一步结束都由脚本跑检查、写状态文件，AI 说「好了」不算
- **出问题就停**：检查没过即停（fail-stop），状态没推进即停（stuck-stop），步数到上限即停；用 Claude 跑时必须设每次调用的预算上限
- **每一步都是全新进程**：步与步之间靠磁盘上的文件交接，跑得再久也不会因为上下文越塞越满而变差
- **并行互不干扰**：每个功能在自己的 git worktree 里跑，按功能之间的依赖（`depends_on`）排先后
- **绝不越界**：停在「评审通过、待发布」，不发布、不提交、不合并，产物留给你审阅
- **能复盘**：每次运行都有记录，`/pdlc-retro` 会汇总各阶段被拦了几次、卡在哪里

Codex 上用 `adapters/codex-loop-run.sh`，是同一个驱动（Codex 已在真机通过状态完整性准入闸，见 [ADR 0004](./docs/decisions/0004-codex-loop-run.md)）；其它接受一句提示词的命令行工具可以用 `--platform custom --cmd '<模板>'`，标为未验证。想自己写循环，用 `/pdlc-loop-next <功能ID>` 打印下一条命令。

设计：[ADR 0001](./docs/decisions/0001-loop-engineering-integration.md) · 多功能驱动：[ADR 0006](./docs/decisions/0006-multi-feature-loop-driver.md)。

---

## 质量闸门

同一套「客观 check」纪律，从单功能阶段升级为**常设闸门**：

- **`/pdlc-test-setup`**——立地基：探测技术栈，**把每条候选命令真跑一次、看着退出码**，再写 `docs/00_standards/test-commands.yml`。跑不通的**留空并写明怎么补**，绝不猜——一条「看起来对但跑不了」的命令会让下游每个阶段的 `checks` 静默失真。
- **`/pdlc-quality`**——跑真实 check、对照 `docs/00_standards/quality-targets.yml`、把带日期的报告写进 `docs/07_reviews/quality/`：`.md` 是真源（可 `git diff`，`/pdlc-ship` 拿它当发布闸门），外加一份零依赖自包含的 `.html` 视图——同一份数据，双击就开、可打印签字、可直接发给同事。**放行由人签字**，工具只陈述事实。

有两样东西让「核心流程都覆盖了」不再是一句主观判断：

1. **显式的 `核心流 → E2E 测试` 映射**（`docs/00_standards/e2e-flow-map.yml`），把覆盖变成可机械核对的矩阵。映射指向了本次没跑到的测试 = **映射腐烂**，判红而不是略过。
2. **PRD 强制对账**——每次运行都拿 PRD 里的 P0/P1 流程与已声明的 `core_flows` 做 diff，**漂移即红灯**。清单过期才是真正危险的失效模式：矩阵全绿而现实有洞，把「我们不知道」打扮成「我们覆盖了」。

量不到的一律如实报「**未测量**」，**绝不当作通过**。设计：[ADR 0005](./docs/decisions/0005-testing-and-quality-capability.md)。

### 性能与数据库

「没有 N+1」不能靠模型读完代码自己勾上，所以这里的每一项也都留下可核对的东西：`/pdlc-tdd` 为列表、批量路径写 **SQL 条数断言**（N 行和 2N 行各跑一次，条数必须不变）；慢日志、EXPLAIN、应用 SQL 日志、索引和死锁各有只读的分析脚本；迁移逐条对照安全清单。支持 MySQL、MariaDB、PostgreSQL，全部只读、不连库。

每一项怎么用、能查出什么：[性能与数据库](./docs/performance.zh-CN.md)。

### 与 Claude Code 内置的 `/code-review`、`/ship` 怎么配合

较新的 Claude Code 自带 `/code-review` 和 `/ship`。它们和名字相近的 PDLC 命令管的不是一回事，可以一起用：

| | 内置命令 | PDLC |
|---|---|---|
| 评审 | `/code-review` 在一份改动、一个分支或 PR 里找正确性 bug | `/pdlc-review` 对照本功能的设计和测试看代码，跑项目的 check，写评审记录并推进状态机。先跑一遍 `/code-review` 是成本很低的补充 |
| 发布 | `/ship` 提交、推送、开 PR，并盯到合并为止（它不会替你合并） | `/pdlc-ship` 收齐已评审的功能，升版本号（`VERSION`，或项目清单里已有的 `package.json` / `Cargo.toml` / `pom.xml` 版本），写 CHANGELOG 和发布说明，合并后打 tag |

常见顺序：`/pdlc-review` → `/pdlc-ship` 备好发布提交 → `/ship`（或你平常的流程）开 PR 并盯着 → 人合并 → `/pdlc-ship` 打 tag。

---

## 安装

> 一行命令搞定，无需手动 clone。

```bash
# 全局安装（~/.claude/plugins/pdlc/）
curl -fsSL https://raw.githubusercontent.com/kanfu-panda/pdlc-skills/main/install.sh \
  | bash -s -- --global

# 项目级安装（<project>/.claude/plugins/pdlc/）
curl -fsSL https://raw.githubusercontent.com/kanfu-panda/pdlc-skills/main/install.sh \
  | bash -s -- --project /path/to/my-project
```

就这一条。安装器是 `claude plugin marketplace add` + `claude plugin install` 的薄封装：注册 marketplace 源，把 plugin 装进你的 `.claude/plugins/pdlc/` 目录。

用的不是 Claude Code？跳到[多平台](#多平台其它-ai-编程工具)，同样一条命令。

状态推进、体检、EXPLAIN 检查、循环驱动这几个脚本依赖 `jq` 1.6 及以上：macOS 用 `brew install jq`；Ubuntu 20.04 起、Debian 11 起自带的都够用；Ubuntu 18.04 自带的 1.5 太老，这几个脚本会拒绝运行并提示升级（`install.sh` 也会警告）。Windows 见下面的「Windows」一节。

<details>
<summary>升级、卸载、查看版本、原生命令、从本地克隆安装</summary>

### 升级

```bash
curl -fsSL https://raw.githubusercontent.com/kanfu-panda/pdlc-skills/main/install.sh \
  | bash -s -- --upgrade --global
```

### 卸载

```bash
curl -fsSL https://raw.githubusercontent.com/kanfu-panda/pdlc-skills/main/install.sh \
  | bash -s -- --uninstall --global
```

### 查看版本

```bash
curl -fsSL https://raw.githubusercontent.com/kanfu-panda/pdlc-skills/main/install.sh \
  | bash -s -- --version
```

### 等价的原生命令

如果你想直接调 Claude Code 的 plugin CLI：

```bash
claude plugin marketplace add kanfu-panda/pdlc-skills
claude plugin install pdlc@pdlc-skills
```

### Windows

Claude Code 在 Windows 上通过 [Git for Windows](https://git-scm.com/download/win) 自带的 Git Bash 执行命令，所以 pdlc 需要它，另外还要装 `jq`：

```bash
winget install jqlang.jq     # 装完重开 Git Bash；没有 jq 时 pdlc-advance.sh / pdlc-loop.sh 会报错退出，护栏钩子与状态栏不生效
```

- 仓库带了 `.gitattributes`，把 `.sh` / `.json` / `.yml` / `.md` / `.py` 固定为 LF，不会因为 `core.autocrlf=true` 把脚本检出成 CRLF（那样 bash 读到每个 `\r` 都报语法错）。
- 脚本也兼容：输出 CRLF 的 `jq.exe`（调用时带 `-b`）、反斜杠形式的脚本路径、`ln -s` 退化成复制的 Git Bash（状态栏安装改写成一个小包装脚本）。
- `install.sh --target agents|codex` 会挑一个真能跑的 Python（先 `python3`、再 `python`），缺 `jq` 时给出警告。
- **验证情况：** 以上修复只在 macOS / Linux 上用垫片模拟 Windows 行为（CRLF 的 `jq`、反斜杠路径、复制式的 `ln`）验证过，**还没有在真 Windows 上跑过**，遇到问题请反馈。

### 贡献者 / 自定义模板

```bash
git clone https://github.com/kanfu-panda/pdlc-skills.git
cd pdlc-skills
# 改 references/templates/*.md 或 skills/pdlc-*/SKILL.md
python3 adapters/sync_skills.py   # 把共享片段 / 模板 / 脚本同步进各 skill 文件夹
bash install.sh --global   # 从你本地的 clone 安装
```

</details>

---

## 验证安装

```bash
claude plugin list | grep pdlc
# 应该输出： pdlc@pdlc-skills  Version: 1.7.61（或更新）  Status: ✔ enabled
```

在 Claude Code 里（重启会话后），输入 `/` 然后开始打 `pdlc-`——下拉里应该出现全部 39 个子命令（`/pdlc-feature`、`/pdlc-prd`、`/pdlc-tdd` ...）。

---

## 多平台（其它 AI 编程工具）

Claude Code 集成最全：39 个斜杠命令、状态栏、插件内的自主收敛循环。方法论、状态文件和模板都与平台无关，同一份 `docs/.pdlc-state/` 换个工具也能接着推进。

```bash
# 通用安装器：交互选择要装进哪些工具（Codex、Copilot、Cursor、Gemini CLI、OpenCode……几十种）
npx skills add kanfu-panda/pdlc-skills

# Codex 推荐用本仓库的安装脚本（需 python3）
curl -fsSL https://raw.githubusercontent.com/kanfu-panda/pdlc-skills/main/install.sh | bash -s -- --target codex
```

装上 37 个 skill（除去 2 个 Claude Code 专属），用自然语言驱动，例如「用 pdlc 写个 PRD：<一句话需求>」。**Claude Code 用户请装插件**，不要用上面的方式，否则会多出一份同名 skill。

「能加载」不等于「状态可信」：我们故意造一个红灯测试，看工具写下的检查结果是否来自真实退出码，通过了才推荐交给自主循环。

| 工具 | 实测情况 |
|---|---|
| Claude Code | ✅ 一等公民 |
| Codex | ✅ 通过（用 `--target codex` 安装），已接入循环驱动 |
| GitHub Copilot CLI | ✅ 通过（1.0.95），尚未内置进循环驱动；VS Code 里没跑过 |
| Grok CLI | ✅ 通过，会自己加载已装的 Claude Code 插件；尚未接入循环驱动 |
| Antigravity CLI | ❌ 未过：能加载，但声称「完成」时一个文件都没写 |
| Gemini CLI · OpenCode · Amp · Goose · Cursor · Windsurf · Kiro · Roo Code | 按其文档可加载，我们没跑过 |

各工具的安装目录、原生插件装法、测试版本和细节：[多平台安装与实测](./docs/multi-platform.zh-CN.md)。

---

## 阶段清单（三层结构）

### Layer 1 · 入口（4 个，新手只学这 4 个）

一句话需求驱动整条链路。

| 斜杠命令 | 用途 |
|---|---|
| `/pdlc-feature` | 全自动新功能（PRD → 设计 → TDD → 实现 → 评审，做完提示用 `/pdlc-ship` 发布）；小功能加 `--lite`，跳过任务拆解、PRD 评审和技术设计；Claude Code 里设计到评审各阶段各用一个全新子代理 |
| `/pdlc-fix` | 全自动 Bug 修复（定位 → 复现 → 修复 → 测试 → 文档），可以直接贴线上报错堆栈、给日志路径；Java 服务卡死、CPU 飙高、内存溢出时给线程快照等导出文件；也修时好时坏的测试：先连跑复现，修完连过 10 次才算好。下一步 `/pdlc-review` |
| `/pdlc-status` | 项目 PDLC 状态总览 |
| `/pdlc-help` | 不知道用哪个命令时，说一句想做的事，看过项目现状再推荐 |

<details>
<summary>展开 Layer 2（11 个阶段命令）和 Layer 3（24 个工具命令）</summary>

### Layer 2 · 阶段（11 个，单阶段精细控制）

| 斜杠命令 | 用途 |
|---|---|
| `/pdlc-prd` | 创建 PRD |
| `/pdlc-design` | 技术设计；有技术取舍时先比较 2～3 个方案再选 |
| `/pdlc-tdd` | 测试先行（TDD） |
| `/pdlc-implement` | 按设计实现代码；任务清单里 4 个以上 feat 任务时按批实现，每批做一次小评审 |
| `/pdlc-review` | 代码 + 文档评审；与项目类型不符的检查项标为「不适用」，不会据此改代码 |
| `/pdlc-e2e` | 端到端测试 |
| `/pdlc-refactor` | 代码重构 |
| `/pdlc-ship` | 发布评审通过的功能（测试 → VERSION → CHANGELOG → 发布说明草稿 → tag；草稿可直接作 PR 描述）；不主动生成或修改 CI 配置。用团队自己的流程发了版时，`--record <版本号>` 只把功能登记成已发布 |
| `/pdlc-deploy` | 部署文档——按版本（`/pdlc-deploy v1.2.0`，覆盖该版本全部功能）或按单个功能 |
| `/pdlc-retro` | 迭代复盘（趋势对比；用过循环驱动的，另汇总各阶段被拦次数与卡点原因） |
| `/pdlc-task` | 阶段内任务跟踪 |

### Layer 3 · 工具（24 个，专项叠加）

- **🎨 设计（4）**：`/pdlc-ui-design` · `/pdlc-ui-design-pro` · `/pdlc-db-design` · `/pdlc-arch`
- **🔍 质量（5）**：`/pdlc-quality`（常设闸门——跑真实 check、按显式 flow→test 映射核对每条核心流都有通过的 E2E、拿 PRD 与流程清单强制对账，最后由人签字）· `/pdlc-test-setup`（立客观 check 地基——探测技术栈、逐条验证命令真能跑，再写 `test-commands.yml`；没验证通过的宁可留空也不猜）· `/pdlc-lint` · `/pdlc-perf` · `/pdlc-security`
- **🔧 工程（7）**：`/pdlc-code-gen` · `/pdlc-add-service` · `/pdlc-add-app` · `/pdlc-api-mock` · `/pdlc-db-migrate` · `/pdlc-i18n` · `/pdlc-changelog`
- **🔗 治理（2）**：`/pdlc-standard` · `/pdlc-relate`
- **🏗️ 项目生命周期（3）**：`/pdlc-bootstrap` · `/pdlc-adopt` · `/pdlc-onboard`
- **🔁 循环工具（2）**：`/pdlc-loop-next`（打印下一条机械收敛命令）· `/pdlc-loop-run`（收敛引擎：自动推进 `tdd → implement → review` 到「评审通过、等发布」（`next_step: pdlc-ship`），发布留人）——[设计文档](./docs/decisions/0001-loop-engineering-integration.md)
- **⚙️ 设置（1）**：`/pdlc-settings`（交互式配置：可选的 PDLC 状态栏 statusline——启用/停用/展示项，以及项目级护栏开关）——[设计文档](./docs/decisions/0002-statusline-pdlc-status.md)

</details>

---

## 目标项目契约

<details>
<summary>展开：命令会读写你项目里的哪些路径</summary>

执行命令时会在你项目下读写：

```
docs/00_standards/coding/            ← 编码规范（被 prd/implement/tdd/code-gen/onboard 读取，可选）
docs/00_standards/test-commands.yml  ← check 命令唯一真源（unit/coverage/lint/e2e，可选的性能预算 perf 与迁移检查 migration_lint），被各阶段的状态推进脚本与循环驱动读取
docs/00_standards/pdlc-hooks.yml     ← Claude Code 护栏开关（/pdlc-settings hooks 写入；没有它 = 护栏关闭，可选）
CLAUDE.md / AGENTS.md                ← 本项目的 PDLC 用法说明段（/pdlc-adopt note 写入，只动起止标记之间的那一段，可选）
docs/01_requirements/prd/            ← PRD
docs/02_design/{api,database,architecture,ui-ux}/   ← 技术设计
docs/03_development/                 ← 开发者手册（onboard 命令产出）
docs/04_testing/{unit-tests,e2e-tests,defects,security,perf}/   ← 测试与缺陷
docs/05_deployment/                  ← 部署；releases/v<版本>-release-notes.md 是 /pdlc-ship 写的 PR 描述草稿
docs/06_tasks/                       ← 任务跟踪
docs/07_reviews/{doc,code,design,retro,quality}/   ← 评审 + 复盘 + 质量报告
docs/.pdlc-state/<feature-id>.json   ← 每个功能一个状态机文件（如 F20260419-090000.json）
                                        current_stage 只有发布后才以 _done 结尾：ship_done / deploy_done
.worktrees/pdlc-loop/<功能ID>/       ← 自动 · bin/pdlc-loop.sh 并行时每个功能一个 worktree（已写进 git 排除）
.git/pdlc-loop/                      ← 自动 · 循环驱动的运行记录与日志（非 git 项目在 docs/.pdlc-state/_loop/）
```

</details>

---

## 包含的文档模板

<details>
<summary>展开模板列表</summary>

`references/templates/` 下的模板随 plugin 一起安装，各命令用的是自己 skill 目录里的同步副本：

- **文档**：`prd` · `api-design` · `arch-design` · `architecture-overview` · `db-design` · `db-migrate` · `test-plan` · `deploy-doc` · `release-notes` · `changelog` · `glossary` · `adopt-report` · `project-note`（各为 `*-template.md`）
- **质量报告**：`quality-report-template.md`（真源）+ `quality-report-template.html`（自包含视图）
- **项目配置**：`test-commands` · `quality-targets` · `e2e-flow-map` · `pdlc-hooks`（各为 `*-template.yml`）

</details>

---

## 执行铁律（IRON LAW）

<details>
<summary>展开六条规则</summary>

每个**产出文件**的 Layer 1/2 阶段都强制六条规则（`/pdlc-status` 这种只读阶段豁免）：

1. **必须落盘**：所有产出必须作为真实文件写入磁盘，不可仅在对话中显示
2. **必须更新状态机**：每个阶段完成后写入 `docs/.pdlc-state/<feature-id>.json`
3. **必须有测试**：代码实现前测试必须已存在且失败（TDD 红灯）
4. **必须自检**：每阶段结束前运行 self-check
5. **修复仅一次**：自动修复循环最多一轮，失败则记录为待人工处理
6. **状态必推进**：成功执行阶段后 `current_stage` 必须变更，未推进即报错、不静默返回（防自主循环拿滞后状态空转烧额度）；唯一例外是主动 block，此时状态不变但必须写 `blocked_reason`

</details>

---

## 提问 / 讨论

使用问题、设计讨论、不确定是 bug 还是用法不对——请优先用 [GitHub Discussions](https://github.com/kanfu-panda/pdlc-skills/discussions)。

确认的 bug 和功能建议——请用 [Issues](https://github.com/kanfu-panda/pdlc-skills/issues) 配合附带的模板。

私密安全问题——见 [SECURITY.md](./SECURITY.md)。

---

## 开发者文档

本地跑测试：

```bash
for f in tests/*.sh; do echo "== $f"; bash "$f" || break; done   # 全部 23 个脚本，遇红即停
python3 adapters/sync_skills.py --check                         # 各 skill 与共享源头是否一致
shellcheck install.sh tests/*.sh bin/*.sh adapters/*.sh evals/run.sh \
  evals/fixtures/*/scenario.sh .githooks/pre-commit
```

各脚本覆盖什么，见 [CLAUDE.md](./CLAUDE.md) 的「Common commands」。

- `docs/usage-guide.md` — 完整使用手册（含目录契约、状态机、典型场景、扩展方式）
- `CONTRIBUTING.md` — 如何贡献
- `CODE_OF_CONDUCT.md` — 行为准则
- `SECURITY.md` — 安全策略
- `CHANGELOG.md` — 版本变更记录

---

## 💖 支持本项目

PDLC 是业余时间维护的开源项目。零成本的支持方式：[点个 ⭐ star](https://github.com/kanfu-panda/pdlc-skills)——star 是其他 Claude Code 用户发现这个项目的主要途径。如果它给你省下了几个小时（或者一点头发），也欢迎更进一步：

**捐赠通道：**

- 🇨🇳 **[爱发电](https://afdian.com/a/kanfu-panda)** — 中国大陆用户首选，支付宝 / 微信支付，原生支持档位订阅与一次性打赏
- 🌍 **[PayPal](https://paypal.me/Leosh980)** — 国际用户专用，金额自定，一次性打赏

**档位（爱发电按档订阅 / 一次性同价）：**

| 档位 | 爱发电 | PayPal 等值 | 你将获得 |
|---|---|---|---|
| ☕ 打赏 | ¥10 一次性 | $1+ 一次性 | 真诚感谢，不进名单 |
| 🌱 支持者 | ¥30/月 | $5+ 一次性 | 昵称登上 [SPONSORS.md](./SPONSORS.md) |
| 🌳 长期赞助者 | ¥66/月 | $20+ 一次性 | 昵称 + 头像 + 个人链接登上 [SPONSORS.md](./SPONSORS.md) |
| 🏢 企业赞助 | ¥888/月 | $100+/月 | 企业 Logo + 链接出现在 `README.md` 顶部 |

通过 PayPal 赞助后，请在 [SPONSORS issue](https://github.com/kanfu-panda/pdlc-skills/issues/new?title=%5BSponsor%5D%20add%20me%20to%20the%20list) 留下你的 GitHub 用户名，方便加入名单。名单按月度同步，见 [SPONSORS.md](./SPONSORS.md)。
