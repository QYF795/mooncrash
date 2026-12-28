# MoonCrash

**给持久化代码用的可控崩溃点测试器：在每一个已确认边界和调用内文件写入点模拟崩溃，用可执行 oracle 判断恢复是否正确，并把失败缩成最小复现。**

![CI](https://github.com/QYF795/mooncrash/actions/workflows/stable_check.yml/badge.svg)

> 状态：**0.5.0 · 结项候选版本**。**核心模块真正零第三方依赖**：`moon.mod` 没有任何 `import`。两个可选 adapter 是独立 workspace modules：`QYF795/mooncrash-regolith`（固定依赖 `QYF795/regolith@0.5.2`）与 `QYF795/mooncrash-vellum`（固定依赖 `Nanaloveyuki/vellum@0.5.1`，仅 native、使用真实文件）。它们不进入核心模块的依赖图。
>
> Mooncakes：`moon add QYF795/mooncrash@0.5.0`；需要真实引擎时分别 `moon add QYF795/mooncrash-regolith@0.5.0` / `moon add QYF795/mooncrash-vellum@0.5.0`。仓库内用 `moon.work` 同时开发这三个 module。模型化/进程级持久性，不是硬件掉电证明。
>
> 核心发布包由 `.moonignore` 排除 `/adapters/` 和 `/moon.work`；`moon -C . publish --dry-run` 的干净解压校验显示核心包不含 adapter 目录。

## 60 秒复核

要求 MoonBit 1.0 RC2 或更新的、支持 `moon.mod` 当前格式的工具链。

```bash
moon test --target all --deny-warn
moon run cmd/main --target wasm-gc -- selftest
moon run cmd/main --target wasm-gc -- demo
moon run cmd/main --target wasm-gc -- stress
moon run examples/quickstart --target wasm-gc
moon -C adapters/regolith run examples/regolith_demo --target wasm-gc
moon -C adapters/regolith run examples/regolith_stress --target wasm-gc
moon run cmd/main --target wasm-gc -- controls
moon run cmd/main --target wasm-gc -- partial
moon -C adapters/vellum run examples/vellum_demo --target native
python -m pip install -r tools/requirements.txt
python tools/validate_schemas.py
```

`selftest` 的 11 个硬断言：

```text
MoonCrash selftest
PASS safe policy passes every boundary and in-flight check
PASS no-sync negative control is rejected
PASS first no-sync failure is step 1: missing alpha=1
PASS split-batch passes whole-step boundaries but fails in-flight atomicity
PASS torn-tail scan accepts every byte prefix
PASS shrinker preserves the boundary:missing failure signature
PASS shrinker preserves in_flight:discontinuity for split-batch
PASS rename publish with sync_dir passes every boundary and in-flight check
PASS missing-sync_dir negative control is rejected
PASS wrong-overwrite negative control is rejected
PASS partial-write oracle accepts every record cut on every write
SELFTEST: PASS
```

原第 12 项真实引擎探针（regolith `FailpointStorage` TornWrite）现在在 `QYF795/mooncrash-regolith` 的 adapter 测试中运行，不再让核心 CLI 依赖外部引擎。

`stress` 验证 32 个 seed、每个 24 步：

```text
seeds: 32, steps per seed: 24
safe campaigns: 32/32 (800 boundary + 1465 in-flight checks, 0 failed)
no-sync negative controls detected at last boundary: 32/32
split-batch whole-boundary pass but in-flight failure: 26/32
STRESS: PASS
```

真实引擎 adapter demo：

```text
MoonCrash x regolith@0.5.2 - real engine adapter demo
regolith@0.5.2: 24/24 checks passed (8/8 confirmed flush boundaries + 16/16 in-flight), 0 failed
  file peaks during run: L0=1, L1=1, L2=1; final L0=0, L1=0, L2=1
unflushed-put control: caught=true; expected ghost=1, recovered empty=true
REGOLITH ADAPTER: PASS
```

真实文件系统引擎 vellum 0.5.1（native）：

```text
MoonCrash x vellum@0.5.1 (native, real files) - second real engine demo
vellum@0.5.1 (native): 37/37 checks passed (9/9 confirmed transaction boundaries + 28/28 in-flight), 0 failed
  real disk files: max 2 files, main peak=8192 bytes, final main=8192 bytes
uncommitted-put control: caught=true; expected ghost=1, recovered empty=true
VELLUM ADAPTER: PASS
```

## 它补什么缺口

MoonBit 已经有一批存储、WAL 和协议组件；正常 reopen 能读回数据，不代表每一次已确认写入都能在掉电后存活，也不代表一个批量提交在崩溃边界上真的原子。普通单元测试不枚举这些边界，手写崩溃测试又难以系统覆盖目录屏障、撕裂尾和调用内部分提交。

MoonCrash 因此不做另一个通用 WAL/KV，而是做 **oracle 与故障边界基础设施**：

- 用 `CrashFs` 区分 working 与 durable 状态，显式建模 `sync_file` / `sync_dir`；
- 在**每个步骤返回后的边界**比较“调用者可见状态”和“实际恢复状态”；
- 记录步骤内部每次会修改文件系统的调用，在**调用内崩溃点**要求恢复结果只能等于步骤前状态或步骤后状态，不能出现中间子集；
- 对完整 WAL 的每个字节前缀做 torn-tail 扫描，并对**每次 write 的每个记录字节前缀**做 partial-write 检查；
- 提供 `NoSync`（漏 fsync）、`SplitBatch`（批量被拆开提交）、漏 `sync_dir` 的 rename-publish、错误覆盖 WAL 等故意做错的负对照，证明 harness 真的能抓到 bug；
- 用可执行 adapter 接两个不同真实引擎：regolith 0.5.2（进程级内存存储）和 vellum 0.5.1（native、真实磁盘页文件 + WAL），并保留失败签名地缩小 workload。

**和相邻工作的边界：** 不是输入 fuzzer、不是分布式节点模拟器、不是形式化证明器。当前也不模拟硬件控制器、真实内核掉电或并发线程。详见 [docs/design.md](docs/design.md)。

## v0.5.0 已交付

| 能力 | 状态 | 可复核证据 |
|---|---|---|
| 核心零第三方依赖 + 可选 adapter workspace | 完成 | `moon.work` 三个成员：核心 `QYF795/mooncrash`（`moon.mod` 零 `import`）+ `QYF795/mooncrash-regolith` + `QYF795/mooncrash-vellum`；`moon tree` 对核心显示 `(no dependencies)` |
| 确定性 `CrashFs` | 完成 | 文件/目录同步语义、inode 命名空间、truncate、rename/remove/recreate；4 个行为测试 |
| 参考 WAL | 完成 | 自定义 `MCR1` 帧、CRC32、批量记录、严格前缀恢复；`SyncEach` / `NoSync` / `SplitBatch` 三策略 |
| 边界 oracle | 完成 | 初始 + 8 步 showcase 共 9 个边界；`SyncEach` 9/9，`NoSync` 2/9 |
| 调用内 oracle | 完成 | 15 个 in-flight 点，`SyncEach` 15/15；`SplitBatch` 3 步 batch workload：边界 4/4 过、in-flight 5/8（3 fail） |
| Torn-tail scan | 完成 | 完整 WAL 的 215 个字节前缀全部恢复到合法前缀状态 |
| 保形 shrinker | 完成 | `boundary:missing` 8→1 step / 9 trials；`in_flight:discontinuity` 3→1 step / 4 trials |
| Seeded stress | 完成 | 32 seeds × 24 步：32/32 safe，800 boundary + 1465 in-flight 检查；NoSync 32/32 被检出；SplitBatch 26/32 被检出 |
| 真实引擎 adapter | 完成（首个） | regolith 0.5.2 on `Storage::Memory`：**24/24**（8 confirmed-flush + 16 适配器级 in-flight）；触发 L0/L1/L2；无 flush 负对照被抓 |
| 真实引擎 seeded stress | 完成 | regolith 生成式 32 seeds × 24 步：**768/768 confirmed-flush + 1536/1536 in-flight** 检查通过；文件峰值 L0=1、L1=2、L2=2 |
| 第二真实引擎 adapter | 完成 | vellum 0.5.1 on native real files：**37/37**（9 confirmed transaction boundaries + 28 适配器级 in-flight）；真实 `db` + `.wal` 文件；main 峰值 8192 bytes；未 commit 的 put 控制被抓 |
| 真实引擎内部故障探针 | 完成（有限） | regolith 官方 `FailpointStorage::TornWrite` 在 WAL 写时触发、`error_seen=true`，恢复为 before `alpha=1`；在 regolith adapter 测试中验证。不是逐次 storage write 全枚举 |
| 目录同步/错误覆盖负对照 | 完成 | 正确 rename-publish 24/24 通过；漏 `sync_dir` 2/17（被拒）；错误覆盖 7/24（被拒）；均进 selftest |
| 通用部分写 oracle | 完成 | 逐次 write 的每个 record 字节前缀：showcase **221/221**（7 writes）、多操作 Batch **107/107**（2 writes）、seed 7 生成 workload **748/748**（22 writes）全部合法 |
| 共享 adapter 报告契约 | 完成 | 两个 adapter 用共同 `AdapterReport`、`CrashPoint`/`InFlightPoint` 与 `failure_signature`；`mooncrash.adapter.v1` JSON；不再各自只是独立报告方言 |
| 机器可读报告 | 完成 | 正式 JSON Schema Draft 2020-12 bundle 覆盖 campaign/torn/shrink/stress/selftest/demo/adapter/regolith/negative_control/controls/partial_write；全部 evidence 由 `jsonschema` 验证 |
| 回归网 | 完成 | wasm/wasm-gc/js 各 34 个测试、native 36 个（含 vellum 的 2 个），**138 次 target-test** 全过；CI 必过项为 Ubuntu/Windows；macOS 仅通过单独的 `macos-optional` workflow 手动运行 |

数字和运行命令见 [docs/acceptance.md](docs/acceptance.md) 与 [docs/evidence/](docs/evidence/)。

## 架构

```text
workload: Put / Delete / Batch / Flush
                    │
                    ▼
             WalStore ─────────────┐
     SyncEach / NoSync / SplitBatch │
                    │              ▼
                    │          CrashFs: working + durable
                    │              │
                    │   record in-flight images after every
                    │   mutating fs call; crash_image() at boundaries
                    ▼              │
        boundary oracle ◄──────────┤
        + in-flight oracle         │
        + torn-tail scan           │
        + signature-preserving shrink
                                   ▼
                          JSON / text evidence

optional:  RegolithAdapter
           regolith Db::write(batch)+flush -> snapshot -> Db reopen -> state compare

optional:  VellumAdapter (native only)
           vellum Txn::commit (real disk db + .wal) -> copy files -> fresh Db reopen

adapter contract: shared AdapterReport { CrashPoint[], InFlightPoint[] }
                  failure_signature + mooncrash.adapter.v1 JSON

controls:  rename_publish_control(synced | missing sync_dir)
           wrong_overwrite_control
           partial_write_report (every prefix of every write record)

workspace: moon.work
  mooncrash (core)                    -- no external dependencies
  QYF795/mooncrash-regolith           -- imports core + regolith@0.5.2
  QYF795/mooncrash-vellum (native)    -- imports core + vellum@0.5.1
```

核心文件：

| 文件 | 职责 |
|---|---|
| [`moon.work`](moon.work) | workspace，包含核心与两个可选 adapter module |
| [`crashfs.mbt`](crashfs.mbt) | working/durable 文件模型；每次修改时记录 in-flight crash image |
| [`wal.mbt`](wal.mbt) | `MCR1` 编解码、CRC32、前缀扫描、参考 `WalStore` 与三种策略 |
| [`campaign.mbt`](campaign.mbt) | 边界与调用内 oracle、torn-tail、保形 shrinker、失败签名 |
| [`negative_controls.mbt`](negative_controls.mbt) | 漏 `sync_dir`、错误覆盖、逐次 write 的部分写 oracle |
| [`adapter_contract.mbt`](adapter_contract.mbt) | 共用 adapter 报告、检查计数、失败签名、adapter JSON schema |
| [`report.mbt`](report.mbt) | 文本与 JSON 报告 |
| [`adapters/regolith/`](adapters/regolith/) | 真实 regolith 0.5.2 adapter、适配器级 in-flight、`FailpointStorage` torn-WAL 探针与无 flush 负对照 |
| [`adapters/vellum/`](adapters/vellum/) | 真实 vellum 0.5.1 native 文件 adapter、适配器级 in-flight、真实磁盘 reopen 与未 commit 负对照 |
| [`schema/`](schema/) | 正式 JSON Schema bundle 与使用说明；[`tools/validate_schemas.py`](tools/validate_schemas.py) 做真实校验 |
| [`examples/quickstart/`](examples/quickstart/) | 最小可运行示例（含 Batch） |
| [`adapters/regolith/examples/regolith_demo/`](adapters/regolith/examples/regolith_demo/) | 真实引擎演示：`REGOLITH ADAPTER: PASS` |
| [`adapters/regolith/examples/regolith_stress/`](adapters/regolith/examples/regolith_stress/) | 32 seeds × 24 步的真实 regolith confirmed-flush 生成式压力验证 |
| [`adapters/vellum/examples/vellum_demo/`](adapters/vellum/examples/vellum_demo/) | native real-file 演示：`VELLUM ADAPTER: PASS` |
| [`cmd/main/main.mbt`](cmd/main/main.mbt) | CLI：`selftest` / `demo` / `torn` / `shrink` / `stress` / `controls` / `partial` |

## 关键语义

`CrashFs` 同时维护 working state 与 durable state。`write` / `truncate` / `create` / `remove` / `rename` 只改 working；`sync_file` 持久化当前 inode 的字节；`sync_dir` 持久化当前文件名映射；`crash_image()` 只返回 durable view。未同步数据会丢失，新文件名可能消失，旧文件可能“复活”。

`SyncEach` 是安全基线。`NoSync` 是故意漏掉 fsync 的负对照。`SplitBatch` 是故意把一个原子 Batch 拆成多个已同步单操作记录的对抗实现：看完整步后的状态它完全正确，但调用内检查会看到“只提交了第一批”的中间状态，从而拒绝它。这就是 v0.2 新增 in-flight oracle 的价值。

`Step::Batch` 的 expected 状态只在整步返回后更新；in-flight 时调用者还没拿到确认，所以允许恢复到步骤前或步骤后状态，绝不能是中间子集。只有对 `CrashFs` 建模的 API 级语义作此判断，不代表真实磁盘/内核。

真实 regolith adapter 只把 **`flush` 返回**当作已确认边界（符合其 `docs/durability.md` 的 process-crash 合约）；`put` 返回但未 `flush` 的“ghost”控制会丢失，adapter 会把这种误用抓出来。更完整的定义、局限和取舍见 [docs/design.md](docs/design.md)。

新增负对照：`rename_publish_control` 的正确版在 rename 后调用 `sync_dir` 并通过 24/24；漏掉它的版本只有 2/17 通过、被 oracle 判失败。`wrong_overwrite_control` 从 offset 0 重用旧 WAL 槽并留下旧尾，仅 7/24 通过。`partial_write_report` 对每次 write 的每个记录前缀检查 before/after 状态；showcase 221/221、Batch 107/107、seeded 748/748 全部合法。三种新控件的报告都有 JSON，`controls`/`partial` 支持 `--json`，漏 sync_dir 与错误覆盖还有各自的保形 shrink。所有新控件都已进入 `selftest`。

第二个真实引擎 adapter 是 [vellum 0.5.1](https://mooncakes.io/docs/Nanaloveyuki/vellum@0.5.1)：仅 native，用真实磁盘的 page file 和 `.wal`。每个边界把当前文件复制到临时 scratch 目录，再调用真实 `@vellum.open` 与游标读取；不修改引擎源码。未提交的 put 被明确视为未确认，控制会被抓到。

两个真实 adapter 现在除了 confirmed 边界，还记录**适配器步骤内部的公开子调用边界**：regolith 在 `Db::write` 后、`Db::flush` 后各记录一次；vellum 在 `begin` 后、事务修改后、`commit` 后、`close` 后记录。它们是真实引擎的适配器级 in-flight，不等价于枚举引擎内部每一次 storage write。另有一个 regolith 官方 `FailpointStorage` 的 torn-WAL 探针，在 WAL 写入真实触发故障并验证恢复到 before 状态。

两个 adapter 都有 `to_adapter_report()`（共用 `mooncrash.adapter.v1`、`failure_signature`）和 `minimize_regolith_workload` / `minimize_vellum_workload` 入口；在 safe workload 上签名确认为 `None`、不缩小。尚未找到真实引擎的非人为失败，因此 adapter 专属 shrink 的“有失败时缩小”只做了 API/回归路径，没有反例演示；新负对照的 shrink 则有真失败演示（1、2 步）。

`minimize_adapter_steps` 是共享的回调式 shrink 循环；已有回归用真实的 regolith 报告加一个“边界期望滞后一步”的合成错误，把 `boundary:unexpected` 从 8 步缩到 2 步（10 trials，`delete alpha` / `put delta=4`）。它证明共享 shrink 能在失败 AdapterReport 上工作，但仍不是某个引擎的真实 bug 反例。

## 申报承诺 → 结项

| 原计划 | 结果 |
|---|---|
| 第 1 周接真实存储 adapter | 已接 regolith 0.5.2；24/24（8 边界 + 16 适配器级 in-flight）；L0/L1/L2 均达到；不改引擎逻辑 |
| 第 2 周第二个独立引擎与更多负对照 | 第二个真实引擎 vellum 0.5.1（native 真实文件）；`SplitBatch` 对抗策略；漏 `sync_dir`、错误覆盖、unflushed/uncommitted put 负对照齐备 |
| 第 3 周调用内/部分写语义 + 保形 shrink | 参考 `CrashFs` in-flight + 两个真实 adapter 的适配器级 in-flight + regolith FailpointStorage torn-WAL；逐次 write 的 record 字节前缀 oracle（showcase 221/221、Batch 107/107、seeded 748/748）；`failure_signature` 保形缩小 |
| 第 4 周稳定 schema、CI、文档和演示 | 正式 JSON Schema bundle（Draft 2020-12）+ `jsonschema` 验证 evidence；required CI（Ubuntu/Windows）+ 手动 macOS 观察项；结项报告和证据快照 |

完整结项记录：[docs/final-report.md](docs/final-report.md)。原初审文案作为历史留档：[docs/initial-review.md](docs/initial-review.md)。

## 路线图

- **v0.5.0（本版本）**：按申报书恢复“核心零第三方依赖”为真实结构 —— 核心 `moon.mod` 无任何 `import`，两个真实引擎拆成独立 workspace modules；核心 selftest 11 项，regolith failpoint 检查移到 adapter 测试；示例与 CI 按 module 路径运行。
- **v0.4.1**：修复 regolith stress 的 in_flight_failed 退出守卫；vellum temp 优先系统临时目录并支持回退/覆盖；新增 `adapter.v1` 结构 evidence 与 7/7 Schema 验证。
- **v0.4.0**：共享 `AdapterReport` 契约；两个真实 adapter 的适配器级 in-flight；regolith FailpointStorage torn-WAL；Batch/seed partial-write 证据；新控件的 JSON 与保形 shrink；正式 JSON Schema bundle；selftest 12 项；tests 33/33/33/35（134 次 target-test）。
- **v0.3.0**：第二个真实引擎 vellum 0.5.1（native real files）；漏 `sync_dir`/错误覆盖负对照；每次 write 的 partial-write oracle。
- **v0.2.1**：768 个真实 regolith confirmed-flush 边界的 seeded stress，并发布 Mooncakes 包。
- **v0.2.0**：in-flight 语义、保形 shrink、真实 regolith adapter、adversarial controls、CI 与结项证据。
- **后续**：真实引擎内部每一次 storage write 的完全枚举；更多引擎与故障类别；更完整的 adapter trait 抽象。
- **v1.0**：稳定适配器接口与报告 schema、外部采纳案例、长期兼容承诺。

## Hackathon 材料

- [结项报告](docs/final-report.md)
- [设计与边界](docs/design.md)
- [真实验收记录](docs/acceptance.md)
- [adapter 契约](docs/adapter-contract.md)
- [变更记录](CHANGELOG.md)
- 许可证：[Apache-2.0](LICENSE)

项目名称：**MoonCrash**
参与赛季：**2026 MoonBit 黑客松 · 12 月赛**
方向：**开发者工具 / 基础软件可靠性**
