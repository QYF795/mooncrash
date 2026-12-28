# MoonCrash v0.5.0 结项报告

> 结项候选版本，日期 2026-12-28。以下“已通过”均指仓库中可复跑的检查，不代表主办方已经完成正式验收。

## 1. 一页结论

MoonCrash 已经从一个参考 WAL 原型，发展为同时覆盖**步骤返回后的已确认边界**和**步骤执行中的调用内边界**的崩溃一致性测试器。它交付了：

- 真实 MoonBit 存储引擎 **regolith 0.5.2** 的 adapter、测试与 demo；
- 第二个真实 MoonBit 存储引擎 **vellum 0.5.1** 的 native 文件 adapter、测试与 demo；
- 真实可触发的 L0/L1/L2 compaction 路径验证（Storage::Memory，confirmed-flush 合约）；
- 参考 WAL 的三个策略，加上漏 `sync_dir` 的 rename-publish 和错误覆盖 WAL 两个独立负对照；
- 对每次 write 的每个 record 字节前缀的 partial-write oracle（showcase 221/221、Batch 107/107、seed7 748/748）；
- 共享的 `AdapterReport` / `CrashPoint` / `InFlightPoint` / `failure_signature` 契约；两个真实 adapter 的适配器级 in-flight；
- regolith 官方 `FailpointStorage` 的 TornWrite-WAL 真实引擎故障探针；
- 保 `failure_signature` 的缩小器；
- 核心 module 真正零第三方依赖；两个真实引擎 adapter 是独立 workspace modules（`QYF795/mooncrash-regolith` / `QYF795/mooncrash-vellum`），不进入核心依赖图；
- 34/34/34/36 个测试通过 wasm/wasm-gc/js/native（138 次 target-test）、11 个核心 selftest 断言、32-seed stress 和 required CI（Ubuntu/Windows，macOS 为手动观察项）；
- 正式 Draft 2020-12 JSON Schema bundle + `jsonschema` 对全部 evidence 的真实验证。

**最重要的一条结果不是“全绿”，而是“该红的一定红”：** `SplitBatch` 让 4/4 个整步边界通过，却因 in-flight 检查在 3 个调用内点失败而被拒绝；`NoSync` 的 17 个检查失败 12 个；regolith 的无 `flush` 控制丢失 `ghost=1` 被抓。

## 2. 申报承诺 → 已完成交付

### 第 1 周：接真实存储 adapter

**交付：** `adapters/regolith/`、`adapters/regolith/examples/regolith_demo/`、`adapters/regolith/examples/regolith_stress/`、4 个 adapter 测试。

- 只通过公开 API：`WriteBatch`、`Db::write`、`Db::flush`、`list/read`、`Db::open_with_options`、`Db::scan`。
- 每个 step 是一个 atomic `WriteBatch` + `flush`；`flush` 返回是 regolith 文档声明的 process-crash durability 确认点。
- crash image = `Storage::Memory` 中所有文件的按名副本；恢复 = 新建 MemoryStorage + 真实重新打开。
- 8 步 workload（单键写、删、原子混合 batch、覆盖、再写入）覆盖 L0→L1 和 L1→L2 compaction。
- **结果：** 24/24 checks = 8/8 confirmed-flush 边界 + 16/16 适配器级 in-flight；运行中文件峰值 L0=1、L1=1、L2=1，最终 L2=1；`unflushed_put_control.caught=true`。
- **补充压测：** 32 个确定性 seed × 24 步 = 768 boundary + 1536 in-flight = **2304/2304**；文件峰值 L0=1、L1=2、L2=2。
- **真实引擎故障探针：** regolith 官方 `FailpointStorage::arm_on(TornWrite, "WAL")` 在第二事务 WAL 写入处触发，`fired=true,error_seen=true`，恢复为 before 的 `alpha=1`，探针通过。
- **分发：** 核心 `moon add QYF795/mooncrash@0.5.0`；真实引擎 adapter 需另加 `moon add QYF795/mooncrash-regolith@0.5.0` / `moon add QYF795/mooncrash-vellum@0.5.0`。核心 `moon.mod` 无 `import`，零第三方依赖已是结构事实。

### 第 2 周：第二个独立真实引擎与更多负对照

**交付：**

- 独立的参考 MCR1 WAL（MoonCrash 自己实现）与真实 regolith 引擎、第二个真实引擎 vellum 0.5.1；
- **vellum adapter（native 真实文件）**：每个 step 一个真实 `begin -> put/delete -> commit -> close`；boundary 复制真实 page file 和 `.wal` 字节到新 scratch 目录，重新 `@vellum.open`、以新 `Db` 的游标读回。showcase **37/37** checks（9 confirmed transaction boundaries + 28 适配器级 in-flight），main file 最大/最终 8192 bytes，最多 2 个真实文件；`uncommitted_put_control.caught=true`。
- `Durability::NoSync`：确认写入未 fsync，展示“返回了但没持久化”；
- `Durability::SplitBatch`：把 Batch 拆成多次同步的单操作 record，展示“整步返回后正确，但调用内已泄露部分事务”；
- regolith `unflushed_put_control`：把未 flush 的 put 返回误当确认点，抓到 ghost 消失；
- `rename_publish_control(Synced)`：每步 create → write → sync_file → rename → sync_dir，**24/24** boundary+in-flight 全过；同一实现漏掉最终 `sync_dir` 后只有 **2/17** 通过，被 oracle 判失败（boundary 1/9、in-flight 1/8）。
- `wrong_overwrite_control`：每步从 offset 0 在旧 WAL 槽上覆盖当前记录，不 append；只有 **7/24** 通过（boundary 2/9、in-flight 5/15），被拒，首差异 `missing alpha=1`。
- 新控件都输出 `mooncrash.negative_control.v1` JSON；`controls --json` 汇总为 `mooncrash.controls.v1`。`minimize_rename_publish_control` 8→1（9 trials）保 `boundary:missing`；`minimize_wrong_overwrite_control` 8→2（10 trials）保 `boundary:missing`。

### 第 3 周：调用内/部分写语义与保形 shrink

**调用内语义：** `CrashFs` 在每次会修改文件的调用后记录当时的 durable 镜像；`run_campaign` 在步骤内部取这些镜像，允许恢复结果等于 `before` 或 `after`，拒绝任何中间子集。`Campaign` 的 schema v2 分开报告 boundary 与 in-flight 计数。

**结果：**

- showcase + `SyncEach`：**24/24** checks（9 boundary + 15 in-flight）。
- showcase + `NoSync`：**5/17** pass，12 fail（boundary 7 fail + in-flight 5 fail）。
- `batch_workload` + `SplitBatch`：**boundary 4/4 全过**，但 **in-flight 5/8**（3 fail），整体拒绝。
- 32 seeds × 24 步 safe：**2265/2265** checks 通过；NoSync 32/32 在最后边界被抓；SplitBatch 有 26/32 被 in-flight 检查抓到。
- **真实 adapter 的适配器级 in-flight：** regolith 在 `Db::write` 后、`Db::flush` 后各记录一次，8 步 16/16；vellum 在 `begin` 后、事务修改后、`commit` 后、`close` 后记录，9 步 28/28。都只覆盖适配器公开子调用之间，不宣称枚举引擎内部所有 storage write。

**部分写：** `torn_tail_report` 取完整 WAL 的每个字节前缀运行严格前缀扫描，**215/215** 个前缀都恢复为合法状态（完整 record 或前一条 record 的已确认状态），不会应用半条 record。它仍是 WAL 字节级前缀模型，不冒充真实内核全部撕裂写语义。

**逐次 write 的 partial-write oracle：** `partial_write_report` 在每个 commit 的 write 位置，把当前 record 的每个字节前缀（0 到完整长度）拼到之前的合法 WAL 上；`cut < record_len` 必须恢复到 before，完整长度必须恢复到 after。覆盖 showcase **7 writes/221 cuts**、`batch_workload` **2 writes/107 cuts**、`generated_workload(7,24)` **22 writes/748 cuts**，全部 1076/1076 accepted、0 rejected。

**共享 adapter 报告契约：** 新增 `AdapterReport`，两种 adapter 都转为同一 `CrashPoint`/`InFlightPoint` 结构、共用 `failure_signature_of_checks` 和 `mooncrash.adapter.v1` JSON；`regolith.v2` 也包含 in-flight 计数与逐点结构。这个报告契约不等于一个通用执行 trait：adapter 仍有各自的 async/sync runner、独立 report 类型与专属 shrink 函数。

**保形 shrink：**

- `failure_signature` 区分 `boundary:missing`、`boundary:value_mismatch`、`boundary:unexpected`、`in_flight:discontinuity`。
- NoSync showcase：保留 `boundary:missing`，8→1 step（9 trials，最小 `put delta=4`）。
- SplitBatch batch workload：保留 `in_flight:discontinuity`，3→1 step（4 trials，最小为首个 Batch）。
- `ShrinkResult.signature` 和 `mooncrash.shrink.v2` 报告记录签名；选择候选时只接受同签名失败。

### 第 4 周：稳定 schema、CI、文档和演示

**交付：**

- JSON schema：`schema/mooncrash-reports.schema.json`（Draft 2020-12）覆盖 campaign、torn-tail、shrink、stress、selftest、demo、adapter、regolith v2、negative_control、controls、partial_write；`tools/validate_schemas.py` 用真 `jsonschema` 校验当前全部 evidence；
- 报告使用 core `@json.parse` 的测试与独立 Python 解析验证；
- 测试在 wasm / wasm-gc / js 各 **34** 个、native **36** 个全部通过（共 **138 次 target-test**）；
- GitHub Actions：`moon check --target all --deny-warn`、fmt diff、`moon test --target all`、release tests、selftest、stress、quickstart、controls、partial、regolith demo/stress、vellum native demo。push/PR 必过 Ubuntu/Windows；macOS 仅通过单独的 `macos-optional` workflow 手动运行（hosted runner 容量可能取消排队 15 分钟的 job，v0.2.0 曾三平台全通过）。
- README、设计边界、adapter contract、验收记录、证据快照与 changelog 更新。

## 3. 可直接复核的命令

```bash
moon test --target all --deny-warn
moon run cmd/main --target wasm-gc -- selftest
moon run cmd/main --target wasm-gc -- demo
moon run cmd/main --target wasm-gc -- demo --json
moon run cmd/main --target wasm-gc -- stress
moon run examples/quickstart --target wasm-gc
moon -C adapters/regolith run examples/regolith_demo --target wasm-gc
moon -C adapters/regolith run examples/regolith_demo --target wasm-gc -- --json
moon -C adapters/regolith run examples/regolith_stress --target wasm-gc
moon run cmd/main --target wasm-gc -- controls
moon run cmd/main --target wasm-gc -- partial
moon -C adapters/vellum run examples/vellum_demo --target native
python -m pip install -r tools/requirements.txt
python tools/validate_schemas.py
```

预期关键输出与精确数字见 [docs/acceptance.md](acceptance.md)；原始文本/JSON 见 [docs/evidence/](evidence/)。

## 4. 关键主张的证据层级

| 主张 | 证据 | 不应外推为 |
|---|---|---|
| 参考 WAL 的 SyncEach 在边界/调用内都正确 | 24 checks，全过；4 后端 | 所有存储都正确 |
| 负对照真的能被抓到 | NoSync 12 fail；SplitBatch in-flight 3 fail；unflushed 控制 caught | 抓到了所有可能 bug |
| 撕裂尾不会导致半条记录恢复 | 215/215 字节前缀 | 硬件/内核所有部分写行为 |
| 每次 write 的部分记录不会生效 | partial-write showcase 221/221、Batch 107/107、seed7 748/748 cuts 合法 | 真实内核所有部分写行为 |
| shrink 保留失败类别 | 两个独立目标分别为 boundary:missing 与 in_flight:discontinuity | 全局最短或所有失败签名 |
| regolith 的 confirmed-flush 合约 | 真实 API、24/24（8 boundary + 16 adapter in-flight）、seeded 2304/2304、Failpoint TornWrite-WAL | fsync/硬件掉电、flush 内部每次 storage write |
| vellum 的 confirmed transaction 合约 | 真实 native page file + WAL、37/37（9 boundary + 28 adapter in-flight）、新 Db reopen | 硬件掉电、commit 内部每次 storage write |
| adapter 级 in-flight 与真实引擎故障 | regolith 16/16、vellum 28/28；regolith FailpointStorage TornWrite before 恢复 | 引擎内部每一次 storage write 全覆盖 |
| 正式 schema 合约 | Draft 2020-12 bundle 经 `jsonschema` 校验当前全部 evidence | 自动证明未来版本兼容 |
| CI 可复现 | Ubuntu/Windows required 全绿；macOS 为手动观察项；v0.2.0 / v0.1.1 曾三平台通过 | 主办方已验收 / macOS 永远可用 |

## 5. 结论与后续

本版本已经按原申报书四阶段交付了可运行、可测试、可复现的结项候选。它把“低层存储生态需要的不只是新实现，还需要能产出可信证据的验证层”做成了一个具体工具，并诚实地保留了边界：

- **结项交付边界：** 两个真实引擎 adapter（regolith 0.5.2 与 vellum 0.5.1 native 真实文件）、共享 adapter 报告契约、适配器级 in-flight、regolith 官方 Failpoint TornWrite 探针、逐次 write partial-write oracle、完整负对照集、正式 JSON Schema bundle。
- **明确不做：** 不修改引擎的持久化逻辑，不只挑有利边界，不把 memory/host fsync 模型写成硬件证明，不夸大 shrink 为全局最小；**没有完整枚举两个真实引擎内部每一次 storage write**。适配器仍是 sync/async 各自的 runner，尚未抽象成统一可执行 trait。
- **继续方向：** 完整内部 write 枚举；统一可执行 adapter trait；更多引擎与故障类别。
