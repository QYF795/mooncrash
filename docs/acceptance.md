# MoonCrash v0.5.0 验收记录

本文件记录结项候选版本的可复核结果。机器产生的原始文本/JSON 在 [docs/evidence/](evidence/) 中；所有数字均来自实际运行，不使用手填的“预期值”充当证据。

## 1. 环境与范围

- 本地验证：Windows x64；moon `0.1.20261207`、moonc `v1.0.0-rc2+ca74ebe6d`、moonrun `0.1.20261207`。
- 远端 CI 使用官方 setup 的最新稳定工具链；最新成功 run 见 README 徽章。
- 参考引擎：MoonCrash 的 MCR1 reference WAL。
- 真实引擎 1：pinned `QYF795/regolith@0.5.2`（Mooncakes），只通过公开 API 与 `Storage::Memory`。
- 真实引擎 2：pinned `Nanaloveyuki/vellum@0.5.1`（Mooncakes），只通过公开 native API 与真实磁盘 page file / WAL。
- 分发：`QYF795/mooncrash` 核心 module 0.5.0 零第三方依赖；两个独立 module `QYF795/mooncrash-regolith@0.5.0` 与 `QYF795/mooncrash-vellum@0.5.0` 可选安装。仓库 `moon.work` 同时包含这三个 member。
- 核心 `moon.mod` 没有任何 `import`；regolith 与 vellum 仅出现在各自 adapter module 的依赖里。`moon tree` 对核心显示 `(no dependencies)`；`moon -C adapters/regolith tree` 显示 core + regolith → moonbitlang/x。
- 核心发布包使用 `.moonignore` 排除 `/adapters/` 与 `/moon.work`；`moon -C . publish --dry-run` 对解压包校验通过，包内文件数 58、无 `adapters/` 条目。

## 2. 全量测试

```bash
moon check --target all --deny-warn
moon test --target all --deny-warn
moon test --target all --release --deny-warn
```

结果（[evidence/tests.txt](evidence/tests.txt)）：

```text
Total tests: 34, passed: 34, failed: 0. [wasm]
Total tests: 34, passed: 34, failed: 0. [wasm-gc]
Total tests: 34, passed: 34, failed: 0. [js]
Total tests: 36, passed: 36, failed: 0. [native]
```

workspace 根运行 `moon test --target all` 会覆盖三个 module；共 **138 次 target-test** 通过（wasm 34 + wasm-gc 34 + js 34 + native 36）。测试分布：

- `crashfs_test.mbt`（4）：working/durable、文件 sync、目录屏障、rename/remove/recreate、truncate。
- `wal_test.mbt`（8）：MCR1 round trip、原子 batch、损坏/截断/垃圾尾、安全策略 vs NoSync、torn-tail、边界/调用内计数、保形 shrink、JSON。
- `inflight_test.mbt`（2）：SplitBatch 的边界全过而调用内失败；in-flight shrink 保留 `in_flight:discontinuity`。
- `stress_test.mbt`（3）：seed 确定性及类别覆盖；seed 1 的跨后端 golden；32 seeds 的 safe/NoSync/SplitBatch 汇总。
- `report_wbtest.mbt`（2）：campaign v2 / torn-tail / shrink v2 用 core `@json.parse` 反向解析核对。
- `robustness_test.mbt`（2）：超大 payload 长度停在帧头；64 组伪随机 bytes 不恢复任何记录。
- `negative_controls_test.mbt`（7）：正确 rename-publish 通过且漏 `sync_dir` 被拒；错误覆盖被拒；partial-write showcase 221/221、Batch 107/107、seed 7 生成 workload 748/748；新控件 JSON schema；两个新控件的保形 shrink。
- `adapters/regolith/adapter_wbtest.mbt`（6）：24/24（8 boundary + 16 adapter-level in-flight）；无 flush 负对照；regolith v2 JSON 与共同 adapter v1 JSON；32 seeds × 24 步的 768 boundary + 1536 in-flight；FailpointStorage TornWrite 探针恢复 before；Stale-expectation AdapterReport 的共享 shrink 8→2 保 `boundary:unexpected`。
- `adapters/vellum/adapter_wbtest.mbt`（2，仅 native）：真实磁盘文件 + 新 Db reopen 37/37（9 boundary + 28 adapter-level in-flight）；未提交 put 负对照；共同 adapter v1 JSON。

## 3. 内建自检（11 个硬断言）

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
7. shrink 保留 `in_flight:discontinuity`；
8. 正确的 rename-publish（含 `sync_dir`）通过全部 boundary 与 in-flight；
9. 漏 `sync_dir` 的 rename-publish 负对照被拒；
10. 错误覆盖 WAL 负对照被拒；
11. partial-write oracle 接受每次 write 的每个记录字节前缀（7 write calls、221/221）。
任何一项失败，CLI 返回非零退出码。原第 12 项 regolith `FailpointStorage` TornWrite 探针现位于 `QYF795/mooncrash-regolith` 的 `adapter_wbtest.mbt`（仍是通过的核心证据），这是为了让核心 module 不依赖外部引擎。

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

## 5. 新增负对照与通用部分写 oracle

```bash
moon run cmd/main --target wasm-gc -- controls
moon run cmd/main --target wasm-gc -- partial
```

实际输出（[evidence/controls.txt](evidence/controls.txt)、[evidence/partial.txt](evidence/partial.txt)）：

```text
MoonCrash negative controls
rename_publish_synced: 24/24 checks passed (boundary 9/9, in-flight 15/15), detected=false, first=none
rename_publish_missing_sync_dir: 2/17 checks passed (boundary 1/9, in-flight 1/8), detected=true, first=missing alpha=1
wrong_overwrite_truncate_to_latest: 7/24 checks passed (boundary 2/9, in-flight 5/15), detected=true, first=missing alpha=1
CONTROLS: PASS

MoonCrash partial-write oracle
partial-write: 221/221 record byte-prefix cuts recover legally across 7 write calls, 0 rejected
```

- **目录同步漏调**：独立的 `rename_publish_control` 用小 WAL 状态机，每步 `create wal.next -> write -> sync_file -> rename -> (sync_dir)`。正确 `Synced` 24/24；故意漏最终 `sync_dir` 的 `MissingSyncDir` 只有 2/17，被 boundary + in-flight 拒。它验证的是文件已 fsync 但目录项仍旧的旧 inode 场景，不是只写单元测试注释。
- **错误覆盖**：`wrong_overwrite_control` 每步 `truncate` 到旧/新较大长度，再从 offset 0 覆盖当前记录，不复用 append；旧尾和新记录覆盖导致更早历史丢失。只有 7/24，被拒，首差异 `missing alpha=1`。
- **逐次 write 的部分写**：`partial_write_report` 不只是扫描一份最终 WAL 的 215 cuts。它在每一次 commit 的 write 位置把当前 record 的每个字节前缀（含 0 与完整长度）拼到之前合法 WAL 上。showcase 共 7 个 write calls、**221/221** cuts；`batch_workload` 2 个 write calls、**107/107**；`generated_workload(7, 24)` 22 个 write calls、**748/748**。所有 `cut < record_len` 必须恢复到 before-state，`cut == record_len` 必须恢复到 after-state；0 rejected。
- **新控件 JSON/shrink**：`controls --json` 输出 `mooncrash.controls.v1`（内嵌三个 `mooncrash.negative_control.v1`），`partial --json` 输出 `mooncrash.partial_write.v1`。`minimize_rename_publish_control` 将漏 `sync_dir` 的失败 8→1 steps（9 trials，保 `boundary:missing`）；`minimize_wrong_overwrite_control` 将错误覆盖的失败 8→2 steps（10 trials，保 `boundary:missing`），最小为 `put gamma=3; put delta=4`。

### JSON Schema 资产

[`schema/mooncrash-reports.schema.json`](../schema/mooncrash-reports.schema.json) 是显式 Draft 2020-12 bundle，覆盖 campaign、torn-tail、shrink、stress、selftest、demo、adapter、regolith v2、negative_control、controls、partial_write。由 `tools/validate_schemas.py` 使用真正的 `jsonschema.Draft202012Validator` 校验；当前 `docs/evidence/*.json` 全部通过，包括专门生成的 [evidence/adapter.json](evidence/adapter.json)（`mooncrash.adapter.v1`，24/24 checks，signature=null）。共 7 个 evidence JSON 通过。

## 6. 真实引擎 adapter 1：regolith 0.5.2

```bash
moon -C adapters/regolith run examples/regolith_demo --target wasm-gc
moon -C adapters/regolith run examples/regolith_demo --target wasm-gc -- --json
moon -C adapters/regolith run examples/regolith_demo --target wasm-gc -- --contract-json
```

实际输出：

```text
MoonCrash x regolith@0.5.2 - real engine adapter demo
regolith@0.5.2: 24/24 checks passed (8/8 confirmed flush boundaries + 16/16 in-flight), 0 failed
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
- **适配器级 in-flight**：adapter 的每个 step 由 `Db::write`、`Db::flush` 两次公开调用组成；`commit_recording` 在这两个子调用返回后各记录一次 durable 快照、从新 `MemoryStorage` 恢复并核对 before/after。8 步共 16 个 in-flight 点，16/16 通过；不是笼统地称为“引擎内部每次 write 全覆盖”。
- **真实引擎 torn-写探针**：用 regolith 官方 `FailpointStorage::arm_on(FaultKind::TornWrite, "WAL")`，先提交 `alpha=1`，再对第二个事务触发 WAL 半写；`fired=true, error_seen=true`，恢复结果正是 before `alpha=1`，探针通过。该探针已进 `selftest`；它是官方故障注入点之一，不等于枚举全部 storage write。

JSON：`mooncrash.regolith.v2`，在 v1 的 engine、storage、durability_contract、peaks/final file 基础上增加 `in_flight_total/passed/failed`、`total_checks`、`passed_checks` 与逐点 `in_flight_points`，见 [evidence/regolith.json](evidence/regolith.json)。`RegolithReport::to_adapter_report().to_json()` 还输出统一的 `mooncrash.adapter.v1`。

**共享报告契约：** [`adapter_contract.mbt`](../adapter_contract.mbt) 定义 engine-neutral `AdapterReport`（复用 `CrashPoint`、`InFlightPoint`、`failure_signature_of_checks`），两种 adapter 都提供 `to_adapter_report()`；该报告带 `boundary_*`、`in_flight_*`、`failure_free`、`failure_signature` 与 `mooncrash.adapter.v1` JSON。适配器级逐次 write 的穷举与 adapter 专属 shrink 仍未做成完全通用 trait。

真实引擎的 seeded stress：

```bash
moon -C adapters/regolith run examples/regolith_stress --target wasm-gc
```

输出：`regolith stress: 768/768 confirmed boundaries and 1536/1536 in-flight checks passed across 32 campaigns (seed 1..32, 24 steps each), 0 failed`；compaction 文件峰值 `L0=1, L1=2, L2=2`。这 32 个 workload 直接复用 MoonCrash 的确定性 seed 生成器，并逐层转换为 regolith 的 confirmed WriteBatch + flush 事务；每个边界仍从新 MemoryStorage 真实重新打开。

原始输出：[evidence/regolith_stress.txt](evidence/regolith_stress.txt)。

**边界声明：** 这里只用 regolith 的 `Storage::Memory` 与 confirmed-flush（进程级）契约；不证明 OS 级 fsync 或硬件掉电。新增的是适配器级子调用 in-flight（`Db::write`/`Db::flush`）和一个官方 TornWrite-WAL 故障探针；没有枚举 `Db::write`/`Db::flush` 内部每一次 storage write。

## 7. 真实引擎 adapter 2：vellum 0.5.1（native 真实文件）

```bash
moon -C adapters/vellum run examples/vellum_demo --target native
```

实际输出（[evidence/vellum_demo.txt](evidence/vellum_demo.txt)）：

```text
MoonCrash x vellum@0.5.1 (native, real files) - second real engine demo
vellum@0.5.1 (native): 37/37 checks passed (9/9 confirmed transaction boundaries + 28/28 in-flight), 0 failed
  real disk files: max 2 files, main peak=8192 bytes, final main=8192 bytes
uncommitted-put control: caught=true; expected ghost=1, recovered empty=true
VELLUM ADAPTER: PASS
```

- 原生 vellum 是独立的 MoonBit 嵌入式 KV：页文件 + sibling `.wal`，`open/begin/put/delete/commit/close` 均为 async、仅 native 的磁盘 API。
- `VellumAdapter` 每一个 step 都用真实 `Db` 事务：`begin -> put/delete -> commit -> close`。commit 内部写并 sync WAL、写并 sync 页、再清空并 sync WAL。
- 每个 boundary 用 `@fs.read_binary` 捕获真正的 page file + `.wal` bytes（最多 2 个真实文件）；写入一个复用但每次清空重建的 scratch 目录，调用真实 `@vellum.open` 并重建一个新 `Db`，用公共 `scan_prefix` 游标读回全量状态。目录优先使用系统 temp；当 native 进程无法写系统 temp（本机曾出现）时回退到 `MOONCRASH_VELLUM_TMPDIR` 或 cwd 下的 `.mooncrash-vellum-*`，并在结束后清理。
- 9 步 showcase：**9/9 confirmed transaction boundaries + 28/28 adapter-level in-flight**；main 文件最大/最终 8192 bytes。in-flight 在 `begin` 后、事务修改后、`commit` 后、`close` 后各记录公开子调用之间的 durable 快照，允许 before 或 after。
- `uncommitted_put_control` 故意只 `put` 不 `commit`，关闭后重开：`ghost=1` 消失，`caught=true`。这不是 vellum 缺陷，而是确认边界负对照。
- `supported_targets = "native"`；dependency `Nanaloveyuki/vellum@0.5.1` 固定版本、未修改引擎源码。

**边界声明：** vellum 的 API 是 async、native-only，真实 page 文件、WAL 与 OS fsync 可用；本 adapter 验证已 commit 边界及适配器公开子调用之间的 in-flight，没有在 vellum 的 `Txn::commit` 内部逐次 fs write 上注入 in-flight（该暂停点不是公开 API）。

## 8. Quickstart

```bash
moon run examples/quickstart --target wasm-gc
```

输出：`safe: 15/15 checks passed (6/6 boundary + 9/9 in-flight)`；`NoSync: 5/11 checks passed (2/6 boundary + 3/5 in-flight), 6 failed`；`torn_tail: 138/138`；`QUICKSTART: PASS`。

## 9. CI 与可复现性

- GitHub Actions 每个 push：`moon check --target all --deny-warn`、`moon fmt` diff gate、`moon test --target all`、`moon test --target all --release`、`selftest`、`stress`、`quickstart`、`controls`、`partial`、regolith demo/stress、vellum native demo、`tools/validate_schemas.py`（安装 `jsonschema` 后用真正的 Draft202012Validator）。
- required runner：Ubuntu、Windows 通过。macOS 仅通过单独的 `.github/workflows/macos_optional.yml` 手动 `workflow_dispatch` 运行：2026-12-27 实测多个自动 attempt 在 GitHub macOS 队列 15 分钟后被自动取消，而且 `continue-on-error` 对 cancelled job 并不阻止整个 run 失败；v0.2.0 有一次三平台全成功，v0.1.1 也三平台通过。为免 runner 容量把必过 CI 错误标红，push/PR 不再运行 macOS。
- `.gitattributes` 固定 LF，降低 Windows `moon fmt` 行尾噪声。
- 版本、命令和证据：`docs/evidence/versions.txt`、`dependency_tree.txt`（核心 `(no dependencies)` 与两个 adapter module 的依赖树）、`tests.txt`、`release_tests.txt`、`selftest.txt`、`selftest.json`、`demo.txt`、`demo.json`、`stress.txt`、`stress.json`、`quickstart.txt`、`controls.txt`、`controls.json`、`partial.txt`、`partial.json`、`regolith.txt`、`regolith.json`、`adapter.json`、`regolith_stress.txt`、`vellum_demo.txt`。

## 10. 承诺完成度

| 申报书承诺 | 交付结果 |
|---|---|
| 第 1 周：真实存储 adapter | regolith 0.5.2 adapter；8 步 24/24 checks + seeded 2304/2304（768 boundary + 1536 in-flight）；真实 compaction；unflushed 控制被抓 |
| 第 2 周：第二独立引擎 + 更多负对照 | **第二个真实引擎 vellum 0.5.1**（native 真实页面文件 + WAL，37/37）；`SplitBatch`、漏 `sync_dir`、错误覆盖、unflushed/uncommitted put；新控件的 JSON + 保形 shrink |
| 第 3 周：调用内/部分写语义与保形 shrink | 参考 `CrashFs` in-flight、两个真实 adapter 的适配器级 in-flight、regolith FailpointStorage TornWrite；**逐次 write record 字节前缀 showcase 221/221、Batch 107/107、seed7 748/748**；`failure_signature` 保形 shrink |
| 第 4 周：稳定 schema、CI、文档、演示 | 正式 JSON Schema bundle（Draft 2020-12）+ 真实 `jsonschema` 校验全部 evidence（7/7，含 adapter.v1）；四后端 34/34/34/36 tests（138 次）；required CI（Ubuntu/Windows）+ 手动 macOS 观察项；Mooncakes 0.5.0 核心包 + 0.5.0 adapter modules；结项报告和证据 |

更完整的“承诺→验收”解释见 [final-report.md](final-report.md)。

## 11. 必须如实保留的限制

- 两个真实 adapter 覆盖 confirmed 边界和适配器公开子调用的 in-flight：regolith = confirmed flush + `Db::write` / `Db::flush` 之间；vellum = confirmed transaction + `begin` / 修改 / `commit` / `close` 之间。**没有**枚举引擎内部每一次 storage write；regolith 只有一个官方 `FailpointStorage` TornWrite-WAL 探针，vellum 没有 commit 内部暂停点（它是私有 API）。参考 WAL 的 `CrashFs` in-flight 与字节前缀 partial-write 仍是通用全枚举的部分。
- adapter 专属 shrink 入口已存在（`minimize_regolith_workload` / `minimize_vellum_workload`）；safe workload 验证 `signature=None`、不缩小。共享 `minimize_adapter_steps` 另用一个**真实的 regolith 报告 + 合成的“边界期望滞后一步”错误**做了反例：8→2 steps、10 trials、保 `boundary:unexpected`（`delete alpha` / `put delta=4`）。这证明共享 shrink 可作用于失败 AdapterReport，但该失败来自测试注入的错误期望，**不是真实引擎的非人为 bug 反例**。
- `CrashFs` 不模拟真实内核/硬件撕裂与缓存写回；torn-tail 与 partial-write 是 WAL 字节前缀模型；vellum adapter 使用真实 OS 文件却仍不声称硬件掉电证明。
- in-flight 的合法状态集基于一个假定：一个 step 是一个调用者语义上的原子事务。对 `Batch`、单操作成立；对任意复合 API 需要 adapter 自己定义并披露其原子单位。真实 adapter 的 in-flight 是**适配器级子调用**，与内部 storage write 级不是同一粒度。
- 所有 PASS 都是有限测试证据，不是形式化证明，也不等于任意输入、并发或真实存储下的全称安全。
