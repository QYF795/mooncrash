# 2026 MoonBit 12 月赛 · 初审申报文案

> 历史留档：本文件是 v0.1.1 初审阶段的申报文案，保留了当时的承诺与数字。结项后的最新实现、数字与边界见 [final-report.md](final-report.md) 和 [acceptance.md](acceptance.md)。

以下是当时可直接粘贴到飞书报名表或项目说明里的文字；数字为 v0.1.1 时点。

## 项目名称

**MoonCrash**

## 一句话介绍

MoonCrash 是给持久化代码用的可控崩溃点测试器：在每一步返回后模拟崩溃，用可执行 oracle 检查恢复是否正确，并把失败缩成最小复现。

## 方向

开发者工具 / 基础软件可靠性（MoonBit 为主要实现语言；零第三方依赖）。

## 问题与价值

MoonBit 已经有一批存储、WAL 和 KV 实现，但“正常重开能读回”不等于“每个已确认写入在任意崩溃点后都还在”。普通单元测试不枚举掉电边界，手写崩溃测试又难以系统覆盖原子提交、目录屏障、截断尾部与未同步数据丢失。MoonCrash 补的是这层可执行验证基础设施，不重复造一个 WAL：

- 用 `CrashFs` 分离 working 和 durable 状态，显式建模 `sync_file` / `sync_dir`；
- 在每个 workload 步骤边界取 `crash_image()`，比较调用者可见的 expected 状态和恢复状态；
- 对完整 WAL 的每个字节前缀做 torn-tail 扫描；
- 把失败 workload 自动缩成最小脚本，并输出机器可读 JSON 报告；
- 内置故意缺失同步的 `NoSync` 负对照，证明工具真的能检出问题。

## 当前已经可运行（不是只写方案）

- `moon test --target all --deny-warn`：19 个测试在 wasm / wasm-gc / js / native 四个后端全部通过（共 76 次 target-test 运行）。
- `selftest`：5 个硬断言全部 PASS，含“负对照必须被拒”。
- 8 步 showcase workload，9 个边界：安全策略 9/9 pass；`NoSync` 2/9 pass、7 fail，首个失败为 boundary 1 `missing alpha=1`。
- torn-tail 215/215 个字节前缀均恢复为合法前缀状态。
- shrink 将 8 步失败 workload 缩为 1 步（`put delta=4`），9 次重跑。
- 原子 `Batch`、确定性 workload 生成与 `stress`：32 个 seed × 24 步，safe 32/32 通过（800 个边界，0 failed），NoSync 32/32 在最后边界被检出。
- `examples/quickstart` 可直接运行并通过（safe 6/6，NoSync 2/6，torn-tail 138/138）。

## 为什么一个月内能交付

1. 初版核心闭环已经实现在公开仓库；初审之后不是从零开始。
2. oracle 是确定性比较，不依赖网络、UI、外部服务或用户量。
3. 下一步已有清晰接口边界：先接一个真实存储项目 adapter，再做第二个引擎/更多负对照。
4. 每一步都有可测产物：测试矩阵、JSON 报告、最小脚本、被拒的负对照。

## 初审后的里程碑

- 第 1 周：把 reference baseline 固化，接入一个真实 MoonBit 存储实现（候选：regolith）；
- 第 2 周：第二个独立引擎/对抗 adapter，补充目录同步漏调、错误覆盖等负对照；
- 第 3 周：有限的调用内/部分写崩溃计划，升级 shrink 的失败保形谓词；
- 第 4 周：报告 schema、贡献指南、CI 复现、演示和已知限制清理。

## 验收方式（评委可直接复核）

```bash
moon test --target all --deny-warn
moon run cmd/main --target wasm-gc -- selftest
moon run cmd/main --target wasm-gc -- demo --json
```

更详细的边界、结果和未证明事项分别见 [README](../README.md)、[design.md](design.md)、[acceptance.md](acceptance.md)。

## 与已有工作的区别

- **不是 WAL/KV 实现**：参考 WAL 仅是可执行 fixture，目标是验证器；不宣称替代已有生产存储。
- **不是输入 fuzzer**：它关注已返回的持久化边界和恢复状态，不关注任意坏字节导致的解析错误（可与 MoonSting 一类工具互补）。
- **不是分布式模拟器**：v0.1 只建模单进程、flat namespace 的文件语义。
- **不是形式化证明**：它给出有限 workload 的确定性反例或通过证据；不将测试通过包装成全称证明。

## 我的相关工作/优势（可选，提交前按实际填写）

> 建议填写你真实做过的项目与经验，不要照抄。示例句式：“我做过 ___，熟悉 ___；MoonCrash 的 ___ 部分由我设计/实现，我可以解释 ___。”

本仓库包含 AI 辅助生成与整理的代码、测试和文档；提交者应在提交前读完设计与验收文档，能独立解释关键取舍和复现命令。
