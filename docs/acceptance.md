# 验收记录（初审版本）

环境：

```text
OS: Windows x64
moon 0.1.20261207 (454d7df 2026-12-07)
moonc v1.0.0-rc2+ca74ebe6d (2026-12-04)
moonrun 0.1.20261207 (454d7df 2026-12-07)
```

## 1. 测试

```bash
moon test --target all --deny-warn
```

结果：

```text
Total tests: 19, passed: 19, failed: 0. [wasm]
Total tests: 19, passed: 19, failed: 0. [wasm-gc]
Total tests: 19, passed: 19, failed: 0. [js]
Total tests: 19, passed: 19, failed: 0. [native]
```

共 76 个 target-test 通过。测试分为：

- `crashfs_test.mbt`（4 个）：未同步写入丢失、`sync_file`、目录屏障、rename/remove/recreate、truncate 与零扩展。
- `wal_test.mbt`（8 个）：记录 round trip、原子 `Batch`、截断/改字节/垃圾尾都不应用失败帧、安全策略通过、负对照被拒、flush 后的 catch-up、torn-tail 全前缀、shrink、JSON 报告字段。
- `stress_test.mbt`（3 个）：seed 确定性与步骤种类齐全；seed 1 的逐行 golden 输出；32 个 seed 的 safe campaign 全过、NoSync 在最后边界必被检出。
- `report_wbtest.mbt`（2 个）：campaign/torn-tail/shrink JSON 用标准库 `@json.parse` 重新解析并核对字段。
- `robustness_test.mbt`（2 个）：超大 payload 长度停在帧头；64 组伪随机字节不产生有效记录。

## 2. 内建自检（需要全部 PASS）

```bash
moon run cmd/main --target wasm-gc -- selftest
```

输出见 [README](../README.md#60-秒复核)。自检的 5 个断言是：

1. `SyncEach` 通过所有崩溃边界；
2. `NoSync` 被拒绝；
3. 第一个 `NoSync` 失败正好在 boundary 1：expected `alpha=1`，actual 为空；
4. torn-tail 的每个字节前缀都被接受到某个合法前缀状态；
5. shrink 找到更小但仍失败的 workload。

任何一项失败时，CLI 返回非零退出码。

## 3. 演示与机器可读输出

```bash
moon run cmd/main --target wasm-gc -- demo
moon run cmd/main --target wasm-gc -- demo --json
```

固定数字：

| 指标 | 值 |
|---|---|
| workload steps | 8 |
| 每个 campaign 的崩溃边界 | 9（含初始边界） |
| SyncEach | 9 pass / 0 fail |
| NoSync negative control | 2 pass / 7 fail |
| 首个 NoSync 失败 | boundary 1, `missing alpha=1` |
| torn-tail 字节前缀 | 215 accepted / 0 rejected |
| shrink | 8 → 1 steps，9 trials，结果 `put delta=4` |

`demo --json` 包含 `mooncrash.demo.v1`、安全的 campaign、负对照 campaign、torn-tail 与 shrink 结果。所有数字均来自本次实际运行，不是 README 手填。

## 3.1 确定性与规模补充验证

```bash
moon run cmd/main --target wasm-gc -- stress
moon run examples/quickstart --target wasm-gc
```

`stress` 固定使用 seed 1..32、每个 24 步；每一步都可能生成 Put、Delete、Flush 或一个原子 Batch，最后一步固定为 Put（保证 NoSync 负对照在最后边界必被检出）。

| 指标 | 值 |
|---|---|
| 安全 campaign | 32/32 通过 |
| 安全崩溃边界检查 | 800 个，0 failed |
| NoSync 负对照在最后边界检出 | 32/32 |
| 同一 seed 的结果 | 跨 wasm-gc / js / native 一致（由 `stress_test.mbt` 在 `--target all` 下验证） |

独立 quickstart 结束打印 `QUICKSTART: PASS`：safe 6/6、NoSync 2/6、torn-tail 138/138。

## 4. 负对照是有意设计，不是实现失败

- `NoSync` 模式在 commit 后不调用 `sync_file`，所以 crash image 会回退到上一次同步状态。它应该失败；若哪天变成全绿，先检查 oracle 是否坏了。
- 如果去掉同步屏障后 harness 仍说“安全”，初审判定这个项目没有检出能力 → 不通过。因此 `selftest` 把负对照被拒作为硬断言。

## 5. 已证明与未证明

### 已证明

- 参考 WAL 的 `SyncEach` 策略在 showcase workload 的每个已返回边界后都可恢复出完整可见状态；
- 在清除同步的负对照下，harness 能报告丢失已确认写入；
- 参考 WAL 的每个完整前缀/撕裂尾都可解析为合法的、不含半条记录的状态；
- 报告的统计数据与 JSON 字段均与运行结果一致。

### 未证明

- 任意真实 MoonBit 存储引擎的正确性（尚未接 adapter）；
- 任意并发线程或 async 任务之间的数据竞争 / 可线性化性；
- 调用内部每个系统调用之后的崩溃（v0.1 按已完成步骤边界建模）；
- 真实磁盘、文件系统、控制器缓存的掉电语义；
- 本项目不是形式化验证器。

## 6. 初审后一个月计划

| 时间 | 目标 | 可验收产物 |
|---|---|---|
| 第 1 周 | 把当前 reference WAL 结果固化为 baseline；接入第一个真实存储项目（候选：regolith）的 adapter | 一个可重放的真实 workload；失败或全绿的报告；差异说明 |
| 第 2 周 | 增加第二种独立引擎或 adversarial adapter；补 `sync_dir` 漏调、错误覆盖、错误提交顺序等负对照 | 每个负对照都被拒的矩阵 |
| 第 3 周 | 调用内/部分写崩溃计划（先在一个有限、可证明的模型内）；扩展 shrink 的 failure signature 保留 | 边界语义文档更新、回归测试、对比数字 |
| 第 4 周 | 稳定报告 schema、贡献指南、CI 复现、演示视频/脚本、清理已知限制 | 新 tag；一页验收摘要；公开独立复现命令 |

如果在初审之后时间不足，优先级是：真实引擎 adapter > 更多内置格式 > UI。
