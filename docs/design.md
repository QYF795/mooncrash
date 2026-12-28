# MoonCrash 设计与边界（v0.5）

## 目标与不变量

MoonCrash 检查已确认状态在“步骤返回之后”和“步骤执行中间”两类崩溃点上的恢复正确性：

1. **已确认持久性**：一个返回给调用者的 Put/Delete 或 confirmed-flush 事务，在它之后的任何边界崩溃检查中都必须仍在恢复结果里。
2. **原子性**：一个逻辑事务（例如多操作 `Step::Batch`）在任意崩溃点只能表现为完全未生效或完全生效，不能出现中间键值子集。
3. **无幽灵写入**：恢复结果不能包含调用者状态模型从未确认的键值。
4. **确定性**：给定步骤、策略和 seed，边界、恢复结果和缩小输出可复现。
5. **有检出能力**：故意缺失持久化屏障或破坏原子提交的实现必须被判失败。全是 PASS 的 oracle 不是好 oracle。
6. **签名保持**：缩小后的反例必须保留原始反例的粗粒度失败类型（见下文）。

## CrashFs：API 可见的持久性模型

`CrashFs` 是 flat namespace 的确定性模型。每个文件有稳定 `id`。它保存 working 状态（`files`）和 durable 状态（`durable_entries` + `durable_content`）。

| 调用 | working | durable |
|---|---|---|
| `create` / `remove` / `rename` | 立即改变 | 无变化，直到 `sync_dir` |
| `write` / `truncate` | 立即改变 | 无变化，直到 `sync_file` |
| `sync_file(path)` | 无变化 | 该路径当前 inode 的当前字节持久化 |
| `sync_dir()` | 无变化 | 当前路径映射整体持久化 |
| `crash_image()` | 无变化 | 返回当前 durable 的名字和字节 |

因此模型可以表达：写完未 fsync 的数据丢失；新文件 fsync 了但目录没 sync；rename 后目录没 sync 仍是旧名字；删除后重建同名但目录没 sync 时旧 durable inode 仍可“复活”。`crashfs_test.mbt` 覆盖这些情况。

### 调用内镜像记录

每个会修改文件的调用结束时，`CrashFs` 会把当时的 `crash_image()` 记录到当前步骤的 `recorded_images`。连续相同的镜像会被合并；调用 `begin_step_recording()` 开始新步骤，`take_recorded_images()` 取走记录。

记录的是 **durable 视图**，不是 working 视图。所以一个未 `sync_file` 的 `write` 记录的仍是旧的 durable 状态——这正是崩溃会留下的东西。`sync_file` 之后则记录新状态。任何在步骤内影响过 durable 状态的写屏障都会产生一个可检查的调用内崩溃点。

### 明确不模拟

- 扇区级撕裂写、页缓存写回顺序、ext4/XFS/NTFS 的实现细节；
- 掉电的硬件、控制器缓存、卷管理器；
- 进程崩溃与内核崩溃的区别；
- 文件锁、权限、目录树、并发线程；
- 真实内核在 `write` 内部只完成部分复制的过程（WAL 撕裂尾另由字节前缀扫描覆盖）。

模型中的“crash”严格指：丢掉最后一次成功持久化屏障之后所有修改，只保留 durable state。

## 参考 WAL 与三种策略

`WalStore` 是 harness 的可执行参考对象，不是要替代生产存储引擎。WAL 文件固定叫 `wal`。

帧格式（所有整数小端）：

```text
magic[4] = "MCR1" | payload_len:u32 | crc32(payload):u32 | payload
payload  = op_count:u32 | repeated(op_kind:u8, key_len:u32,
                                  value_len:u32, key, value)
```

- 一个 record 是一个原子提交。`Put` / `Delete` 是单操作提交；`Step::Batch` 把多个 `WalOp` 放进同一条 record。
- key / value 为 UTF-8；CRC-32 为 IEEE 802.3 reflected polynomial。它只做完整性检查，不是密码学认证。
- `scan_wal` 只应用完整、长度合法、CRC 正确、payload 可解码的帧；遇到第一个半帧、错 CRC、错 magic、非法 payload 或尾随垃圾即停止，返回此前的状态和 `valid_bytes`。
- CRC 覆盖整个 payload，因此一个事务的所有操作在恢复时一起生效；不存在“前一半已应用”的恢复结果。

| 策略 | 行为 | 角色 |
|---|---|---|
| `SyncEach` | 每个 record `write` 后 `sync_file("wal")` 再返回 | 正确基线，确认边界是步骤返回 |
| `NoSync` | 写完即返回，仅 `Flush` 步骤才 `sync_file` | 故意漏 fsync 的负对照：确认写入可丢 |
| `SplitBatch` | 把 `Batch(ops)` 逐个操作写成单条 record，并各自 `sync_file` | 故意破坏原子性的对抗策略：整步后状态正确，但调用内产生中间状态 |

`NoSync` 是“调用者已经拿到返回，却没有持久化保证”的错误契约；`SplitBatch` 是“整步返回后答案看起来对，但执行到一半已持久化部分事务”的错误契约。

## Campaign：边界与调用内两类检查

`run_campaign(steps, mode)` 有三类输出：

### 1. Boundary points（`Campaign.points`）

- `boundary 0`：workload 开始前；
- `boundary k`：前 k 个步骤都返回，下一步尚未执行。

在每个边界取 `crash_image()` 的 WAL 恢复状态，与按顺序应用所有已确认步骤的 expected model 比较。每个边界都记录 in-flight pending 之外的完整 expected/actual。

### 2. In-flight points（`Campaign.in_flight`）

对第 k 个步骤，假设它在执行中崩溃。调用者尚未得到返回，因此允许的恢复状态只有：

- **before**：第 k 步之前的已确认状态；
- **after**：第 k 步完全完成后的状态（提交可能已经 durable，但返回前进程死了）。

不允许出现任何既不是 before 也不是 after 的中间状态。`CrashFs` 记录的每个 durable 变化点产生一条 `InFlightPoint(step, operation, passed, detail, expected_before, expected_after, actual)`。这就是调用内原子性检查。

为什么 after 也合法：调用者没收到确认时，提交可能已持久化；恢复看到完整提交并不意味着有 bug。为什么仅 before/after：逻辑事务对调用者应原子，不能在半途持久化一个中间键值集合。

### 3. 汇总字段（schema `mooncrash.campaign.v2`）

`boundary_total/passed/failed`、`in_flight_total/passed/failed`、`total_checks/passed_checks/failed_checks`、`failure_free`。`failure_free` 只有在两类检查全部通过时为 true。旧 v1 只有 boundary；v2 明确拆分了两个维度，避免把“边界全过”误称为“安全”。

### Torn-tail scan（独立、非 Campaign）

`torn_tail_report(steps)` 用 `SyncEach` 生成完整 WAL 字节，然后对每个字节前缀（0..len）运行 `scan_wal`。每个恢复状态必须是某个已确认步骤前缀的合法状态——截在一条 record 中间不得产生半条记录。报告叫 **torn-tail scan**，不冒充完整崩溃模型。

## 失败签名与保形缩小

`failure_signature(campaign)` 返回粗粒度、稳定的失败类别：

- `boundary:missing`：恢复缺少已确认键；
- `boundary:value_mismatch`：键存在但值不同；
- `boundary:unexpected`：恢复出现 expected 没有的键；
- `in_flight:discontinuity`：调用内恢复既不是 before 也不是 after。

`minimize_workload` 的谓词从“还有任何失败”升级为“仍有相同的 `failure_signature`”。它用 greedy 1-minimal 删除步骤：每一步尝试删除，如果删除后签名仍相同则保留；删不动即停止。结果不保证全局最短，但必须保留失败类型。`ShrinkResult.signature` 和 JSON v2 报告都会记录签名。

例：showcase + `NoSync` 保留 `boundary:missing`，8→1 step（`put delta=4`，9 trials）。batch_workload + `SplitBatch` 保留 `in_flight:discontinuity`，3→1 step（只剩第一个 Batch，4 trials）。

## Regolith adapter：真实存储的已确认 flush 边界

可选包 [`adapters/regolith/`](../adapters/regolith/) 依赖固定版本 `QYF795/regolith@0.5.2`，只通过其公开 API 使用 `Storage::Memory`：

1. 每个 workload step 是 `WriteBatch` + `flush`（空 batch 则 flush）；调用者只在该步返回后把状态视为已确认。
2. `snapshot()` 通过 `@regolith.list/read` 按名字复制 storage 中所有文件，得到与引擎无关的 crash image。
3. `from_image(image)` 把文件写进一个全新的 `MemoryStorage`，再调用真实 `Db::open_with_options` 进行恢复；不是复用原 DB 对象，也不是假装恢复。
4. `observe()` 通过公开 `Db::scan()` 得到排序后的 live key/value 状态。

8 步 workload 覆盖单键 put/delete、原子混合 batch、覆盖/删除/重新写入。测试用降低的 compaction 阈值触发 L0→L1 与 L1→L2 路径；结果是 **24/24 checks = 8/8 confirmed-flush 边界 + 16/16 适配器级 in-flight**，运行中文件峰值 L0=1、L1=1、L2=1，最终 L2=1。

**adapter 的边界：**

- regolith 的公开 durability 文档只承诺 **flush 返回 = 进程级安全**；OS/掉电级（fsync）不承诺。adapter 因此只把 flush 返回作为确认边界，不声称硬件证明。
- **适配器级 in-flight**：adapter 的一个 step 由 `Db::write` + `Db::flush` 两次公开调用组成。`commit_recording` 在这两个子调用返回后各记录一次 durable 快照，按公共 before/after 规则检查（8 步 16 点）。它不是引擎内部每一次 storage write 的枚举。
- **官方 FailpointStorage 探针**：先正常提交 `alpha=1`，再用 `arm_on(FaultKind::TornWrite, "WAL")`，提交第二个事务 `beta=2`。`fired=true, error_seen=true`，恢复为 before `alpha=1`。这是一处真实引擎内部写故障（WAL torn），不是全套逐写故障注入。
- 不修改 regolith 的源码或逻辑来让测试通过；它只是一项 pinned 依赖，测试只调用公共 API。
- `unflushed_put_control` 故意把 `put` 返回当确认点但不 flush；重新打开后 `ghost` 消失，所以控制被“抓到”。这不是 regolith 的 bug，而是 adapter 没有误把未确认内存写当成持久化的证据。

## Vellum adapter：第二个真实引擎、真实文件

可选包 [`adapters/vellum/`](../adapters/vellum/) 依赖 pinned `Nanaloveyuki/vellum@0.5.1`。它标注 `supported_targets = "native"`，与 regolith 的 `Storage::Memory` 不同，直接使用磁盘上的 page file + sibling `.wal`：

1. 每个 step 打开真实 `Db`，`begin -> put/delete -> commit -> close`。commit 返回才成为已确认事务边界；`Flush` 是 no-op（vellum 的每个 commit 已 sync）。
2. `snapshot()` 用 `@fs.read_binary` 复制当前真实 page file 和 `.wal` 字节（最多 2 个文件）。
3. `from_image(image)` 把字节写入 **scratch 目录**；优先使用系统 temp，若 native 进程不能写 temp 则回退到 `MOONCRASH_VELLUM_TMPDIR` 或 cwd 下的 `.mooncrash-vellum-*`。`observe()` 在该目录调用真实 `@vellum.open`、`begin`、`scan_prefix(b"")` 读回全部键值，再 abort/close。每次重开用新的 Db 对象，scratch 目录复用但不保留上一次运行状态。
4. 测试对 8 步 showcase 检查 9 个边界（0 + step 1..8）+ 28 个适配器级 in-flight，结果 **37/37**，main 文件最大/最终 8192 bytes；`uncommitted_put_control` 只 `put` 不 `commit`，关闭重开后 `ghost` 消失、caught=true。

边界：vellum 只 native；验证 confirmed transaction boundary 以及 `begin` 后、事务修改后、`commit` 后、`close` 后这些**适配器公开子调用之间**的 in-flight，不在私有 `commit_until` 的内部停顿点注入，也不把真实 OS 文件系统当成硬件掉电证明。

## 更多负对照

### 漏 `sync_dir` 的 rename-publish

`rename_publish_control(steps, RenamePolicy)` 是独立于 `WalStore` 的小 WAL 状态机：

```text
old = read("wal")
create("wal.next") -> write(full old + record) -> sync_file("wal.next")
-> rename("wal.next", "wal") -> [Synced: sync_dir(); MissingSyncDir: 省略]
```

正确 `Synced` 在 showcase 上 boundary 9/9 + in-flight 15/15 全过；`MissingSyncDir` 的 bytes 已 durable 但目录项仍指旧 inode，boundary 1/9、in-flight 1/8，只有 2/17，首差异 `missing alpha=1`。这直接证明 `sync_file` 不够、目录屏障必须建模。

### 错误覆盖 WAL

`wrong_overwrite_control(steps)` 用 `CrashFs` 建一个故意错误的 in-place 写入者：每步不 append，而是把旧 WAL 的槽从 offset 0 重新覆盖为当前 record（并保留更长旧尾）。旧记录丢失或残留；showcase 仅 7/24 通过（boundary 2/9、in-flight 5/15），首差异 `missing alpha=1`，被拒。它是“错误覆盖”负对照，不是正确的参考 WAL 行为。

## 逐次 write 的 partial-write oracle

`partial_write_report(steps)` 在 safe `SyncEach` 重放中，对每个非 Flush 的 commit write 记录调用：把新追加 record 的每个字节前缀（0..len）拼到执行前的合法 WAL，运行严格 `scan_wal`。

- `cut < record_len` 必须恢复为 before-state；
- `cut == record_len` 必须恢复为 after-state；
- 不允许任何半条 record 形成中间键值集合。

showcase：**7 次 write calls、221/221 cuts 合法、0 rejected**；`batch_workload` 2 writes / **107/107**；`generated_workload(7,24)` 22 writes / **748/748**。这与 `torn_tail_report` 的 215/215（只对一份最终完整 WAL 取前缀）是不同检查。

`NegativeControlReport` 与 `PartialWriteReport` 都有 `to_json`，CLI `controls`/`partial` 支持 `--json`；新控件有 `minimize_rename_publish_control` 和 `minimize_wrong_overwrite_control`，分别 8→1 与 8→2，均保 `boundary:missing`。

## 共享 adapter 报告（v0.4）

`adapter_contract.mbt` 定义 engine-neutral `AdapterReport`：复用 `CrashPoint`、`InFlightPoint`、`failure_signature_of_checks`，并提供计数、`failure_free`、`failure_signature`、`summary` 和 `mooncrash.adapter.v1` JSON。`RegolithReport` 与 `VellumReport` 都提供 `to_adapter_report()`。`regolith` 的 JSON 升到 `mooncrash.regolith.v2`（带 in-flight 字段），旧 v1 不再由代码输出。

边界：这是共享的**报告/签名契约**，不是统一的可执行 trait；sync 的 regolith 与 async 的 vellum 仍有各自的 runner、report 类型及专属 shrink 函数。没有声称已经做成任意引擎仅靠一个 interface 即可接入。

`schema/mooncrash-reports.schema.json` 是正式的 Draft 2020-12 bundle，覆盖 11 个顶层报告族；`tools/validate_schemas.py` 用 `jsonschema` 对 `docs/evidence/*.json` 做验证。这是格式契约，不是未来版本兼容性的自动证明。

## Module boundaries（v0.5）

核心 `QYF795/mooncrash` 的 `moon.mod` 没有任何 `import`，满足申报书“纯 MoonBit、零第三方依赖”。外部引擎只在独立 workspace members 中出现：

```text
moon.work members:
  .                          QYF795/mooncrash            (no dependencies)
  ./adapters/regolith        QYF795/mooncrash-regolith   -> core + QYF795/regolith@0.5.2
  ./adapters/vellum          QYF795/mooncrash-vellum      -> core + Nanaloveyuki/vellum@0.5.1
```

adapter 的源码目录和证据链接保持不变，但 `adapters/regolith/moon.mod` 与 `adapters/vellum/moon.mod` 使它们成为独立 module；各自的 examples 也随 module 移动。核心 `cmd/main` 不再 import 任何 adapter，核心 selftest 是 11 项；regolith FailpointStorage TornWrite 的断言仍在 regolith module 的 `adapter_wbtest.mbt`。在同一 workspace 根执行 `moon test --target all` 仍汇总 34/34/34/36 个测试。

核心 module 的 `.moonignore` 明确排除 `/adapters/` 和 `/moon.work`，因此发布到 Mooncakes 的核心归档也不含外部 adapter 源文件。

## 结论边界：已证明与未证明

### 已证明（有限模型内）

- 参考 WAL `SyncEach` 在 showcase 的 9 个边界和 15 个 in-flight 点全部恢复正确；
- `NoSync` 在 17 个检查中失败 12 个（边界 7、in-flight 5）；
- `SplitBatch` 在 batch_workload 的 4/4 整步边界全过，却在 5/8 in-flight 点中失败 3 个——证明 in-flight 检查不是冗余；
- 215 个 torn-tail 字节前缀全部落在合法前缀状态；
- partial-write：showcase 7 writes/221、Batch 2 writes/107、seed7 22 writes/748，全部合法；
- 正确 rename-publish 24/24 通过；漏 sync_dir 仅 2/17、错误覆盖仅 7/24，都被拒；
- 两个 shrink 目标分别保留 `boundary:missing` 与 `in_flight:discontinuity`；
- 32 个 seed 的 800 个 boundary + 1465 个 in-flight 安全检查全过；NoSync 32/32、SplitBatch 26/32 被检出；
- regolith 0.5.2 的 `Storage::Memory` 在 8 个 confirmed-flush 边界 + 16 个适配器级 in-flight 上从真实 `Db::open_with_options` 恢复；32 seeds 的 768 boundary + 1536 in-flight 也全过。
- `FailpointStorage::TornWrite` 对 WAL 注入后 `fired=true,error_seen=true`，恢复到 before `alpha=1`。
- vellum 0.5.1 在 9 个 confirmed transaction boundaries + 28 个适配器级 in-flight 上从真实 native page file + `.wal` 重新打开恢复。
- `schema/mooncrash-reports.schema.json` metaschema 检查通过，当前 evidence 全部通过 `jsonschema`。

### 未证明

- 任意真实存储引擎的正确性；当前接了两个真实引擎 adapter（regolith、vellum），且都限于各自的 confirmed 边界；
- 所有真实文件系统在任意并发下的语义；
- regolith 内部每一次 storage write 的完整 in-flight 枚举（目前只有适配器级子调用和单个 TornWrite-WAL 探针）；
- vellum 在 `commit` 内部每次文件 write 的 in-flight 原子性（目前只覆盖公开子调用；暂停点仍是私有 API）；
- 硬件/内核/控制器掉电；这不是 fsync 或 write-barrier 的物理证明；
- 并发线程、async 任务之间的数据竞争或可线性化性；
- 形式化全称证明。MoonCrash 给出确定性反例或有限测试通过证据。
