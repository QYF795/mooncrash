# MoonCrash v0.2.1 验收记录

本文件记录结项候选版本的可复核结果。机器产生的原始文本/JSON 在 [docs/evidence/](evidence/) 中；所有数字均来自实际运行，不使用手填的“预期值”充当证据。

## 1. 环境与范围

- 本地验证：Windows x64；moon `0.1.20261207`、moonc `v1.0.0-rc2+ca74ebe6d`、moonrun `0.1.20261207`。
- 远端 CI 使用官方 setup 的最新稳定工具链；最新成功 run 见 README 徽章。
- 参考引擎：MoonCrash 的 MCR1 reference WAL。
- 真实引擎：pinned `QYF795/regolith@0.5.2`（Mooncakes），只通过其公开 API 与 `Storage::Memory`。
- 分发：`QYF795/mooncrash` 已发布 Mooncakes，0.2.1 为本次文档对应版本。
- 核心库只依赖 MoonBit core；regolith 只是可选 adapter 子包的第三方依赖。

## 2. 全量测试

```bash
moon check --target all --deny-warn
moon test --target all --deny-warn
```

结果（[evidence/tests.txt](evidence/tests.txt)）：

```text
Total tests: 25, passed: 25, failed: 0. [wasm]
Total tests: 25, passed: 25, failed: 0. [wasm-gc]
Total tests: 25, passed: 25, failed: 0. [js]
Total tests: 25, passed: 25, failed: 0. [native]
```

共 **100 次 target-test** 通过。测试分布：

- `crashfs_test.mbt`（4）：working/durable、文件 sync、目录屏障、rename/remove/recreate、truncate。
- `wal_test.mbt`（8）：MCR1 round trip、原子 batch、损坏/截断/垃圾尾、安全策略 vs NoSync、torn-tail、边界/调用内计数、保形 shrink、JSON。
- `inflight_test.mbt`（2）：SplitBatch 的边界全过而调用内失败；in-flight shrink 保留 `in_flight:discontinuity`。
- `stress_test.mbt`（3）：seed 确定性及类别覆盖；seed 1 的跨后端 golden；32 seeds 的 safe/NoSync/SplitBatch 汇总。
- `report_wbtest.mbt`（2）：campaign v2 / torn-tail / shrink v2 用 core `@json.parse` 反向解析核对。
- `robustness_test.mbt`（2）：超大 payload 长度停在帧头；64 组伪随机 bytes 不恢复任何记录。
- `adapters/regolith/adapter_wbtest.mbt`（4）：8/8 confirmed-flush 恢复；无 flush 负对照被抓；regolith JSON v1 解析及 compaction 覆盖；32 seeds × 24 步的生成式 confirmed-flush 压测 768/768。

## 3. 内建自检（7 个硬断言）

```bash
moon run cmd/main --target wasm-gc -- selftest
```

全部 PASS；输出见 [evidence/selftest.txt](evidence/selftest.txt)。断言覆盖：

1. `SyncEach` 通过所有 boundary 与 in-flight 检查；
2. `NoSync` 被拒；
3. 首个 `NoSync` boundary 失败恰为 step 1、`missing alpha=1`；
4. `SplitBatch` 整步 boundary 全过，但 in-flight atomicity 失败；整体不通过；
5. torn-tail 全字节前缀合法；
6. shrink 保留 `boundary:missing`；
7. shrink 保留 `in_flight:discontinuity`。

任何一项失败，CLI 返回非零退出码。

## 4. Demo：边界、调用内与负对照

```bash
moon run cmd/main --target wasm-gc -- demo
moon run cmd/main --target wasm-gc -- demo --json
```

| 检查 / 策略 | boundary | in-flight | 总结果 |
|---|---:|---:|---|
| `SyncEach`，8 步 showcase，9 个 boundary | 9/9 pass | 15/15 pass | **24/24 pass** |
| `NoSync` 负对照，同 workload | 2/9 pass | 3/8 pass | **5/17 pass，12 fail** |
| `SplitBatch` 对抗，3 步 batch workload，4 个 boundary | 4/4 pass | 5/8 pass | **9/12 pass，3 fail** |
| torn-tail 扫描 | — | — | **215/215** legal prefix，0 rejected |
| shrink（NoSync showcase） | — | — | 8→1 step，9 trials，signature=`boundary:missing`，最小为 `put delta=4` |
| shrink（SplitBatch batch workload） | — | — | 3→1 step，4 trials，signature=`in_flight:discontinuity`，保留首个 Batch |

关键反驳：SplitBatch 的 4/4 整步边界全绿，如果只有旧版 boundary oracle 会把它判为安全；新 in-flight oracle 在 step 1 op 2 抓到 `actual=[alpha=1]`，既不是 before `[]` 也不是 after `[alpha=11,beta=2]`。因此 in-flight 维度不是“多刷几个 PASS”，而是有可证明的检出增量。

JSON 顶层为 `mooncrash.demo.v2`；`safe`、`negative_control`、`split_batch_negative_control` 均为 `mooncrash.campaign.v2`，含 `boundary_*`、`in_flight_*`、逐点 expected/actual。`[evidence/demo.json](evidence/demo.json)` 用独立 Python `json.load` 解析通过。

## 5. Seeded stress

```bash
moon run cmd/main --target wasm-gc -- stress
moon run cmd/main --target wasm-gc -- stress --json
```

| 指标 | 实际值 |
|---|---:|
| seeds | 32（seed 1..32） |
| 每个 seed 的步骤 | 24，混合 Put/Delete/Batch/Flush |
| safe campaign | 32/32 通过 |
| safe boundary 检查 | 800，0 failed |
| safe in-flight 检查 | 1465，0 failed |
| NoSync 负对照在最后边界被检出 | 32/32 |
| SplitBatch：整步边界全过但 in-flight 失败 | 26/32 |
| 总检查数 | 2265 |

`stress_test.mbt` 还在四后端固定验证 seed 1 length 24 的逐行 golden script，防止整数跨平台差异悄悄改变 workload。`mooncrash.stress.v3` 原始输出见 [evidence/stress.json](evidence/stress.json)。

## 6. 真实引擎 adapter：regolith 0.5.2

```bash
moon run examples/regolith_demo --target wasm-gc
moon run examples/regolith_demo --target wasm-gc -- --json
```

实际输出：

```text
MoonCrash x regolith@0.5.2 - real engine adapter demo
regolith@0.5.2: 8/8 confirmed flush boundaries passed, 0 failed
  file peaks during run: L0=1, L1=1, L2=1; final L0=0, L1=0, L2=1
unflushed-put control: caught=true; expected ghost=1, recovered empty=true
REGOLITH ADAPTER: PASS
```

验证的是真实路径而不是 mock：

- 每步调用 `regolith.WriteBatch` + `Db::flush`，返回后才更新调用者 expected state；
- crash image 是 `Storage::Memory` 中按名字排序的完整文件集合（`@regolith.list/read`）；
- recovery 是**新的** `MemoryStorage` + 真实 `Db::open_with_options`，不是继续用原对象；
- 观测状态来自公开 `Db::scan()`；
- 8 步中触发了降低阈值的 L0→L1、L1→L2 compaction：运行峰值 L0=1、L1=1、L2=1，最终 L2=1；
- `unflushed_put_control` 故意误用确认边界（`put` 返回但不 `flush`），重新打开后 `ghost` 消失，control.caught=true。这是 adapter/契约控制，不是 regolith 的缺陷。

JSON：`mooncrash.regolith.v1`，包含 engine、storage、durability_contract、passed/failed、peaks/final files 和逐点 expected/actual，见 [evidence/regolith.json](evidence/regolith.json)。

真实引擎的 seeded stress：

```bash
moon run examples/regolith_stress --target wasm-gc
```

输出：`regolith stress: 768/768 confirmed boundaries passed across 32 campaigns (seed 1..32, 24 steps each), 0 failed`；compaction 文件峰值 `L0=1, L1=2, L2=2`。这 32 个 workload 直接复用 MoonCrash 的确定性 seed 生成器，并逐层转换为 regolith 的 confirmed WriteBatch + flush 事务；每个边界仍复用新 MemoryStorage 的真实重新打开路径。

原始输出：[evidence/regolith_stress.txt](evidence/regolith_stress.txt)。

**边界声明：** 这里只用 regolith 的 `Storage::Memory` 与 confirmed-flush（进程级）契约；不证明 OS 级 fsync、硬件掉电，也未对 regolith 的 `flush` 内部逐 storage write 做 in-flight 注入。in-flight oracle 的覆盖来自参考 WAL 的 `CrashFs` 路径。

## 7. Quickstart

```bash
moon run examples/quickstart --target wasm-gc
```

输出：`safe: 15/15 checks passed (6/6 boundary + 9/9 in-flight)`；`NoSync: 5/11 checks passed (2/6 boundary + 3/5 in-flight), 6 failed`；`torn_tail: 138/138`；`QUICKSTART: PASS`。

## 8. CI 与可复现性

- GitHub Actions 每个 push：`moon check --target all --deny-warn`、`moon fmt` diff gate、`moon test --target all`、`moon test --target all --release`、`selftest`、`stress`、`quickstart`。
- required runner：Ubuntu、Windows 通过。macOS 仅通过单独的 `.github/workflows/macos_optional.yml` 手动 `workflow_dispatch` 运行：2026-12-27 实测多个自动 attempt 在 GitHub macOS 队列 15 分钟后被自动取消，而且 `continue-on-error` 对 cancelled job 并不阻止整个 run 失败；v0.2.0 有一次三平台全成功，v0.1.1 也三平台通过。为免 runner 容量把必过 CI 错误标红，push/PR 不再运行 macOS。
- `.gitattributes` 固定 LF，降低 Windows `moon fmt` 行尾噪声。
- 版本、命令和证据：`docs/evidence/versions.txt`、`tests.txt`、`selftest.txt`、`demo.txt`、`demo.json`、`stress.txt`、`stress.json`、`quickstart.txt`、`regolith.txt`、`regolith.json`。

## 9. 承诺完成度

| 申报书承诺 | 交付结果 |
|---|---|
| 第 1 周：真实存储 adapter | regolith 0.5.2 adapter + 4 个测试 + 2 个可运行 demo；8/8 手写步骤 + 768/768 seeded stress confirm-flush；真实 compaction；无 flush 控制被抓 |
| 第 2 周：第二独立引擎 / 对抗 adapter + 更多负对照 | 参考 WAL 与 regolith 两个独立实现族；新增 SplitBatch 对抗策略；NoSync、SplitBatch、unflushed put 三类负对照 |
| 第 3 周：调用内/部分写语义与保形 shrink | 每次 fs mutation 的 in-flight 镜像；before/after 双允许集 oracle；SplitBatch 检出；`failure_signature` + 保形 shrink；torn-tail 字节前缀保留 |
| 第 4 周：稳定 schema、CI、文档、演示 | campaign v2 / shrink v2 / stress v3 / selftest v2 / demo v2 / regolith v1；四后端 25 tests；required CI（Ubuntu/Windows）+ 手动 macOS 观察项；Mooncakes 包；结项报告和证据 |

更完整的“承诺→验收”解释见 [final-report.md](final-report.md)。

## 10. 必须如实保留的限制

- 真实 adapter 只有一个（regolith），且只覆盖 confirmed-flush 边界；第二真实引擎和 per-engine in-flight 注入是后续工作。
- `CrashFs` 不模拟真实内核/硬件撕裂与缓存写回；torn-tail 是 WAL 字节前缀模型。
- in-flight 的合法状态集基于一个假定：一个 step 是一个调用者语义上的原子事务。对 `Batch`、单操作成立；对任意复合 API 需要 adapter 自己定义并披露其原子单位。
- 所有 PASS 都是有限测试证据，不是形式化证明，也不等于任意输入、并发或真实存储下的全称安全。
