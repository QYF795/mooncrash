# MoonCrash

**给持久化代码用的可控崩溃点测试器：在每一个已确认边界和调用内文件写入点模拟崩溃，用可执行 oracle 判断恢复是否正确，并把失败缩成最小复现。**

![CI](https://github.com/QYF795/mooncrash/actions/workflows/stable_check.yml/badge.svg)

> 状态：**0.3.0 · 结项候选版本**。核心验证逻辑零第三方依赖；两个可选 adapter 使用固定版本 `QYF795/regolith@0.5.2` 与 `Nanaloveyuki/vellum@0.5.1`（后者仅 native、使用真实文件）。它验证的是模型化/进程级持久性，不是硬件掉电证明。
>
> Mooncakes：`moon add QYF795/mooncrash@0.3.0`。

## 60 秒复核

要求 MoonBit 1.0 RC2 或更新的、支持 `moon.mod` 当前格式的工具链。

```bash
moon test --target all --deny-warn
moon run cmd/main --target wasm-gc -- selftest
moon run cmd/main --target wasm-gc -- demo
moon run cmd/main --target wasm-gc -- stress
moon run examples/quickstart --target wasm-gc
moon run examples/regolith_demo --target wasm-gc
moon run examples/regolith_stress --target wasm-gc
moon run cmd/main --target wasm-gc -- controls
moon run cmd/main --target wasm-gc -- partial
moon run examples/vellum_demo --target native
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
regolith@0.5.2: 8/8 confirmed flush boundaries passed, 0 failed
  file peaks during run: L0=1, L1=1, L2=1; final L0=0, L1=0, L2=1
unflushed-put control: caught=true; expected ghost=1, recovered empty=true
REGOLITH ADAPTER: PASS
```

真实文件系统引擎 vellum 0.5.1（native）：

```text
MoonCrash x vellum@0.5.1 (native, real files) - second real engine demo
vellum@0.5.1 (native): 9/9 confirmed transaction boundaries passed, 0 failed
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

## v0.3.0 已交付

| 能力 | 状态 | 可复核证据 |
|---|---|---|
| 确定性 `CrashFs` | 完成 | 文件/目录同步语义、inode 命名空间、truncate、rename/remove/recreate；4 个行为测试 |
| 参考 WAL | 完成 | 自定义 `MCR1` 帧、CRC32、批量记录、严格前缀恢复；`SyncEach` / `NoSync` / `SplitBatch` 三策略 |
| 边界 oracle | 完成 | 初始 + 8 步 showcase 共 9 个边界；`SyncEach` 9/9，`NoSync` 2/9 |
| 调用内 oracle | 完成 | 15 个 in-flight 点，`SyncEach` 15/15；`SplitBatch` 3 步 batch workload：边界 4/4 过、in-flight 5/8（3 fail） |
| Torn-tail scan | 完成 | 完整 WAL 的 215 个字节前缀全部恢复到合法前缀状态 |
| 保形 shrinker | 完成 | `boundary:missing` 8→1 step / 9 trials；`in_flight:discontinuity` 3→1 step / 4 trials |
| Seeded stress | 完成 | 32 seeds × 24 步：32/32 safe，800 boundary + 1465 in-flight 检查；NoSync 32/32 被检出；SplitBatch 26/32 被检出 |
| 真实引擎 adapter | 完成（首个） | regolith 0.5.2 on `Storage::Memory`：8/8 confirmed-flush 边界；触发 L0/L1/L2；无 flush 负对照被抓 |
| 真实引擎 seeded stress | 完成 | regolith 生成式 32 seeds × 24 步：768/768 confirmed-flush 边界通过；文件峰值 L0=1、L1=2、L2=2 |
| 第二真实引擎 adapter | 完成 | vellum 0.5.1 on native real files：9/9 confirmed transaction boundaries；真实 `db` + `.wal` 文件；9 步 showcase 后 main 峰值 8192 bytes；未 commit 的 put 控制被抓 |
| 目录同步/错误覆盖负对照 | 完成 | 正确 rename-publish 24/24 通过；漏 `sync_dir` 2/17（被拒）；错误覆盖 7/24（被拒）；均进 selftest |
| 通用部分写 oracle | 完成 | 每次 write 的每个记录字节前缀：7 个 write calls、221/221 cuts 合法；不再只依赖最终一份 WAL 的 torn-tail |
| 机器可读报告 | 完成 | campaign v2、shrink v2、stress v3、selftest v2、demo v2、regolith v1，均用 core `@json.parse` 或独立 JSON parser 验证 |
| 回归网 | 完成 | wasm/wasm-gc/js 各 28 个测试、native 30 个（含 vellum 的 2 个），**114 次 target-test** 全过；CI 必过项为 Ubuntu/Windows；macOS 仅通过单独的 `macos-optional` workflow 手动运行 |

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

controls:  rename_publish_control(synced | missing sync_dir)
           wrong_overwrite_control
           partial_write_report (every prefix of every write record)
```

核心文件：

| 文件 | 职责 |
|---|---|
| [`crashfs.mbt`](crashfs.mbt) | working/durable 文件模型；每次修改时记录 in-flight crash image |
| [`wal.mbt`](wal.mbt) | `MCR1` 编解码、CRC32、前缀扫描、参考 `WalStore` 与三种策略 |
| [`campaign.mbt`](campaign.mbt) | 边界与调用内 oracle、torn-tail、保形 shrinker、失败签名 |
| [`negative_controls.mbt`](negative_controls.mbt) | 漏 `sync_dir`、错误覆盖、逐次 write 的部分写 oracle |
| [`report.mbt`](report.mbt) | 文本与 JSON 报告 |
| [`adapters/regolith/`](adapters/regolith/) | 真实 regolith 0.5.2 adapter、confirmed-flush 8 步 workload 与无 flush 负对照 |
| [`adapters/vellum/`](adapters/vellum/) | 真实 vellum 0.5.1 native 文件 adapter、真实磁盘 reopen 与未 commit 负对照 |
| [`examples/quickstart/`](examples/quickstart/) | 最小可运行示例（含 Batch） |
| [`examples/regolith_demo/`](examples/regolith_demo/) | 真实引擎演示：`REGOLITH ADAPTER: PASS` |
| [`examples/regolith_stress/`](examples/regolith_stress/) | 32 seeds × 24 步的真实 regolith confirmed-flush 生成式压力验证 |
| [`examples/vellum_demo/`](examples/vellum_demo/) | native real-file 演示：`VELLUM ADAPTER: PASS` |
| [`cmd/main/main.mbt`](cmd/main/main.mbt) | CLI：`selftest` / `demo` / `torn` / `shrink` / `stress` / `controls` / `partial` |

## 关键语义

`CrashFs` 同时维护 working state 与 durable state。`write` / `truncate` / `create` / `remove` / `rename` 只改 working；`sync_file` 持久化当前 inode 的字节；`sync_dir` 持久化当前文件名映射；`crash_image()` 只返回 durable view。未同步数据会丢失，新文件名可能消失，旧文件可能“复活”。

`SyncEach` 是安全基线。`NoSync` 是故意漏掉 fsync 的负对照。`SplitBatch` 是故意把一个原子 Batch 拆成多个已同步单操作记录的对抗实现：看完整步后的状态它完全正确，但调用内检查会看到“只提交了第一批”的中间状态，从而拒绝它。这就是 v0.2 新增 in-flight oracle 的价值。

`Step::Batch` 的 expected 状态只在整步返回后更新；in-flight 时调用者还没拿到确认，所以允许恢复到步骤前或步骤后状态，绝不能是中间子集。只有对 `CrashFs` 建模的 API 级语义作此判断，不代表真实磁盘/内核。

真实 regolith adapter 只把 **`flush` 返回**当作已确认边界（符合其 `docs/durability.md` 的 process-crash 合约）；`put` 返回但未 `flush` 的“ghost”控制会丢失，adapter 会把这种误用抓出来。更完整的定义、局限和取舍见 [docs/design.md](docs/design.md)。

新增负对照：`rename_publish_control` 的正确版在 rename 后调用 `sync_dir` 并通过 24/24；漏掉它的版本只有 2/17 通过、被 oracle 判失败。`wrong_overwrite_control` 从 offset 0 重用旧 WAL 槽并留下旧尾，仅 7/24 通过。`partial_write_report` 对每次 write 的每个记录前缀检查 before/after 状态，221/221 合法。所有新控件都已进入 `selftest`。

第二个真实引擎 adapter 是 [vellum 0.5.1](https://mooncakes.io/docs/Nanaloveyuki/vellum@0.5.1)：仅 native，用真实磁盘的 page file 和 `.wal`。每个边界从当前文件复制到新目录，再调用真实 `@vellum.open` 与游标读取；不修改引擎源码。未提交的 put 被明确视为未确认，控制会被抓到。

## 申报承诺 → 结项

| 原计划 | 结果 |
|---|---|
| 第 1 周接真实存储 adapter | 已接 regolith 0.5.2；8/8 confirmed-flush；L0/L1/L2 均达到；不改引擎逻辑 |
| 第 2 周第二个独立引擎与更多负对照 | 第二个真实引擎 vellum 0.5.1（native 真实文件）；`SplitBatch` 对抗策略；漏 `sync_dir`、错误覆盖、unflushed/uncommitted put 负对照齐备 |
| 第 3 周调用内/部分写语义 + 保形 shrink | 每步所有 fs mutation 的 in-flight 镜像；逐次 write 的记录字节前缀 oracle（221/221）；`failure_signature` 保形缩小 |
| 第 4 周稳定 schema、CI、文档和演示 | 六个 JSON schema 由 core parser 验证；required CI（Ubuntu/Windows）+ 手动 macOS 观察项；结项报告和证据快照 |

完整结项记录：[docs/final-report.md](docs/final-report.md)。原初审文案作为历史留档：[docs/initial-review.md](docs/initial-review.md)。

## 路线图

- **v0.3.0（本版本）**：第二个真实引擎 vellum 0.5.1（native real files）；漏 `sync_dir`/错误覆盖负对照；每次 write 的 partial-write oracle；selftest 11 项；tests 28/28/28/30（114 次 target-test）。
- **v0.2.1**：768 个真实 regolith confirmed-flush 边界的 seeded stress，并发布 Mooncakes 包。
- **v0.2.0**：in-flight 语义、保形 shrink、真实 regolith adapter、adversarial controls、CI 与结项证据。
- **后续**：外部真实 adapter 的 per-engine in-flight IO 注入；更多引擎与故障类别；适配器接口泛化。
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
