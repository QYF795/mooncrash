# MoonCrash

**给持久化代码用的可控崩溃点测试器：在每一步之后模拟崩溃，用可执行 oracle 判断恢复是否正确，并把失败缩成最小复现。**

![CI](https://github.com/QYF795/mooncrash/actions/workflows/stable_check.yml/badge.svg)

> 状态：**0.1.1 · 初审可提交版本**。核心闭环已经可运行、可测试、可复现；它目前刻意只覆盖参考 WAL，不把“框架能跑”说成“已经适配所有存储引擎”。

## 60 秒复核

要求 MoonBit 1.0 RC2 或更新的、支持 `moon.mod` 当前格式的工具链。

```bash
moon test --target all --deny-warn
moon run cmd/main --target wasm-gc -- selftest
moon run cmd/main --target wasm-gc -- demo
moon run cmd/main --target wasm-gc -- stress
moon run examples/quickstart --target wasm-gc
```

`selftest` 在当前初始版本上的输出：

```text
MoonCrash selftest
PASS safe policy passes every crash boundary
PASS no-sync negative control is rejected
PASS first no-sync failure is step 1: missing alpha=1
PASS torn-tail scan accepts every byte prefix
PASS shrinker finds a smaller still-failing workload
SELFTEST: PASS
```

`demo` 的核心结果：

```text
sync_each: 9/9 crash points passed, 0 failed
no_sync: 2/9 crash points passed, 7 failed
torn_tail: 215/215 byte-prefix cuts recover to a legal state, 0 rejected
shrink: 8 -> 1 steps in 9 trials
  put delta=4
VERDICT: PASS
```

`stress` 用 32 个 seed、每个 24 步验证更广的输入空间：

```text
MoonCrash stress
seeds: 32, steps per seed: 24
safe campaigns: 32/32 (800 crash points, 0 failed)
no-sync negative controls detected at last boundary: 32/32
STRESS: PASS
```

`examples/quickstart` 是独立可运行的最小示例（含一个原子 `Batch`）：

```text
safe: sync_each: 6/6 crash points passed, 0 failed
negative control: no_sync: 2/6 crash points passed, 4 failed
torn_tail: 138/138 byte-prefix cuts recover to a legal state, 0 rejected
QUICKSTART: PASS
```

其中一个被故意做错的反例是 `no_sync`：写入已经返回给调用者，但没有 `fsync`；在下一个崩溃点，恢复结果缺少已确认的 `alpha=1`。MoonCrash 必须能抓住它，否则“通过”没有意义。

## 它补什么缺口

MoonBit 已经有一批可用的存储、WAL 和协议组件；许多项目会测试正常 reopen、截断尾巴和 CRC。但一个存储库最难回答的问题仍是：

> 在每一次 write / rename / fsync 之后立刻掉电，恢复结果是否仍满足承诺？

普通单元测试只测“程序正常跑完”。MoonCrash 把**已返回给调用者的逻辑状态**与**每个崩溃边界后的恢复状态**分开建模，再逐点比较。这层验证不是再实现一个 JSON、WAL 或 KV，而是验证这些底层组件赖以被信任的持久性语义。

**和相邻工作的边界：**

- 不实现新的存储引擎；v0.1 的 reference WAL 只是可执行 oracle，用来校准验证器本身。
- 不替代 MoonSting 一类输入 fuzzer：它回答“坏字节会不会算错”；MoonCrash 回答“在哪个持久化边界掉电会丢/坏数据”。
- 不替代 MoonLab/DetSim 一类分布式节点模拟：本项目先研究单进程、文件系统 API 可见的崩溃一致性。
- 不声称能证明磁盘控制器、硬件缓存或内核文件系统的掉电行为；模型边界写在 [docs/design.md](docs/design.md)。

## 当前已经做到

| 能力 | v0.1 状态 | 可复核证据 |
|---|---|---|
| 确定性文件系统模型 | 已完成 | `write/truncate/create/remove/rename` 与 `sync_file/sync_dir/crash_image`；4 个 `CrashFs` 行为测试 |
| 参考 WAL | 已完成 | 单记录 = 一个原子提交；CRC32；`sync_each` / `no_sync` 两种策略 |
| 原子批处理 | 已完成 | `Step::Batch` 将多个 Put/Delete 放入同一条 checksum 记录；跨边界全有或全无 |
| 崩溃点枚举 | 已完成 | 初始边界 + 8 步 workload 的每个返回边界，共 9 个检查点 |
| 恢复 oracle | 已完成 | 可见状态必须先按 key 规范排序；逐 key 比较并给出首个差异 |
| 负对照 | 已完成 | `no_sync` 被拒绝：2/9 通过、7 失败，首个失败是 `missing alpha=1` |
| 撕裂尾扫描 | 已完成 | 215 个字节前缀全部落回合法前缀状态，0 rejected |
| 失败最小化 | 已完成 | 8 步缩到 1 步：`put delta=4`，9 次重跑 |
| 机器可读报告 | 已完成 | `--json` 输出 campaign / torn-tail / shrink 报告 |
| 确定性生成 workload | 已完成 | xorshift32 按 seed 生成；32 个 seed × 24 步；safe 32/32，负对照检出 32/32 |
| 可运行快速上手 | 已完成 | `examples/quickstart`：含批量提交、安全与不安全对比、torn-tail；自证 `QUICKSTART: PASS` |
| 真实存储引擎 adapter | 未开始 | v0.2：先适配 regolith，再接受第二个独立引擎 |
| 调用内故障注入 | 未开始 | 当前语义是“第 k 步已返回后崩溃”，不声称覆盖函数执行中间 |

更细的验收记录见 [docs/acceptance.md](docs/acceptance.md)，固定输出快照在 [docs/evidence/](docs/evidence/)。

## 架构

```text
workload: Put / Delete / Batch / Flush
            │
            ▼
   WalStore ────────► CrashFs
   (sync_each /       working state + durable state
    no_sync)                 │
                             │ crash_image() after each boundary
                             ▼
                 recover_wal_image()
                 scan complete CRC frames only
                             │
                  compare with acknowledged state
                             │
              pass? ──yes──► next boundary
                │
                no
                ▼
       failure detail + shrink ──► minimal script / JSON report
```

核心文件：

| 文件 | 职责 |
|---|---|
| [`crashfs.mbt`](crashfs.mbt) | 一个小的确定性文件命名空间模型；区分 working 与 durable 状态 |
| [`wal.mbt`](wal.mbt) | `MCR1` 记录格式、CRC32、前缀扫描、reference `WalStore` |
| [`campaign.mbt`](campaign.mbt) | 枚举崩溃边界、恢复检查、torn-tail 扫描、1-minimal shrinker |
| [`report.mbt`](report.mbt) | 文本 / JSON 报告，以及最小脚本输出 |
| [`cmd/main/main.mbt`](cmd/main/main.mbt) | 可运行 CLI：`selftest` / `demo` / `torn` / `shrink` / `stress` |

## 关键语义（避免“绿了但测错东西”）

`CrashFs` 同时维护：

- **working state**：进程现在的视图，写入后立即能读到；
- **durable state**：下一次崩溃后可能留下的视图。

`write` / `truncate` / `create` / `remove` / `rename` 只改 working state。

`sync_file(path)` 才把该 inode 的当前字节写入 durable content。

`sync_dir()` 才把当前 name → inode 映射写入 durable namespace。

`crash_image()` 只返回 durable state，因此未同步数据会丢失，新文件名可能消失，旧文件可能“复活”。

`run_campaign` 在自己的预期模型中应用每一步，然后把 `scan_wal(crash_image)` 得到的可见状态与预期比较。`NoSync` 不是“建议模式”，而是**故意缺失 `fsync` 的负对照**：如果连它都能通过，harness 就没有发现能力。

详细边界、状态机和不是目标的事项见 [docs/design.md](docs/design.md)。

## 最小示例

```moonbit
let steps = [
  @mooncrash.Step::Put("alpha", "1"),
  @mooncrash.Step::Delete("old"),
  @mooncrash.Step::Flush,
]

let good = @mooncrash.run_campaign(steps, @mooncrash.Durability::SyncEach)
assert_true(good.failure_free())

let negative_control = @mooncrash.run_campaign(
  [@mooncrash.Step::Put("alpha", "1")],
  @mooncrash.Durability::NoSync,
)
assert_true(!negative_control.failure_free())
println(negative_control.to_json())
```

完整可运行示例就是 `cmd/main`；所有库代码只依赖 MoonBit 标准库，没有第三方依赖，也不修改编译器或 `moon`。

## 路线图

- **v0.1**：可运行闭环、内置负对照、可复现报告、初审材料。
- **v0.1.1（本提交）**：原子批处理 step、seeded workload 与 `stress`、quickstart、JSON/畸形输入测试。
- **v0.2**：`CrashFs` 上加入调用内/部分写入的崩溃计划；提供真实落盘 adapter，并对 regolith 或另一个独立 MoonBit 存储实现接入；保持 `NoSync` 和缺失 `sync_dir` 两类负对照。
- **v1.0**：稳定报告 schema、可复用的 storage adapter 接口、自动识别已确认状态的约定、CI action/失败 fixture 导出。

## Hackathon 申报材料

- [初审申报文案（可直接粘贴）](docs/initial-review.md)
- [设计与边界](docs/design.md)
- [真实存储 adapter 契约（v0.2 设计）](docs/adapter-contract.md)
- [验收记录](docs/acceptance.md)
- [变更记录](CHANGELOG.md)
- 许可证：[Apache-2.0](LICENSE)

项目名称：**MoonCrash**

参与赛季：**2026 MoonBit 黑客松 · 12 月赛**

方向：**开发者工具 / 基础软件可靠性**

AI 可用于编码与文档，本仓库的关键设计取舍、负对照和已知限制均保留了可检查的文件与命令；提交者应能独立解释这些决定。
