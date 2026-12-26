# MoonCrash 设计边界

## 目标与不变量

MoonCrash 的目标不是“重放 WAL 后没有报错”，而是检查以下不变量：

1. **已确认持久性**：一个返回给调用者的 Put/Delete，在它之后的任何崩溃边界都必须仍在恢复结果中。
2. **原子性**：一个原子提交在崩溃后只能完全生效或完全不生效；不能只应用它的前一半。
3. **无幽灵写入**：恢复结果不能包含从未被确认的键值（或调用者模型明确允许的已同步前缀状态）。
4. **确定性**：给定步骤、策略和顺序，全部边界、结果和缩小结果可以复现。
5. **有检出能力**：故意缺失持久化屏障的实现必须被判失败；全是 PASS 的 oracle 不是好 oracle。

## CrashFs：API 可见的持久性模型

`CrashFs` 是 flat namespace 的确定性模型，不是一个真实文件系统。

每个文件有稳定 `id`。模型保存：

- `files`：working 路径 → inode，以及当前字节；
- `durable_entries`：durable 的路径 → inode 映射；
- `durable_content`：durable 的 inode 字节。

行为：

| 调用 | working | durable |
|---|---|---|
| `create` / `remove` / `rename` | 立即改变 | 无变化，直到 `sync_dir` |
| `write` / `truncate` | 立即改变 | 无变化，直到 `sync_file` |
| `sync_file(path)` | 无变化 | 该路径当前 inode 的当前字节持久化 |
| `sync_dir()` | 无变化 | 当前路径映射整体持久化 |
| `crash_image()` | 无变化 | 返回当前 durable 的名字和字节 |

这样能表达四种经典情况：

- 写完没 fsync：working 有，crash image 没有；
- 新文件已 fsync 但目录没 fsync：文件 inode 数据已持久化，但 crash 后可达目录项还没有该名字；
- rename 后目录没 fsync：crash 后仍是旧名字；
- 删除后重建同名而目录没 fsync：crash 后旧 durable inode 仍可“复活”。

测试覆盖了这些情况，见 `crashfs_test.mbt`。

### 明确不模拟

- 扇区级撕裂写、页缓存写回顺序、ext4/XFS/NTFS 的实现细节；
- 掉电的硬件、控制器缓存、卷管理器；
- 进程崩溃与内核崩溃的区别；
- 文件锁、权限、目录层级、并发线程。

因此模型中的“crash”严格说是：**丢掉最后一次成功持久化屏障之后的全部修改，只保留 durable state**。这是很多文件系统模型的最小抽象，足够验证应用是否在正确的时机调用屏障，但不是完整 POSIX 语义证明。

## 参考 WAL

`WalStore` 是 harness 的参考对象，不是要替代生产存储的引擎。

- WAL 文件固定叫 `wal`。
- 一个 record 携带一个原子提交。`Put` / `Delete` 是单操作提交；`Step::Batch` 把多个 `WalOp` 放进同一条记录。
- 记录 = `MCR1` + payload 长度 + `crc32(payload)` + payload；整数小端。
- payload = op 数量 + 若干 `(kind, key_len, value_len, key, value)`，key/value 为 UTF-8。
- `scan_wal` 只应用完整、长度合法、CRC 正确、payload 可解码的帧；第一个失败帧及其后所有字节停止。
- `crash_image` 中的 WAL 字节是 durable 状态；不读取 working state 来做恢复。

两种策略：

- `SyncEach`：每个 record 写完后 `sync_file("wal")` 再返回。作为 v0.1 的安全基线。
- `NoSync`：写完即返回，不 fsync；有显式 `Flush` 时才 fsync。它不是推荐配置，是**负对照**。

这为什么能检出问题：在 `NoSync` 下，`run_campaign` 的 expected 模型仍按“步骤已经返回”应用操作；若 harness 通过，就意味着已确认写入可以在崩溃后消失，这是错误的。因此一个正确的 harness 必须拒绝 `NoSync`。

## Campaign：边界计数与“acknowledged”含义

`run_campaign(steps, mode)` 的边界：

- `boundary 0`：任何 workload 步骤开始前；
- `boundary k`：前 k 个步骤都已经返回，下一行代码尚未执行，此时崩溃。

每个边界都调用 `crash_image()`，然后恢复并比较。

### v0.1 的边界不是“函数内部任意指令”

本版本不测试一个 `commit()` 已写 WAL 但尚未返回时崩溃——此时调用者还没有收到确认，允许恢复为旧状态。也不在函数内部逐文件操作插桩。因此本项目当前卖点是**操作边界的全枚举**，不是并发/指令级崩溃模型。v0.2 若增加 in-flight 注入，必须扩展“哪些状态可接受”的 oracle，而不是直接改变当前规则。

### Expected model

Expected 是调用者可见的逻辑 KV：

- `Put(k,v)`：设置；
- `Delete(k)`：删除；
- `Batch(ops)`：按数组顺序把多个 `WalOp` 应用到 expected state，但对 WAL 只写一条 record。崩溃边界只在 `Batch` 返回后存在，记录中途不可见；
- `Flush`：不改逻辑状态；
- 每一步返回后立即算 acknowledged；随后在该边界崩溃检查恢复状态。

`first_difference` 按字典序给出第一个问题：缺 key、值不匹配或意外 key。期望状态与恢复状态都按 `String::lexical_compare` 排序，避免插入顺序影响正确性判断。

### 确定性生成的 workload

`generated_workload(seed, length)` 使用 xorshift32，从 32 位 seed 生成 Put / Delete / Flush / 原子 Batch。最后一步固定为 `Put("tail", seed)`，因此 `NoSync` 必在最后一个已返回边界被检出。`stress_test.mbt` 中还固定了 seed=1、length=24 的逐行 golden 文本，在 wasm / wasm-gc / js / native 四个目标上比较，防止不同后端生成不同脚本。

`stress` CLI 对 seed 1..32、每个 24 步运行 safe 与 NoSync 两个 campaign；这不增加新的安全证明，只是扩大有限测试覆盖面，并持续检验“负对照必须被抓到”。

## Torn-tail check 的边界

`torn_tail_report(steps)` 先通过 `SyncEach` 得到完整 WAL 字节，然后对完整字节的**每个前缀**运行 `scan_wal`。每个前缀结果必须是某个合法步骤前缀的实现状态。

它能证明：对这份参考 WAL，在任意字节位置截断不会暴露半条记录。它**不是** CrashFs 模拟器的一部分，也没有证明真实硬件会只截断这一个文件。报告和 README 应始终把它叫“torn-tail scan”，不要夸张成“完整 crash model”。

## Shrinker 的边界

`minimize_workload` 做简单的 greedy 1-minimal delta debugging：

- 谓词是“该 workload 至少有一个失败边界”；
- 成功删掉一步就保留新候选并从头/继续尝试；
- 结果在 1-minimal 的意义下不能再删任一步；
- **不保证全局最短**，也不保证保留原始 failure signature。

所以报告只叫“shrink”，不叫“全局最小反例”。后续可加 ddmin 和按 failure kind 保形的谓词。

## 报告 schema

- `mooncrash.campaign.v1`：mode、总 steps、总 points、通过/失败数、每个 boundary 的 expected/actual/detail；
- `mooncrash.torn_tail.v1`：总 cuts、accepted、rejected、第一个 rejected 字节位置；
- `mooncrash.shrink.v1`：原始/最小 steps、trials、最小步骤脚本。

JSON 顺序稳定；报告不包含墙钟时间，所以同版本可逐字节比较（如果工具链和平台不影响字符串排序）。测试只断言关键字段而不是整段 JSON，允许后续向后兼容地加字段时更新 schema。
