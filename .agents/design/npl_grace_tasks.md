# NPL Grace 路线任务清单与独立验收规范

- **关联 RFC**：`npl_grace.md`（Draft / Proposal）
- **状态**：可执行任务拆分（修订 v2，2026-12-28）
- **范围**：NPL（本仓库）与通过适配层接入的 mynpl；沿用 RFC 的非目标（线性类型系统、独立 Wasm 后端不纳入）。
- **基线设计**：PR #100 原生包、PR #103 fmt/LSP、PR #104 BIBOP GC / Direct SSA 纤程 / MIR·IPO / ORGASM 共享 MIR。
- **使用方式**：下面每一项都是可单独提交、单独评审、单独回退的验收单元，但“单卡验收”与“阶段验收”严格分开（见 §0.1）。表中“依赖”是真实的验收依赖，不是可选顺序；跨条目的端到端目标只在 G7/阶段出口验收。研究/可选条目未达目标但提交可复现实验与明确 no-go、且默认不变时，视为满足其依赖。所有未决项按 §10 的可逆默认推进，不阻塞开工；只有改变默认工作流、扩大外部事件重放范围或把能力声明升级为强制门禁才需另行决策。

---

## 0. 全局约定

### 0.1 依赖、单卡验收、阶段验收与测试层次

**三种验收必须分开写、分开跑：**

- **真实依赖**：§1 表中的依赖列是硬依赖（例如 G1-4 的链接缓存用真实对象文件和真实链接器独立验收，不要求 G1-1/G1-3 已完成；全链路 0 进程只在 G7-1 验收。`--no-dbm` 关闭开关随第一个降级任务 G2-2 交付，G2-2/G2-3/G2-4 不引用 G2-5 才交付的接口；G2-5 只交付完整报告/跨后端 parity）。实现可并行开工，但合并/阶段验收按真实依赖顺序进行。
- **单卡验收**：只依据本卡“交付”和本卡明确列出的依赖接口运行；测试必须能为本卡自己的输入/夹具失败并给出证据。不得把后续卡才交付的接口、或跨卡端到端口径写进本卡验收；若需要外部模块，使用本卡夹具/桩并声明该接口为依赖，不等待隐藏实现。
- **阶段验收 / G7 出口**：承担跨卡组合、端到端 p95、200× 实验与跨平台矩阵；G7 记录 `experiment_complete` 与 `target_met` 两个字段。研究/可选卡（G1-8、G1-9、G1-11、G2-6、G3-7、G3-8、G4.1-4、G4.3-1）以“可复现实验 + 明确 go/no-go + 默认不变”满足依赖；只有有数据和选项需要改变默认流程/重放边界/强制门禁时才升级请决策。

每个任务至少交付下列对应测试层次；**快速正确性测试**放 `tests/unit/grace-*.scm` 或 `tests/fixtures/`，**大数据/长基准**放 `tools/bench_grace.py` 或 `tools/check-grace-*.scm`，不把 100 MiB、1M 键、100,000 fuzz 用例塞进普通 unit suite。

1. **单元/组件测试**
   - 新增 `tests/unit/grace-<topic>.scm`，使用 `(npl test)` 或 `(npl test property)`；失败必须以非零状态退出（`finish-tests`）。
   - 运行：`build/bin/npli tools/run-tests.scm --suite unit`；局部验证先编译/运行该文件也应通过。
   - 所有临时目录、环境变量、打开端口、子进程、锁必须用 `dynamic-wind` / 清理落地；测试失败不得留下进程或目录。
2. **差分与夹具测试**
   - 新增 `tests/fixtures/grace-*/{fixture.meta,native.scm,behavior.scm,expected.*}`，使用 `(npl test expect)`，同时覆盖 `nplc` 编译与 `npli` 求值；配置 Guile oracle 的用例保留独立预期，不用被测实现生成预期。
   - 运行：`build/bin/npli tools/expect-runner.scm tests/fixtures/<name>` 及 fixture suite。
3. **CLI / 构建流程测试**
   - 在临时 `NPL_HOME`、临时 SDK 布局（复制/链接 `build/bin/npl`、`nplc`、`qbe`、runtime，配合 `NPL_CC`/`NPL_QBE` 包装脚本来计数和故障注入）中执行真实 `build/bin/npl ...` 命令。
   - 断言接口包含：退出状态、stdout、stderr、生成产物、阶段计数 trace、缓存目录清单；不能只看命令成功。
4. **运行时 C 测试**
   - 新增 `tests/runtime/<name>_test.c` 并注册到 `runtime/CMakeLists.txt` 的 `npl_add_runtime_test`；涉及 GC/搬迁/并发时同时跑小 nursery（`NPL_GC_NURSERY_BYTES=4096`）与 `NPL_GC_VERIFY=100`。
5. **性能测试**
   - 统一入口 `python3 tools/bench_grace.py <suite> ...`，输出 JSON 到 `--output PATH`；对比基线用 `--compare base.json`。
   - 每次比较同时报告：基线/候选提交、机器/架构、编译器/QBE/CC 版本、编译与运行选项、语料 SHA-256、预热次数、样本数、冷/热 p50/p95、绝对值、倍率、峰值内存、关键计数器。默认预热≥3 次、实测≥10 次（短进程启动除外，需说明）；阈值由实测基线加噪声余量确定，不拍脑袋。
   - 平台矩阵：macOS arm64、Linux x86_64 跑代表性基准；Linux aarch64 至少跑兼容性/正确性 gate。
6. **改动卫生**
   - 修改 C 或 NPL/Scheme 源码后必须运行 `tools/ast-grep/lint.sh`；若评审或 bug 暴露可复发的模式，补 `tools/ast-grep/rules/` 规则和正反例。
   - 行为同时存在于编译器与 evaluator 时，必须有同一 fixture 或差分测试；只测一边不算验收。

**测试分层与执行时长（避免 40+ grace 文件拖垮默认 unit 门禁）**：

| 层/目录 | 内容 | 运行时机/命令 | 预算/约束 |
| --- | --- | --- | --- |
| `tests/unit/grace-*.scm` | 纯逻辑、小型夹具、无真实子进程包装/崩溃/GC 长时间压力/大语料 | 默认 unit gate：`--suite unit` | 单文件快速（目标 ≤1–2 s）；新增 grace 纯逻辑测试总增量时间固定记录并设预算（默认 unit 不显著膨胀） |
| `tests/grace/smoke/` | 真实 CLI/编译器/链接器子进程、阻塞包装器/TOCTOU 基础、Git 夹具、单次 GC/错误路径 | 新增 `--suite grace-smoke`（PR CI 常规，支持 `--shard K/N`） | 总时长/分片预算从实测固定；不塞入默认 unit |
| `tests/grace/stress/` | 故障注入矩阵、崩溃/恢复/并发、重复 GC/搬迁压力、长跑/大数据缩小版 | 新增 `--suite grace-stress`（夜间/显式触发） | 失败必须可复现，不阻塞常规 PR 但纳入阶段/发布验收 |
| `tests/grace/perf/` + `tools/bench_grace.py` | 基准对比、性能/内部门槛测量 | `--suite grace-perf` / bench 脚本（夜间/发布机器） | 按 §0.2 固定基线/预热/样本；不作为默认 unit |
| `tests/fixtures/grace-*` | 差分/期望夹具 | fixture suite / 对应 smoke/shard | 轻量固定输入；重输入由脚本生成到临时目录 |

卡中出现的 `tests/unit/grace-*.scm` 是逻辑测试名：实现时按是否含子进程/包装器/故障注入/真实链接/GC 压力/大语料分配到对应层，并在卡的验收命令/CI 配置注明；分层 runner/manifest 由 G0-8 统一交付（`tools/run-tests.scm` 支持 `grace-smoke`/`grace-stress`/`grace-perf` 子 suite 或标签，默认 unit 不收 `tests/grace/**`）。

### 0.2 性能口径：每卡主指标与 200× 研究目标

**断言前缀约定（评审统一用语）**：
- `[验收]`：合并/DoD 必须通过的断言或硬门槛，失败阻塞（所有“独立验收”中未显式写 `[Telemetry]` 的测试/断言默认都是 `[验收]`；受控编号/失败注入/负例均属验收）。
- `[Telemetry]`：仅记录/报告/观察项，不阻塞合入（包括所有“目标观察 ≥2×/≥5×/≥10×”“参考目标”“仅作数据”“go/no-go 报告中的性能数字”等参考倍率）；表格/卡片统一在对应指标前标 `[Telemetry]`，未标 `[Telemetry]` 的指标断言均按 `[验收]` 处理。RFC 明确指标（构建 p95、JSON 2×/−50%、MIR −60%/−15%、哈希 −35%/≥2×、虚拟 sleep p95）为 `[验收-RFC]`。

- **取消“每张实现卡统一 ≥2×”的合并门槛。** 每张卡只保留能说明自身价值的主指标与可测证据，例如：真实链接/编译/扫描次数（0 或 1）、动态检查执行数、分配字节/峰值内存、端到端 p95、诊断覆盖/证据准确度、只读/无功能模式额外开销，或其任务本身特有的收益。parity、audit、安全/正确性护栏不要求拿串行或逐包启动进程的参考实现证明加速。
- **RFC 明确数字仍作对应轨道验收门槛**：构建热无改动 p95 ≤30 ms、单函数体改动 p95 ≤100 ms 且下游 0 重编译；JSON 10/100 MiB 完整物化吞吐 ≥2× 且年轻代分配 −50%；MIR 固定基准组动态边界检查 −60%、原生执行时间 −15%；哈希表百万键峰值内存 −35%、查询 ≥2×；虚拟 `sleep 60s` 进程内 p95 ≤10 ms；同 seed 100 次轨迹/失败点一致。其它条目测量 2×–10× 作为目标压力并如实报告，**不因未达统一倍率而否定正确性交付**。
- **允许“消除型”与开销受控型收益**：进程/链接/编译/OS 等待消失（调用次数 1→0、60 s→毫秒）必须同时报告阶段调用次数与绝对 wall time；不产生额外运行时代码/功能关闭的模式，以相对基线的额外开销上限（通常 ≤2%–3%）作为主指标之一。
- **研究/可选条目**（G1-8 快速链接器、G1-9 持久进程、G1-11 函数级 affected、G2-6 DBM 策略、G3-7 批量探索、G3-8 外部事件、G4.1-4 查询/索引、G4.3-1 THP）：验收为可重跑实验 + 明确 go/no-go + 默认不变；**快速链接器是显式开启路径的选择/回退验证，THP 是平台/分配类型实验，两者不共用同一个“默认启用”门槛**。只有可复现净收益才可改默认或声称达标；no-go 报告满足依赖。
- **200× 是 G7 的端到端研究目标，不是单卡门槛**：G0-1 先提供 schema/比较器/最小自测，G0-2..6 各自交付 suite 基线，G0-7（Phase 0 出口）汇总冻结固定对照——50+/500+ 模块项目、JSON 完整物化与重复查询的现有路径/等价预建索引/查询次数与访问比例、调度器虚拟长等待与原本无等待场景及等待/调度计数、无等待探索与失败数对照。G7 分别记录 `experiment_complete`（对照、命令、原始数据、分项成本齐全）与 `target_met`（是否达到 200×/RFC 数字）；未达 200× 的有效实验同样指导下一轮并可通过实验出口，但不得标为“目标已达到”。
- **不损失功能准确性**：所有任务必须通过现有相关测试，并新增本卡片列出的正例、边界、负例、异常/副作用、GC/并发、AOT/VM 一致性测试；禁止用以下方式换性能：
  - 跳过校验/错误路径、吞掉异常、改变异常类型或发生时机；
  - 仅靠 mtime/文件名判断内容（同路径同大小同 mtime 替换必须失效）；
  - 未证明安全就降级 `%unsafe-*`；未证明可变性/字节域/写屏障就省略条件；
  - 共享可变缓存/输出被原地改写，或发布产物依赖私有缓存路径才能运行；
  - 缓存失败编译结果、污染/截断的缓存条目当命中；
  - 改变 JSON 结果表示（alist/重复键/顺序/键类型）、数字模式或错误语义；
  - 在确定性调度器里偷偷使用真实线程/真实时间/真实 I/O 或共享全局 RNG；
  - 删除/弱化测试、用实现输出反推 expected、把断言改成无视返回值。

### 0.3 通用完成定义（DoD）

每个任务合并前必须同时满足：

- [ ] 实现只放在该条“入口”列出的模块或 RFC 合理边界内；优先复用已有 `cache.scm`、`expect-runner`、共享前端、MIR/ORGASM 共享语义；新增重复实现需在提交说明中解释。
- [ ] 快速正确性测试、负例/边界测试、以及（若涉及性能）基准脚本均已提交；临时大语料由脚本按固定 seed 生成，不把生成物提交进库。
- [ ] 输出一份最小验收记录：运行命令、测试输出摘要、基线/候选数值（若适用）、失败注入结果、已知边界/后续项。
- [ ] 在 `npl_grace_tasks.md` 对应条目的“交付/证据”处记录完成状态或剩余差距（若只完成原型，明确默认未改变）。
- [ ] 运行相关现有 suite + `tools/ast-grep/lint.sh`；修改编译器/运行时后按需加跑 `NPL_GC_NURSERY_BYTES=4096 NPL_GC_VERIFY=100` 的相关测试。

### 0.4 本清单提议的公共可观测接口（实现时可微调命名，但必须保留机器可读且稳定的字段/语义）

| 领域 | 建议开关/接口 | 用途 |
| --- | --- | --- |
| 构建/缓存 | `NPL_BUILD_TRACE=<path>`（JSONL） | `scan`/`module-compile`/`entry-compile`/`link` 阶段事件：`hit`、`reason`、`key`、`count`、`spawn` |
| 缓存 | `npl cache clean [--build\|--all]`、`npl cache stats`（可选） | 清理所有新命名空间；统计不计入热路径 |
| MIR | `nplc --emit=mir`、`--no-dbm`、`--mir-report PATH`、`NPL_MIR_REPORT` | 检查消除结果、原因、pass 耗时、动态检查计数 |
| 调度 | `(with-deterministic-scheduler seed thunk)`、`NPL_DET_SEED`、`NPL_DET_TRACE=<path>` | 确定性轨迹/重放令牌 |
| 调度外部事件 | 受控适配器/事件脚本（可选，默认拒绝未适配真实操作） | 记录并重放外部完成事件 |
| 测试选择 | `npl test --affected [--changed PATH...] [--base REV]`、`npl test --parity` | 影响测试选择/原因/安全忽略集；双端 parity（失败分类） |
| 包/审计 | `package.meta` 的 `(caps ...)`、`npl audit [--json] [--verify-git] [--scan]` | 能力声明、告警、默认零外部进程只读审计、显式 Git 验证 |
| 基准/出口 | `tools/bench_grace.py` JSON `experiment_complete`/`target_met`、`G0` 固定对照清单 | 分离有效实验与目标达标；冻结 200× 对照 |

---

## 1. 任务总览

> 依赖列是真实验收依赖；单卡验收只测本卡与依赖接口，阶段/G7 验收测跨卡组合与 200×。主指标列给各卡自身价值口径（不是统一倍率门槛）；研究/可选卡以可复现实验 + 明确 no-go + 默认不变满足依赖。详见 §0.1/§0.2。

| ID | 任务 | 依赖 | 主指标 / 性能目标 | 快速测试/入口 |
| --- | --- | --- | --- | --- |
| G0-1 | 基准脚手架与比较器 | 无 | schema/comparator/自测最小可用；不冻结完整基线 | `tools/bench_grace.py --self-test`、`tests/unit/grace-bench-schema.scm` |
| G0-2 | 构建阶段计数器与 50/500 模块语料 | G0-1 | trace 关闭回归 <2%，开启 <15% | `tests/unit/grace-build-fixture.scm` |
| G0-3 | JSON 语料、指标与基线（含重复查询/预建索引对照） | G0-1 | 口径/查询次数/访问比例固定，基线可重跑 | `tests/unit/grace-json-bench.scm` |
| G0-4 | 调度轨迹格式、语料与基线（含无等待对照） | G0-1 | trace 关闭回归 <2%；冻结等待/无等待对照 | `tests/unit/grace-det-baseline.scm` |
| G0-5 | MIR 检查计数与热循环语料 | G0-1 | 计数关闭回归 <2% | `tests/unit/grace-mir-counters.scm` |
| G0-6 | 哈希表语料、内存/吞吐指标与基线 | G0-1 | 统计关闭回归 <2% | `tests/unit/grace-hash-baseline.scm` |
| G0-7 | Phase 0 出口：完整基线与 200× 对照冻结 | G0-1..6 | 五个必需 suite（build/json/scheduler/mir/hash）基线齐全、元数据/对照摘要可复现可追溯 | `tests/unit/grace-baseline-freeze.scm`、`tools/bench_grace.py baseline-check` |
| G0-8 | 测试基础设施：可复用故障注入/TOCTOU/包装器 harness | 无 | 确定性阻塞/替换/清理自测无竞态、无孤儿；仅测试代码 | `tests/grace/harness/`、`tests/unit/grace-harness-selftest.scm`、`tests/grace/smoke/harness-selftest.scm` |
| G1-1 | 依赖扫描缓存 | G0-2 | 扫描编译调用 0；扫描阶段耗时[Telemetry] 目标 ≥5×/≥10× | `tests/unit/grace-build-scan-cache.scm` |
| G1-2 | 模块编译缓存键完整性与精确失效 | G0-2 | 热构建 0 次模块编译；单模块改动只编译 1 个；构建中输入变化不污染旧键 | `tests/unit/grace-build-module-cache.scm` |
| G1-3 | 入口编译阶段缓存 | G1-2 | 热路径入口编译 0 次 spawn；入口阶段耗时报告 | `tests/unit/grace-build-entry-cache.scm` |
| G1-4 | 最终链接缓存与真实链接动作指纹（分阶段 PR） | G0-2,G0-8 | 真实对象+链接器独立验收；命中 0 次链接；PR-1 单对象/archive，PR-2 共享部署完整版本 | `tests/unit/grace-link-cache.scm`（逻辑）+ `tests/grace/smoke/stress` 注入 |
| G1-5 | 调用方编译摘要与 ABI/对象/链接分离 | G1-2 | 函数体改动下游 0 重编译且仍重链；摘要覆盖范围可验证 | `tests/unit/grace-caller-summary.scm` |
| G1-6 | 缓存鲁棒性：损坏/并发/清理/用户编辑 | G1-1,G1-2,G1-3,G1-4,G0-8 | 同键并发只 1 次生产；损坏/未完成输入不错误命中 | `tests/unit/grace-cache-robustness.scm` + `tests/grace/stress` |
| G1-7 | 原生/SDK 产物缓存键与部署布局验证 | G1-2,G1-4 | 热原生项目 0 次 cmake/ninja；部署布局正确 | `tests/unit/grace-native-cache.scm` |
| G1-8 | 可选快速链接器（mold/lld）探测与回退 | G1-4 | 显式开启路径的探测/指纹/回退正确；性能收益报告；默认不变 | `tests/unit/grace-fast-linker.scm` |
| G1-9 | 持久构建进程原型（可选） | G1-1..4 | 隔离/崩溃回退/清理正确；go/no-go 报告，默认不变 | `tests/unit/grace-build-daemon.scm` |
| G1-10 | `npl test --affected` 模块级选择（分阶段 PR） | G1-1,G1-2,G0-8 | 选择准确/原因可查/零选中契约成立；运行时读取（含 ignored 文件）不漏选 | `tests/unit/grace-test-affected.scm`（快逻辑）+ `tests/grace/smoke|stress` |
| G1-11 | `npl test --affected` 函数级探索与回查 | G1-10 | [验收] 固定语料 0 漏选 + 覆盖边界；no-go 可接受；[Telemetry] 减少执行量目标 | `tests/unit/grace-test-affected-fn.scm` |
| G2-1 | DBM 差分约束域、分支事实、合流/回边/失效 | G0-5 | 正例证明成立、反例不误降级、失效规则正确、分析开销受控 | `tests/unit/grace-mir-dbm.scm` |
| G2-2 | 向量/字节向量读取检查消除（首个降级，交付 `--no-dbm`） | G2-1 | 基线旧 VRP 保留目标检查、新 DBM 消除；目标检查 0；微基准报告 | `tests/unit/grace-mir-bounds-read.scm` |
| G2-3 | 向量/字节向量写入、字节域与写屏障 | G2-2 | 基线保留目标检查、新 DBM 消除；写检查 0；屏障/GC 压力正确 | `tests/unit/grace-mir-bounds-write.scm` |
| G2-4 | 算术证明义务（fixnum 范围/非零除/min÷-1） | G2-2 | 基线保留目标检查、新 DBM 证据成立；边界/异常精确不变 | `tests/unit/grace-mir-arith.scm` |
| G2-5 | `--no-dbm` 项目透传/文档/完整报告与 ORGASM/QBE parity | G2-2..4 | 关闭时额外开销 <1%；报告原因准确；三端可观察行为一致（开关由 G2-2 交付） | `tests/unit/grace-mir-config.scm` |
| G2-6 | 完整/稀疏/按需 DBM 策略对比实验 | G2-5 | 同语义对比数据 + go/no-go；默认切换需数据，no-go 可接受 | `tests/unit/grace-mir-strategy.scm` |
| G2-7 | EMI 差分 fuzzer 扩展到 ≥100,000 用例 | G2-5 | 分片确定/可复现、失败保存、100k 覆盖；并行吞吐报告 | `tools/check-emi-diff.scm` 新参数 + `tests/unit/grace-emi-fuzz.scm` |
| G2-8 | MIR 固定基准组与性能验收 | G2-2..7 | RFC：动态检查 −60%、原生时间 −15%；编译成本/代码体积报告 | `tools/bench_grace.py mir` |
| G3-1 | 确定性调度器公开 API（分阶段 PR；最小清理限 runnable/join + continuation 边界安全）、单 carrier 隔离与 RNG 边界 | G0-4,G0-8 | 100 次同 seed 同轨迹；runnable/join waiter 清理；跨边界 continuation 受控（同纤程 call/cc 正常）；不消耗用户 RNG；FFI 白名单 | `tests/unit/grace-det-core.scm`（逻辑）+ `tests/grace/smoke` |
| G3-2 | 虚拟时钟、定时器、同刻排序与时钟语义 | G3-1 | RFC：虚拟 `sleep 60s` p95 ≤10 ms；无真实定时等待 | `tests/unit/grace-det-clock.scm` |
| G3-3 | 受支持同步原语与等待生命周期复用 | G3-1,G3-2 | 同步语义/超时/取消正确，等待队列/root 无泄漏 | `tests/unit/grace-det-sync.scm` |
| G3-4 | 死锁判定与等待关系报告 | G3-1..3 | 死锁快速返回且边/环准确，不误报 timer，清理干净 | `tests/unit/grace-det-deadlock.scm` |
| G3-5 | 完整退出/异常/取消/continuation 逃逸所有权与清理 | G3-1..4 | 全生命周期/GC root 恢复无泄漏；C longjmp 边界测试通过 | `tests/unit/grace-det-cleanup.scm` + C 测试 |
| G3-6 | 重放令牌与 `NPL_DET_SEED` | G3-2（最小清理随 G3-1 交付） | 100 次同 seed 轨迹/失败一致；token 字段完整；mismatch 报错 | `tests/unit/grace-det-replay.scm` |
| G3-7 | 批量探索与失败轨迹缩减（后续） | G3-6 | 探索/缩减可复现；固定失败签名保持；go/no-go 报告 | `tests/unit/grace-det-explore.scm` |
| G3-8 | 外部完成事件契约与受控适配（可选） | G3-3,G3-6 | 默认拒绝未适配操作；若原型启用则事件回放一致；边界/no-go 报告 | `tests/unit/grace-det-external.scm` |
| G3-9 | `npl test` 确定性集成与分项报告 | G3-5,G3-6 | 虚拟长等待 p95 ≤10 ms；等待/无等待分项报告；默认开销 <2% | `tests/unit/grace-test-deterministic.scm` |
| G4.1-1 | JSON 共享扫描/解码边界与语义契约冻结 | G0-3 | 语义/错误全保持；重构无功能模式回归预算内 | `tests/unit/grace-json-boundary.scm` |
| G4.1-2 | JSON 磁带/视图表示、所有权与并发读取原型 | G4.1-1 | 记录布局/所有权/并发/越界正确；扫描/内存数据报告 | `tests/unit/grace-json-tape.scm` |
| G4.1-3 | JSON 批量解码与完整物化性能 | G4.1-2 | RFC：10/100 MiB 吞吐 ≥2×、年轻代分配 −50% | `tools/bench_grace.py json` |
| G4.1-4 | 一次性校验、按需查询与预建索引/路径计划 | G4.1-2 | 校验/查询语义一致；按 G0 查询次数对比现有物化/预建索引/回本点；no-go 可接受 | `tests/unit/grace-json-view.scm` |
| G4.2-1 | 紧凑哈希表布局原型与不变量（分阶段 PR） | G0-6,G0-8 | 布局/不变量/GC/回调分阶段验收；代表性无回退预算 | `tests/runtime/hashtable_compact_test.c` + `tests/property/hashtable-model.scm` + `tests/grace/stress` |
| G4.2-2 | 内置键带密钥哈希与可控种子上下文 | G4.2-1 | 种子隔离语义正确；碰撞/普通负载数据与 go/no-go | `tests/unit/grace-hash-keyed.scm` |
| G4.2-3 | 紧凑哈希表内存与查询性能验收 | G4.2-1,G4.2-2 | RFC：1M 整数/字符串键峰值内存 −35%、查询 ≥2×、代表无回退 | `tools/bench_grace.py hash` |
| G4.3-1 | Linux 透明大页（THP）实验 | G0-6 | 对齐/所有权/回退正确；平台/分配类型数据与独立 go/no-go，默认关闭 | `tests/runtime/thp_test.c`（Linux 条件编译） |
| G4.4-1 | `npl test --parity` CLI 与 runner 复用 | 无 | 正确区分测试失败/构建失败/预期负例；双端结果可比；关闭时开销 <2% | `tests/unit/grace-parity-cli.scm` |
| G4.4-2 | 首批稳定 parity fixtures、排除表与 CI gate | G4.4-1 | 稳定 fixtures 覆盖、排除原因/边界完整、CI gate 可复现 | `tests/unit/grace-parity-fixtures.scm` |
| G5-1 | View DSL 卫生宏与 HTML/SSR 首个公开子集（含完整上下文规则） | 无 | 卫生/求值次序一次/输出正确；URL/事件/脚本样式/属性分类/raw 安全边界完整 | `tests/unit/grace-view-core.scm` |
| G5-2 | 静态折叠、常量池与共享序列化（同安全规则） | G5-1 | 静态/动态逐字节一致且走同一安全规则；折叠证据；性能/分配报告 | `tests/unit/grace-view-perf.scm` |
| G5-3 | 安全对抗验证、fuzz 与策略边界审计 | G5-1 | 转义/URL/受限上下文/raw oracle 一致；零 XSS 漏判；性能报告 | `tests/unit/grace-view-security.scm` |
| G5-4 | keyed 节点语义与 mynpl 适配层 | G5-1 | key 身份/同级唯一/重排状态保留；双端运行示例；性能报告 | mynpl `tests/unit/ui_view_adapter_test.scm` + 双端示例 |
| G6-1 | `package.meta` `caps` 共享解析/校验（按入口写明 schema） | 无 | CLI 与共享前端字段/平台条件一致；schema 兼容矩阵明确；旧包可读；开销预算 | `tests/unit/grace-package-caps.scm` |
| G6-2 | 有效 native 缺 `native-ffi` 告警 | G6-1 | 告警矩阵/只告一次/不生成子进程/不阻断构建；开销预算 | `tests/unit/grace-package-warning.scm` |
| G6-3 | `npl audit` 只读依赖/能力/证据审计 | G6-1,G6-2 | 默认 0 外部进程；锁/本地/已验证三态证据准确；只读/诊断覆盖；延迟报告 | `tests/unit/grace-audit.scm` |
| G6-4 | `npl audit --scan` 源码声明扫描与覆盖标注 | G6-3 | 声明/误报/未解析/覆盖标注准确；只读不执行；0 编译器调用 | `tests/unit/grace-audit-scan.scm` |
| G7-1 | 原生构建端到端出口与 200× 实验报告 | G0-7,G1-1..7 | RFC p95 ≤30/≤100 ms、下游 0 编译；`experiment_complete`/`target_met` 分开 | `tools/bench_grace.py build --check` |
| G7-2 | JSON 端到端出口与 200× 实验报告 | G0-7,G4.1-1..4 | RFC 指标与查询回本分析；`experiment_complete`/`target_met` 分开 | `tools/bench_grace.py json --check` |
| G7-3 | 可控并发端到端、重放与 200× 分项报告 | G0-7,G3-1..9（G3-7/8 no-go 可满足） | 100 次一致；p95 ≤10 ms；等待/无等待分项；研究卡 no-go 记录 | `tools/bench_grace.py scheduler --check` |
| G7-4 | 跨平台基准矩阵、CI 阈值与阶段总报告 | 全部（含 G0-7；研究卡 no-go 可满足） | 两平台实测 + aarch64 兼容；`experiment_complete`/`target_met` 分列 | `tools/check-grace.scm` + 发布报告 |

### 1.1 执行波次、并行度与 PR 规模风险看板

> 这是排期/评审视图，不替代依赖表。PR 规模为估算分级：**S** ≤ ~250 净行 + 测试；**M** ~250–700 行/单子系统；**L** ~700–1500 行/跨模块；**XL** >1500 行或跨 3+ 子系统，必须拆 PR 分阶段合入。四张重卡已给出分阶段 PR：G1-4（核心 M + 共享部署 L）、G1-10（核心 M + 完整边界 L）、G3-1（核心 M + 边界加固 M/L）、G4.2-1（布局 M + GC M/L + 回调 M）。**PR 大小按“代码 + 必需测试”粗估，最终以提交评审为准。**

| 波次 | 任务 | 并行泳道/执行顺序 | 预计 PR 规模 | 风险/拆分说明 |
| --- | --- | --- | --- | --- |
| P0 基础设施 | G0-1、G0-8 | 基建泳道：可与 G0-2..6 并行；G0-8 harness 优先合入供重卡复用 | S / M | G0-8 只进测试目录；先交付包装器/替换/哨兵/分层 runner |
| P0 基础设施 | G0-2..G0-6 | 5 个 suite 泳道完全并行（build/json/scheduler/mir/hash），均依赖 G0-1 schema | 每项 S/M | 各 suite 一个 PR；不互相改同一文件优先 |
| P0 基础设施 | G0-7 | 串行汇总 G0-1..6 | S | 五 suite 冻结/对照 manifest 校验 |
| P0 基础设施 | G1-1、G1-2 | build-cache 泳道可并行（都依赖 G0-1/G0-2/G0-8 接口）；G1-1 扫描、G1-2 模块编译分别文件 | M / M | TOCTOU A→B→A 复用 G0-8；不依赖 G1-4 |
| P0 基础设施 | G1-4（PR-1）；PR-2 加固排入 P1/P2 | link-cache 泳道；PR-1 依赖 G0-2/G0-8；PR-2 多文件共享部署需真实 `.so/.dylib` fixture/`shared.scm` 改动 | PR-1 M；PR-2 L | 两阶段合入；PR-1 用真实对象/链接器，PR-2 明确共享部署 scope，禁止假脚本 |
| P0 基础设施 | G4.4-1 | parity 泳道，可与 cache/MIR 并行 | M | 五类失败/预期负例分类；项目与 fixture 共用 runner |
| P0 基础设施 | G6-1 → G6-2/G6-3 | audit 泳道：G6-1 先行，G6-2/G6-3 可并行；G6-3 默认零外部进程优先 | S / M / M | G6-3 Git `.git/index`/三态夹具需真实 git 仓库；--verify-git 单独 PR/提交可选 |
| P1 核心收益 | G1-3、G1-5、G1-6 | build-cache 泳道：G1-3 依赖 G1-2；G1-5 依赖 G1-2 可并行；G1-6 硬依赖 G1-1..4 最后合并 | M / M / L | G1-6 并发/损坏/清理为压力类；G1-5 不写入口断言 |
| P1 核心收益 | G2-1 → G2-2 → G2-3 ∥ G2-4 → G2-5 | MIR 泳道串行骨架（G2-3/G2-4 可并行不同文件/同一分析接口需协调） | S / M / M / M / M | types.scm 共享文件并发改动需串行合并/评审；--no-dbm 在 G2-2 落地 |
| P1 核心收益 | G4.1-1 → G4.1-2 → G4.1-3 | JSON 泳道顺序推进；可与 hash 泳道并行 | S/M / M / M | 扫描边界单 PR；磁带/物化分 PR |
| P1 核心收益 | G4.2-1（3 PR）→ G4.2-2 ∥ G4.2-3（汇总） | hash 泳道：G4.2-1 PR-1/2/3 串行；G4.2-2 可在布局后并行；G4.2-3 汇总 | M / M/L / M | GC 集成 PR-2 前不得默认启用新布局 |
| P1 核心收益 | G3-1 → G3-2 → G3-3 | runtime/scheduler 泳道串行（API/时钟/同步依赖），可与 MIR/JSON 并行 | M + M/L / M / M | G3-1 分两 PR；虚拟时钟/定时器、同步各自域 |
| P2 探索与生态 | G1-7..G1-11 | build-cache/affected 泳道；G1-7/8/9/11 研究/可选可并行子分支，G1-10 分两 PR；与其它泳道并行 | M/L（各） | 研究卡 no-go 默认关闭；G1-10 优先 PR-1 核心 |
| P2 探索与生态 | G2-6..G2-8 | MIR 验证/实验泳道；G2-7 fuzzer 可与 G2-6 并行；G2-8 最后固定基准 | M / L / M | 100k fuzz 夜间分片，不进 unit |
| P2 探索与生态 | G3-4..G3-9 | scheduler 探索/集成泳道；G3-4..6 顺序依赖 G3-1..3；G3-7/8 可选并行；G3-9 汇总 | M/L（各） | G3-7/8 no-go 满足依赖；压力/夜间套件 |
| P2 探索与生态 | G4.3-1、G5-1..G5-4 | 实验/View 泳道：G4.3-1 独立 Linux；G5-1 先行安全核心（L），G5-2/3/4 可在 G5-1 后并行（G5-4 需 pin mynpl commit） | M / L / M / M / L | 共享 View 语法等两端示例后冻结；跨仓只认 pin |
| P2 探索与生态 | G7-1..G7-4 | 报告/门禁泳道：依赖各自任务收口；G7-4 最后 | S/M（脚本/报告） | 记录 `experiment_complete`/`target_met`；研究卡 no-go 计入 |

**并行度约束**：可持续并行约 4–5 条泳道（cache/affected、MIR、JSON/hash、scheduler、view/audit/parity）；共享文件（`lib/npl/compiler/mir/types.scm`、`lib/npl/compiler/driver/driver.scm`、`runtime/npl.h`/`gc.c`/`hashtable.c`、`apps/npl/commands.scm`、`apps/npl/test.scm`）的改动按卡串行评审/合并，其他文件可并行。四张重卡先合 PR-1 核心（G1-4 核心链接缓存、G1-10 核心选择、G3-1 核心 API、G4.2-1 布局核心），极端注入/共享部署/完整回查/回调矩阵按后续 PR 完成，**但每张卡只有全部阶段通过才标整卡验收通过**。

---

## 2. Phase 0：基线与计数器（G0）

> 本阶段不承诺产品加速；验收重点是**测量可信、口径固定、开关关闭时零/低干扰**。G0-1 先交付最小 schema/比较器/自测脚手架；G0-2..6 各自交付 suite 语料/计数器/基线并独立验收；G0-7 作为 Phase 0 出口汇总并冻结完整基线与 200× 对照。每个 G0 条目不依赖其它 Track。

### G0-1 基准脚手架与比较器

- **入口/交付**：新增 `tools/bench_grace.py` 的**最小脚手架**：JSON schema/字段定义、百分位与倍率比较器、suite 子命令骨架与 `--self-test`；固定语料生成/基线采样接口约定；`bench/grace/README.md` 记录口径。**不交付完整基线报告，也不在本卡冻结全部 200× 对照**——完整基线冻结与对照清单在 Phase 0 出口 G0-7 交付。
- **必须行为**：
  - 子命令骨架至少覆盖 `build`、`json`、`scheduler`、`mir`、`hash` 这五个 **Phase 0 必需 suite**；`view`、`audit`、`parity`、`thp` 仅为**预留子命令/schema 占位**（G0-1 可解析入口但明确返回 `reserved / not part of Phase 0 baseline`，不要求语料/基线/性能实现，也不允许把占位空结果当作基线）；公共 `--output`、`--compare`、`--runs`、`--seed`、`--allow-dirty` 参数解析与错误处理；
  - 记录字段 schema：`commit`、工作区干净标记、OS/arch、CPU、`nplc`/`qbe`/`cc` 版本与路径、构建类型、相关环境变量、语料 SHA-256、时间戳、样本原始值；所有 G7 输出 schema 预留并校验 `experiment_complete` 与 `target_met` 两个独立布尔字段；
  - 统一定义百分位方法（最近秩或线性插值必须在 README 固定）、预热/样本数、倍率方向（`candidate/base`）；JSON schema 版本化；
  - 脏工作区默认拒绝（需 `--allow-dirty` 并标记结果不可作为基线）；对比器对元数据关键字段不一致/缺失直接拒绝；
  - 各 suite 的语料、指标与基线由 G0-2..G0-6 自己生成，本卡只需提供公共 schema/比较器接口，使各 suite 可独立落地。
- **独立验收**：
  - `tools/bench_grace.py --self-test`：用固定合成样本校验 p50/p95 计算、比值方向、缺失字段拒绝、元数据不一致拒绝、`experiment_complete`/`target_met` 缺一拒绝、schema 版本处理；输出 JSON 可被 `(npl json)` 解析；
  - 新增 `tests/unit/grace-bench-schema.scm`：通过子进程调用 `--self-test`、空 suite、错误参数、无效/缺字段输出，断言退出码/JSON schema/拒绝 dirty/缺字段行为；`view/audit/parity/thp` 占位返回明确 `reserved` 状态且不冒充 Phase 0 基线；不要求五个完整 suite 语料存在即可通过本卡；
  - **[验收] 开销（主指标）**：基准 harness 自身计入计时区外；自测 <5 s；每次测量保存原始样本，不预丢弃慢样本；对比输出包含相对基线的绝对值与倍率；schema/comparator 约定清晰可供 G0-2..6 复用。
- **证据**：工具/schema/比较器自测输出、`bench/grace/README.md`；完整基线见 G0-7。

### G0-2 构建阶段计数器与 50/500 模块语料

- **入口/交付**：`apps/npl/{cache,commands,test}.scm`、`lib/npl/compiler/driver/{driver,deps,module,link,shared}.scm` 增加 `NPL_BUILD_TRACE` 事件；新增 `tools/bench_grace.py build` 语料生成器（50 与 500 模块，链式+菱形依赖、稳定入口、可编辑函数体/导出接口/导出宏/初始化）。
- **必须行为**：
  - 事件覆盖 `scan`、`module-compile`、`entry-compile`、`assemble`、`link`；字段含 `hit`、`reason`、`key`、`spawn`（是否真正启动编译/链接进程）、耗时；同一进程内多模块并发时线程安全、顺序稳定排序；
  - 计数器不得改变实际命令/输出；开关关闭时不创建文件、不写 stderr；
  - 语料项目 schema-3 合法，可在全新 `NPL_HOME` 下冷构建；模块可单独修改私有函数体、导出接口、导出宏、模块顶层初始化。
- **独立验收**（新增 `tests/unit/grace-build-fixture.scm`）：
  - `fixture-deterministic`：同 seed 生成两次目录内容摘要一致；50/500 模块数量与依赖拓扑断言准确；
  - `trace-cold-run-counts`：隔离 `NPL_HOME` 冷构建 trace 的 scan/module/entry/assemble/link 次数与预期/包装脚本日志一致；`NPL_BUILD_TRACE` 文件 JSONL 每行可解析；
  - `trace-off-no-output`：不设置环境变量时不产生 trace 文件、stderr 不含 trace 行；
  - `wrapper-consistency`：用临时 `NPL_CC`/`NPL_QBE` 包装脚本记录真实调用，trace 中 spawn/阶段计数与实际调用一致（嵌入 QBE 路径由 trace `assemble` 记录且标记 `embedded`）；
  - **[验收] 性能/开销**：50 模块热构建在 trace 关闭时相对无计数基线退化 <2%（中位数）；开启时额外开销 <15%；500 模块语料生成与基线补跑可在 CI 预算内完成（记录耗时）。
- **证据**：基线 JSON（macOS arm64 + Linux x86_64）、trace 关闭/开启对比、冷构建阶段计数。

### G0-3 JSON 语料、指标与基线

- **入口/交付**：`tools/bench_grace.py json` + `bench/grace/json/` 生成器；测量脚本按模式（`inexact`/`exact`/`raw`、`symbol`/`string` 键）运行现有 `lib/npl/json.sld` 的 `string->json`、`json-read`、`json-write`；记录错误语料对照表；**前移冻结重复小比例字段查询对照**：固定查询路径集合、访问比例（如 1%/10%/热字段）、查询次数 N（覆盖多档回本区间）、现有物化后访问基线，以及一个在基准脚本内构建的等价预建索引参考（不得由被测新索引实现生成预期/基线）。
- **必须行为**：
  - 生成固定 10 MiB 与 100 MiB 合法语料（对象/数组/短长字符串/转义/Unicode/整数/小数/指数/嵌套/重复键）与无效语料（前导零、尾逗号、非法转义、单独代理项、控制字符、截断、超深嵌套、超限数字/字符）；
  - 输出口径：输入字节、读入/扫描耗时、完整物化耗时、峰值 RSS、年轻代分配字节、GC 次数/暂停；结果表示签名（规范化结构摘要、键顺序/重复键计数）；错误原因文本与 `json-error?` 分类；重复查询的基线与等价预建索引建成时间/内存/查询延迟；
  - 同时测 `npli` 与 `nplc` 产物输出摘要一致（基线已有解析器作为 oracle）。
- **独立验收**（新增 `tests/unit/grace-json-bench.scm` 或 harness 自测）：
  - 语料生成确定性/大小精确（10 MiB、100 MiB）与校验和稳定；无效语料每项都产生预期 `json-error?` 且不崩溃；
  - 对小型固定样本，结果结构摘要、键类型/顺序/重复键、数字模式表示、错误原因与现有测试一致；指标字段非空且守恒（分配/GC 字段单调关系合理）；
  - 重复查询基线完整：固定路径/访问比例/查询次数清单存在；现有物化路径与等价预建索引的结果等价（对固定小样本 diff），记录总耗时与首轮建索引成本；
  - 默认 CI 用缩小样本（如 1 MiB）做冒烟，100 MiB 完整基线在报告机器上生成并保存；
  - **[验收] 开销（主指标）**：测量关闭时不改变库/程序行为；harness 计时区外开销 <2%。
- **证据**：`phase0-baseline.md` 中 10/100 MiB 基线表（吞吐、RSS、分配、GC）、无效语料结果表、重复查询/预建索引基线表。

### G0-4 调度轨迹格式、语料与基线

- **入口/交付**：`runtime/{virtual-thread.c,virtual-thread-sched.c,io-poller.c,thread-sched.c,clock.c}`、`lib/npl/thread/virtual.sld` 的基线测量脚本与轨迹 schema（后续 G3 使用）；语料场景：同时 join、取消与超时、同刻定时器、mutex/condvar、真实 `sleep 60s`（可缩放、报告单独跑一次或按 1s/60s 两次）、**原本无等待 yield/join 场景**；在 Phase 0 冻结等待/无等待两组对照（逻辑工作量、调度/失败计数、进程启动分项、相同 wall 时限内可探索调度数/命中失败数的统计口径），供 G7-3 与后续无等待优化比较。
- **必须行为**：
  - 定义版本化 JSONL/结构化轨迹 schema：事件类型（create/start/ready/run/yield/park/wake/timer/cancel/complete/error）、逻辑时间/虚拟时间（若可用）、vt 标识/名称、原因；不记录指针地址，跨运行可哈希；
  - 基线记录当前生产多 carrier 行为：同场景重复 20 次的轨迹 digest 变化、wall/p95、进程启动成本、wait/park/helper 计数、OS 定时器等待；无等待场景单独记录调度开销/吞吐/每调度成本；
  - 展示当前 `sleep 60s` 真实耗时为基线（可在发布/夜间跑一次 60s；普通 CI 用 0.2s 并线性标注）。
- **独立验收**（新增 `tests/unit/grace-det-baseline.scm`）：
  - 轨迹样例通过 schema 校验（事件顺序、字段类型、单调序号）；固定合成轨迹的规范化 digest 稳定；
  - 同场景 20 次基线轨迹至少展示当前非确定性（或记录已知稳定点并解释）；每个场景输出等待/调度计数；无等待场景基线含绝对 wall/调度数，并声明与长等待场景分开报告；
  - trace 完整记录场景中所有 vthread 生命周期，缺失/多余事件使校验失败；
  - **[验收] 开销（主指标）**：轨迹关闭时生产调度退化 <2%；开启 <10%；不改变线程语义；进程清理后无残留线程/文件。
- **证据**：基线轨迹摘要、等待时间表、生产多 carrier 基线；该 schema 作为 G3/G7 的统一比较依据。

### G0-5 MIR 检查计数与热循环语料

- **入口/交付**：`lib/npl/compiler/mir/{types,contify,print}.scm`、`lib/npl/compiler/driver/driver.scm`、`lib/scheme/internal/orgasm.scm` 增加可关闭的统计；`bench/grace/mir/` 正/负热循环语料（向量求和、字节向量校验、嵌套循环、边界分支、未知长度/未知下标、可变绑定、调用失效、除以常量/变量/零、溢出边界）。
- **必须行为**：
  - 静态计数：`--emit=mir` 中每条目标访问是 checked 还是 `%unsafe-*`，按函数/位置稳定输出；
  - 动态计数：编译/运行可选插桩（编译期开关或环境变量控制，关闭时零代码影响）统计实际执行的有界检查/类型/溢出/除零检查次数；
  - pass 耗时：记录 `types`、`contify` 等相关 pass 耗时；原因报告留到 G2-5 细化，但基线需能区分“未尝试/未消除”；
  - 语料带 loop 次数与预期动态检查数，可编译成独立基准程序。
- **独立验收**（新增 `tests/unit/grace-mir-counters.scm`）：
  - 已知简单循环中 MIR 静态 checked/unsafe 计数精确；动态检查计数等于迭代次数（含 0 次/边界早退情形）；
  - 负例（负下标、空容器、未知参数）保持 checked 计数 >0；输出结果与异常不变；
  - `--emit=mir`/`--emit=ssa` 输出稳定可重复；计数器关闭时编译产物与未插桩版本字节一致（或语义/性能一致且无计数符号）；
  - **[验收] 开销**：计数关闭时原生执行与基线差异 <2%，开启时报告开销系数；基线记录固定热循环时间、编译时间、代码体积。
- **证据**：各正/负循环的 MIR 片段摘录、静态/动态计数基线、执行时间基线。

### G0-6 哈希表语料、内存/吞吐指标与基线

- **入口/交付**：`runtime/hashtable.c`、`lib/npl/hashtable.sld`/`hashtable.scm`、`lib/srfi/125*` 相关测试；新增 `tools/bench_grace.py hash` 与 `bench/grace/hash.scm`（或等价 NPL 基准）。
- **必须行为**：
  - 1,000,000 整数键与 1,000,000 字符串键；操作：批量插入、命中/未命中查找、更新、删除后重插、遍历、复制；负载因子（如 25%/50%/75%）与键分布（顺序、随机、共享前缀字符串、对抗碰撞）；
  - 指标：进程峰值 RSS、表结构占用/活跃字节、每操作 ns、GC 次数/暂停；支持强制 minor/major GC（小 nursery）与长跑稳定性；诊断查询（容量/已用槽）不得影响常规 API；
  - 现有 SRFI 125 语义测试作为正确性基线；记录不同平台（macOS arm64、Linux x86_64）基线。
- **独立验收**（新增 `tests/unit/grace-hash-baseline.scm`）：
  - 小规模（如 10k 键）结果与参考 alist/model 一致；规模参数、键分布、负载参数可复现；
  - 指标 JSON 字段完整；峰值内存/操作计数稳定；强制 GC 场景正确；
  - **[验收] 开销**：统计关闭时哈希表常规吞吐差异 <2%；诊断接口仅基准模式启用。
- **证据**：基线内存/吞吐表（含峰值 RSS、表占用、操作延迟）、GC 压力结果、平台信息。

### G0-7 Phase 0 出口：完整基线冻结与 200× 对照清单

- **依赖/入口**：G0-1..G0-6（全套 schema/比较器、各 suite 语料/计数器与基线就绪）；`tools/bench_grace.py freeze`/校验入口、`bench/grace/controls/`（或等价配置）、`docs/grace-results/phase0-baseline.md`、原始 JSON 归档。
- **交付**：
  - 汇总并发布完整 Phase 0 基线报告/原始 JSON，**必需 suite ID 固定为 `build`、`json`、`scheduler`、`mir`、`hash` 五个**（约等于 G0-2..G0-6）：构建（50/500 模块）、JSON（10/100 MiB + 无效/查询语料）、调度（长等待/无等待轨迹基线）、MIR 热循环、哈希表；每个基线含 commit/主机/工具链/语料 SHA/冷热 p50/p95/内存/计数器/运行命令；`view`/`audit`/`parity`/`thp` 等不是本出口必需 suite；
  - **冻结 200× 对照清单**：固定的 50+/500+ 模块项目生成配置/摘要；JSON 完整物化与重复小比例查询的现有路径、等价预建索引、查询路径集合、访问比例、查询次数、期望回本区间；调度器虚拟长等待与原本无等待场景/逻辑工作量/调度与失败计数/进程启动分项；同时冻结无等待探索/失败对照口径与 CI 代表机器规格；
  - 冻结基线提交/工具链/构建选项/计时边界；生成可校验的对照 manifest（路径、SHA-256、参数、seed）；后续任务/G7 只能引用该冻结清单或显式记录重新冻结原因。
- **独立验收**（新增 `tests/unit/grace-baseline-freeze.scm` + `tools/bench_grace.py baseline-check`）：
  - `all-suite-baselines-present`：`baseline-check` 按固定必需 suite ID 列表 `["build","json","scheduler","mir","hash"]` 检查基线 JSON 与报告存在、schema/元数据完整；用 G0-1 比较器可解析；**逐个删除/缺失任一必需 suite 或字段 → 校验失败**；存在额外必需清单外数据不替代缺失项；
  - `controls-frozen-and-reproducible`：50/500 模块、JSON 查询/预建索引路径/比例/查询次数、调度长等待/无等待场景与基线、固定 MIR/哈希集在清单中带摘要；按同一配置重新生成语料/对照摘要一致（不重新定义指标/查询次数）；修改固定输入或删除对照项使校验失败；
  - `metadata-and-report-consistency`：报告中的数字与原始 JSON 一致；所有基线标明 commit/工作区干净/平台/工具链；跨平台缺失（如未跑 macOS 或 Linux x86_64）明确报缺项，不以单平台冒充完整；
  - **[验收] 主指标/出口门槛**：五个必需 suite 的完整、可复现、可追溯基线与 200× 对照 manifest；不承诺产品加速；`target_met` 字段此时可均为未评估/占位 `false`，但 schema/字段必须有效。
- **证据**：`phase0-baseline.md`、冻结 manifest、原始 JSON 归档路径、复现命令与 `grace-baseline-freeze.scm` 输出（含五个 suite 清单）。

### G0-8 测试基础设施：可复用故障注入/TOCTOU/包装器 harness

- **依赖/入口**：无产品依赖（只新增测试辅助模块，不进入生产构建）；`tests/grace/harness/`（或等价辅助库，NPL 优先）、`tests/unit/grace-harness-selftest.scm`（纯逻辑部分）、`tests/grace/smoke/harness-selftest.scm`（子进程/包装部分）。供 G1-1/2/3/4、G1-6、G1-10、G3-1、G4.2-1 等复用，避免各卡重复且脆弱的 shell/包装测试。
- **交付**：
  - 阻塞/门控包装器工具：包装真实 `nplc`/`cc`/`qbe`/链接器/自定义工具，用 sentinel 文件实现确定性 pause/resume/step（禁止 `sleep` 竞态）；支持在执行前/中注入替换/恢复文件（A→B、A→B→A，保留或指定 size/mtime）、注入退出/崩溃码、记录真实调用日志；
  - 文件/目录 fixture 工具：同路径同大小/同 mtime 替换、原子/非原子替换、构建/发布中断注入、并发多进程启动/同步、清理临时目录与子进程（`dynamic-wind`/trap 保证失败不泄漏）；私有 SDK/`NPL_HOME`/Git store/伪工具 PATH 隔离模板；
  - 断言辅助：trace JSONL 解析/精确计数、exit/stdout/stderr 捕获与稳定错误分类、GC 压力环境变量运行器、独立 HTML 转义/解析 oracle 接口（若 G5 需要，可在 G5 前增量扩展；本卡先交付缓存/调度所需部分）；
  - 明确 harness 结果可重复、不依赖真实时间巧合、不吞失败；支持按测试层运行（见 §0.1）。
  - **测试分层 runner/manifest**：在 `tools/run-tests.scm`/测试配置中新增或注册 `grace-smoke`、`grace-stress`、`grace-perf` 子 suite（支持现有 `--shard K/N`）；默认 `unit` 只收集纯逻辑快速测试，不自动跑 `tests/grace/{smoke,stress,perf}`；标签/目录映射校验无重复无遗漏；`grace-smoke` 在常规 PR CI 运行（分片预算固定记录），`grace-stress`/`grace-perf` 夜间/显式触发。所有卡片中的 `tests/unit/grace-*.scm` 只是逻辑名，按内容分配层：纯逻辑留 `tests/unit`；子进程/包装器/故障注入/GC 压力/真实链接器/大语料按大小移入 `tests/grace/smoke|stress|perf`（在对应卡验收项注明）。
- **独立验收**（新增 `tests/unit/grace-harness-selftest.scm` + `tests/grace/smoke/harness-selftest.scm`）：
  - `blocking-wrapper-deterministic`：包装器在真实命令前 pause，测试通过 sentinel 确认已停住后做替换/恢复再 resume；重复 50 次无 `sleep`、无偶发竞态、调用日志与顺序稳定；超时/失败时子进程被终止、无孤儿、临时目录清理；
  - `replacement-preserves-or-sets-metadata`：A→B、A→B→A 替换可按需保留 size/mtime 或指定值；断言恢复后可读出 A 内容且 metadata 符合预期；中断/清理异常路径无泄漏；
  - `isolation-and-fake-tools`：隔离 `NPL_HOME`/临时 SDK/Git store/伪命令 PATH 模板中运行真实工具与包装器互不干扰；伪工具 sentinel 日志可验证 0 次或精确次数调用；并发进程启动/等待无挂起；
  - `harness-does-not-enter-production`：新增文件只在测试目录/测试脚本，不进入生产二进制/安装产物；
  - `layer-runner-and-budget`：默认 `--suite unit` 不收集 `tests/grace/{smoke,stress,perf}` 任何文件；`grace-smoke` 按 shard 正常运行/失败能失败；`grace-stress`/`grace-perf` 不被默认 CI gate 触发；标签/目录清单与 runner 发现一致；默认 unit 因新增纯逻辑 grace 测试的总增量时间记录并设基线预算（如代表机器 ≤5 s 或 ≤10%，以实测固定）；smoke 总预算/分片报告存在；非 `grace` 既有测试行为不变；
  - **[验收] 主指标/规模**：harness 自测快速部分 ≤5 s、smoke 部分 ≤30 s（CI 预算）；分层 runner 默认 unit 不膨胀；可复用 API 文档/示例齐全；本卡为测试工程辅助，无产品倍率指标。
- **证据**：harness 模块/示例、自测输出、无孤儿/清理验证、分层清单/runner 预算记录。

---

## 3. Track 1：原生缓存与精确失效（G1）

> 现有基础：`apps/npl/cache.scm` 已有分模块缓存（`build-module`/`verify-module`/原子 `with-stage`+`fs-rename`/反向图落盘）、`cache-toolchain` 指纹、并行波次编译；`commands.scm` 的 `build`/`run`/`cache clean`；`driver/*.scm` 的 `--emit=deps`、`--emit=module`、最终链接；`nplm-write.scm` 的 `iface-hash` 与 `nplm-load.scm` 的共享阅读器。下面任务均要求**先测量后改默认**，所有失效条件以实际计数/行为断言，不能只以文件存在判定。

### G1-1 依赖扫描缓存（scan cache）

- **依赖/入口**：G0-2；`apps/npl/cache.scm`、`apps/npl/commands.scm`、`lib/npl/compiler/driver/deps.scm`、共享前端查找/`expand-includes`/`cond-expand` 解析路径。
- **交付**：
  - 分别缓存“依赖扫描结果”（graph 行、`npl-cond-expand-availability`、是否触发 inline fallback）与扫描输入清单；命中时真正跳过 `nplc --emit=deps` 进程；
  - 扫描键/校验覆盖：入口源、所有 `include`/库源文件、解析到的接口文件、包清单/锁文件、`NPL_STDLIB_ROOT`/`NPL_IFACE_PATH`/`NPL_PROJECT_MAP`/`NPL_NATIVE_PATH` 等影响解析的环境、平台特性、库/包含文件搜索顺序；**负存在探测**（扫描时曾不存在的优先候选路径）在后续出现时必须失效；
  - **扫描输入-结果一致性（与 G1-2 同约束）**：缓存的依赖图必须对应解析器**实际读取的输入内容**。把扫描消费的输入冻结为稳定只读快照并从快照路径扫描（key 记录快照摘要），或验证实际读取内容（必须能证明读取到的内容与 key 一致，例如读取路径记录/不可变句柄）；**仅比较扫描前后路径文件摘要不合格**（A→B→A 会漏检）。不一致则丢弃/重试/按普通路径不缓存，绝不把 B 的依赖图发布到 key(A)；
  - 缓存条目版本化、清单含 key+digests，原子发布；损坏/不完整条目按未命中处理并重建；提供 `NPL_BUILD_TRACE` 的 `scan` 事件（`hit`、`reason`、`spawn`、耗时）。
- **独立验收**（新增 `tests/unit/grace-build-scan-cache.scm`，CLI 测试用隔离 `NPL_HOME`/临时 SDK 包装脚本）：
  - `scan-hit-zero-spawn`：同项目第二次冷启动构建 trace `scan.hit=1`、`scan.spawn=0`，包装脚本未记录 `--emit=deps` 调用；
  - `include-change-misses` / `delete-included-errors`：改/删 `include` 文件后 scan miss，产物按新内容构建或给出与冷构建相同错误；
  - `cond-expand-availability-miss`：改变 `cond-expand` 分支相关输入（特性可用性或被探测库出现/消失）导致 scan miss，`availability` 与冷构建一致，inline fallback 行为一致；
  - `manifest-lock-search-order-miss`：改 `package.meta`/`package.lock`、添加更高优先级同名库文件、改变 `NPL_IFACE_PATH`/`NPL_STDLIB_ROOT`/`NPL_PROJECT_MAP` 顺序 → miss；创建缓存时不存在但现在存在的候选 → miss；改无关环境变量（如 `COLUMNS`）→ 仍 hit；
  - `scan-toctou-a-b-a`：阻塞/注入包装器让扫描在“计算 key/冻结输入”后读取版本 B（B 的 import/include 集合不同，产生不同依赖图），随后在扫描结束/缓存校验前把同路径文件恢复为 A；断言旧 key(A) 下不会缓存 B 的依赖图/availability（快照模式下读到 A 并缓存 A 图，或检测实际读到 B 后拒绝/按 B 另存/重试），随后正常构建依赖选择与冷构建一致；仅比较前后文件摘要的实现会在此失败；
  - `corrupt-concurrent-atomic`：截断/删除/写坏扫描清单 → miss 重建不崩溃；并发两个进程同冷扫描均成功、最终缓存可验证、无半成品清单可见；
  - `fallback-preserved`：`has-inline-availability?` 触发时仍走原整程序编译路径并记录原因，不误用模块缓存结果；
  - **[验收] 主指标/性能目标**：`nplc --emit=deps` 调用数 0（消除型主指标）；报告 50/500 模块热扫描阶段 p50/p95/绝对时间（[Telemetry] 参考目标 50 模块 ≥5×、500 模块 ≥10×，不达标仅报告不否决正确性）；冷构建开销 ≤5%；编译子进程次数可核对。
- **证据**：scan trace 命中/逐项失效表、scan A→B→A 注入测试日志、50/500 模块前后耗时、包装脚本调用计数。

### G1-2 模块编译缓存键完整性与精确失效

- **依赖/入口**：G0-2；`apps/npl/cache.scm`（`cache-toolchain`、`compile-module-graph`、`build-module`、`verified-module?`）、`apps/npl/native.scm`、共享前端包元数据读取。
- **交付**：
  - 审计并补全模块编译键：内容摘要而非 mtime；compiler/QBE/CC/目标、runtime、`include/npl` 头文件、`lib/npl/native` 文件、c-struct layouts 元数据、模块源与接口内容、依赖接口摘要、编译选项（`--native`、`--prune`/`--no-prune`、`--profile`、`--strip-debug`、`--ipo`、`-I`、`--package-meta` 路径及内容中对前端生效的字段）、`NPL_*` 影响输出的环境；
  - 同一路径内容替换（保持大小/mtime 或原子替换）必须失效；只 touch 不改内容保持命中；失败编译不产生缓存条目/清单；
  - **构建中 TOCTOU 防护（主契约）**：key 必须对应编译器**实际消费的输入内容**。实现必须把模块编译消费的源/include/接口/包元数据生效字段/dev 工具冻结为私有只读输入快照并以快照路径编译（key 记录快照摘要），**或**以能证明编译器实际读取内容的方式验证（如让编译器只读快照/冻结句柄、或读取路径逐输入记录实际内容摘要）。**仅比较编译前后路径文件摘要在 A→B→A 下会漏检，不合格**。不一致则丢弃结果并重试/报错，绝不把新输入产物发布到旧 key；无法冻结或验证的输入按普通路径不缓存并记录原因；
  - 与 G1-5 协作预留 `caller-digest` 消费接口（本任务先保证现有接口摘要与所有编译输入正确，不改变 `.nplm` 格式契约）。
- **独立验收**（新增 `tests/unit/grace-build-module-cache.scm`）：
  - `module-hit-zero-compile`：热运行 trace `module-compile.spawn=0`（全命中）；
  - `same-path-same-mtime-replacement`：用相同长度且还原 mtime 的新内容替换模块源/接口/头文件/runtime/包装脚本 `NPL_CC`/`NPL_QBE`/cstruct 元数据，逐项断言对应模块 miss、重新编译并使用新内容，产物行为与冷构建一致；
  - `touch-only-hits`、`unrelated-env-hits`：仅改时间戳或无关环境不触发编译；
  - `options-and-package-meta-miss`：改变 `--prune`/`--strip-debug`/`--profile`/`--ipo`/`--native` 或影响前端的 `package.meta` 字段 → 重编译/重建，不出现旧产物；
  - `toctou-input-swap-blocking-wrapper`：用阻塞包装器/触发器在“计算 key/冻结输入”与“编译器实际打开输入”之间停住，替换同路径源/include/接口 A→B（编译输出带可识别常量）；恢复后断言：(a) 旧 key(A) 若存在产物，其行为严格对应 A（快照语义），或旧 key 未发布且重试为 B（验证重试语义）；(b) key(B) 存在且对应 B；不存在 key(A) 却输出 B 的污染；随后冷构建/正常构建行为正确；
  - `toctou-a-b-a-restored-before-verify`：在 key/冻结后让编译器实际读取 B（B 的编译输出/副作用带可识别常量），然后在编译器退出/验证结束前把路径文件恢复成 A，使“编译前摘要 A、编译后摘要 A”成立；断言仍不能把 B 产物发布到 key(A)（稳定快照应编译 A；实际读验证应发现 B 并拒绝/另存 key(B)/重试）；本用例用于否决不满足实际读验证的 before/after 摘要实现；
  - `private-change-no-downstream`：模块 A 私有函数体改动只重编 A（依赖方接口摘要未变时不重编，详见 G1-5）；
  - `failed-compile-not-cached`：语法/类型错误两次运行均返回相同非零状态与诊断、无缓存条目；修复后成功；
  - `concurrent-and-corrupt`：两个进程同键只触发一次编译（包装计数=1 或验证互斥锁/原子发布），损坏清单/对象/接口均判 miss 重建；
  - **[验收] 主指标/性能目标**：热构建模块编译子进程数 0；50 模块单模块改动编译 1/N（报告相对全量编译量，[Telemetry] 目标 ≥5×，500 模块 ≥10×）；冷构建不回退 >5%；报告模块编译阶段 p50/p95 与计数。
- **证据**：逐项失效矩阵、TOCTOU A→B 与 A→B→A 注入测试日志、包装调用计数、模块缓存条目 schema 示例。

### G1-3 入口编译阶段缓存

- **依赖/入口**：G1-2；`apps/npl/cache.scm`（`build-with-modules`）、`lib/npl/compiler/driver/{driver,module,link}.scm`、`commands.scm`。
- **交付**：
  - 将入口编译从最终链接动作中拆出可缓存单元（入口源展开→入口对象/所需生成物），键覆盖入口源、消费到的接口/调用方摘要、编译选项、toolchain、内联 fallback 决策；
  - 与 G1-2 相同的 TOCTOU 防护：入口源/接口/包元数据冻结为私有快照，或以能证明实际读取内容的方式验证（不得仅比较前后路径摘要）；无法冻结/验证按普通路径；
  - 命中时跳过入口展开/SSA/汇编/对象编译，仅进入链接（链接缓存见 G1-4）；保留 `has-inline-availability?` 时的整程序编译路径与失败语义；
  - 失败编译不缓存、不破坏已有输出；提供 `entry-compile` trace 事件与原子发布。
- **独立验收**（新增 `tests/unit/grace-build-entry-cache.scm`）：
  - `entry-hit-zero-spawn`：同源无改动第二次 `npl run` 的 `entry-compile.hit=1`、`spawn=0`（或编译阶段无入口编译调用）；
  - `module-body-change-entry-hit`：仅模块私有体改动时入口编译命中，只有该模块重编（随后链接执行，见 G1-4），输出行为正确；
  - `interface-or-source-change-misses`：改入口源、改导出签名/宏/内联模板 → 入口 miss 并重编译，行为与冷构建一致；
  - `entry-toctou-input-swap`：阻塞包装器在 key/快照与入口编译消费之间替换入口源或接口 A→B；断言旧 key 不产出 B 行为（快照 A 或检测后重试 B），key(B) 对应 B；
  - `entry-toctou-a-b-a`：同样的阻塞注入让入口编译实际消费 B，然后恢复 A 使前后路径摘要一致；断言 key(A) 不得得到 B 产物（稳定快照读 A 或实际读取验证发现 B 并拒绝/另存/重试）；
  - `inline-fallback`：触发 inline availability 的模块/项目仍走整程序 fallback，trace 原因正确，产物一致；
  - `failure-and-atomic`：入口语法错误重复运行结果/诊断稳定、不缓存；并发同键只编译一次；中断/残留 stage 不影响下次构建；
  - **[验收] 主指标/性能目标**：入口编译阶段命中时 0 次入口编译工具调用（消除型）；报告入口阶段耗时（[Telemetry] 参考目标 ≥5×）与阶段 p50/p95；报告单函数体改动路径的阶段计数（应为模块编译 1、入口编译 0、随后链接 1 或命中）；50 模块热构建入口阶段无回归。
- **证据**：入口缓存键字段表、trace 计数、命中/失效/TOCTOU（含 A→B→A）测试输出。

### G1-4 最终链接缓存与真实链接动作指纹（分阶段 PR）

- **依赖/入口**：G0-2、G0-8；`apps/npl/cache.scm`、`apps/npl/commands.scm`、`lib/npl/compiler/driver/{link,shared,module,driver}.scm`、`apps/npl/native.scm`；`npl cache clean`。**本卡用真实对象文件 + 真实链接器独立验收**（通过纯链接/`--no-precompile` 或测试直接调用链接缓存入口），不要求 G1-1 扫描缓存或 G1-3 入口缓存完成；全链路（scan/module/entry/link 全部 0 进程）只在 G7-1 验收。
- **分阶段合入（控制单 PR 体积；整卡完成需两阶段，核心可先合入）**：
  - **PR-1（核心链接缓存，M 规模，P0 可先合入）**：单对象/单 archive 的 key/命中/真实对象+真实链接器验收、输入同路径替换/TOCTOU A→B 与 A→B→A 基础、失败不缓存、单文件用户可编辑输出原子发布、隐私缓存不可原地写；复用 G0-8 包装器；此阶段任务状态为“核心已合入，共享部署加固未完成”，不计整卡通过。
  - **PR-2（共享部署原子切换与故障注入，L 规模，P1/P2 加固）**：多文件共享部署（真实编译链接的 `.so/.dylib` fixture + 真实可执行文件 + 临时 SDK 布局，不用假脚本/mock 动态加载）完整版本暂存与原子切换、写入/切换各阶段崩溃/中断/并发发布注入、`cleanup-live-process`、用户编辑/清理组合；明确允许修改 `apps/npl/native.scm`/`driver/shared.scm`/`lib/npl/compiler/driver/shared.scm` 或引入最小共享库部署层，不把这项隐性依赖藏在夹具里；只有 PR-2 全部验收通过，G1-4 才算整卡完成。
  - 测试分层：纯逻辑/单对象快速测试进 `tests/unit/grace-link-cache.scm`；包装器/故障注入/崩溃/并发/真实共享库运行进 `tests/grace/smoke` 与 `tests/grace/stress`（见 §0.1）。
- **交付**：
  - 独立缓存最终链接/发布动作；键包含真实动作身份：有序对象与库**内容摘要**（模块对象、显式 `.o/.a`、native 静态 archive、runtime archive、共享库链接输入与随产物部署的文件、FFI stub 对象/源、dynlist 等）、实际 compiler/QBE/CC/链接器路径与内容/版本、目标三元组、链接选项与 `-l/-L` 顺序、runtime、native/package.meta 生效配置、有效环境变量（影响链接/搜索/部署布局者）；
  - **输入-动作一致性（含 TOCTOU）**：计算 key 时冻结链接输入为私有只读快照（或验证链接器实际消费的内容；无法证明/冻结则按普通路径不缓存并在 trace 记 `unverifiable`）。仅比较链接前后路径摘要不合格（A→B→A 会漏检）；链接命令只消费与 key 一致的内容；同一路径在“取键后、链接器打开前”被替换时不得把新输入产物发布到旧 key；
  - 同一路径被替换的输入必须失效；探测失败、系统库无法指纹、非标准包装器一律正常构建，不得假命中；
  - **原子发布与共享部署完整性**：私有缓存文件只读/不可原地写；输出为可独立编辑的普通文件/目录副本，非指向缓存的硬/软链接；多文件共享部署（可执行文件 + 随附共享库/runtime/DLL）作为一个完整版本暂存并原子切换/发布（若平台不能一次 rename 多文件，采用版本目录/原子链接或等价提交标记），确保中断、崩溃或并发发布后绝不会观察到可执行文件与随附库来自不同版本；
  - 用户原地编辑输出后再次构建命中：重新发布完整正确版本、不修改私有缓存；缓存 artifacts 被改动/损坏时校验失败重链；`npl cache clean` 覆盖新链接缓存与部署产物存储；
  - 缓存目录私有且不共享可写 inode；清理不会破坏仍在运行进程及其尚需加载的库（发布产物不依赖私有缓存路径；或运行中库已经打开/已复制到输出布局）。
- **独立验收**（新增 `tests/unit/grace-link-cache.scm`、`tools/check-cache-live.sh`；用真实 `.o`/`.a`/共享库和真实编译器链接器或真实 `NPL_CC` 包装）：
  - `link-hit-zero-linker`：用独立生成的真实对象文件和真实链接器运行链接缓存：第二次相同链接 trace `link.hit=1`、CC/链接器调用 0（主指标：真实链接次数），产物为真实可运行程序且行为与独立冷链接一致；不依赖 scan/module/entry 缓存；
  - `same-path-input-replacement`：保持路径/大小/mtime 替换真实对象、显式 archive、native archive、共享库、`stubs` 源/对象、runtime、CC/QBE 包装器内容 → 逐项 miss 并真实重链；静态与共享两种 `--native` 分别断言部署文件更新；
  - `toctou-input-swap-blocking-wrapper`：阻塞包装器在“计算链接 key/冻结输入”后、真实链接器打开输入前暂停，替换同路径对象/archive/共享库 A→B；恢复后断言旧 key(A) 不会产生 B 行为（快照 A 产物或检测到不一致而拒绝/重试），key(B) 产物对应 B；真实运行产物验证；共享库版本与可执行文件匹配；
  - `toctou-a-b-a-input-swap`：让真实链接器实际消费 B（来自替换路径，B 产物打印 B），在验证/发布前恢复 A，使前后路径摘要均为 A；断言 key(A) 不会发布 B 行为产物（稳定快照/实际读验证必须成立），共享部署版本仍一致；
  - `link-identity-matrix`：改链接选项顺序、`-l/-L`、`package.meta` prebuilt/lib-dirs/link-flags/pkg-config 生效结果、环境变量、目标/工具链版本 → miss；改无关环境或输出时间戳 → hit；`unverifiable` 分支每次正常构建且输出正确；
  - `atomic-user-editable-output`：命中输出是普通文件（与缓存 artifact inode 不同；不是 symlink/hardlink）；写坏/编辑输出后下次构建命中仍恢复正确可执行文件且 live edit 不影响缓存；发布中断后目标要么旧完整版本要么新完整版本，无半写；
  - `shared-deploy-fault-and-concurrency`：共享部署（可执行文件 + 随附共享库）在写入/切换各阶段注入终止/崩溃/失败，以及两个并发发布者（同/不同输入）；每次失败后下一次运行/恢复后得到完整一致版本，并发最终可执行文件与随附库版本一致（被测程序报告自身与库的版本并断言相等），不出现可执行文件/库混合版本；
  - `private-cache-immutability`：复用前后缓存文件 inode/mtime/内容不变；改坏缓存 artifact 后 manifest 校验拒绝命中并重建；
  - `cleanup-live-process`：从缓存发布的可执行文件启动长时间运行子进程（必要时加载共享 runtime/native 库），运行中执行 `npl cache clean --build`，进程继续运行并正常退出；之后重新构建仍成功；清理符号链接/越界拒绝用例通过；
  - `failed-link-not-cached`：链接失败无缓存清单、目标不残留旧错误产物；重复失败诊断/状态一致；修复后成功；
  - **[验收] 主指标**：热链接 0 次链接器调用（真实链接次数），报告链接阶段绝对耗时/p95（[Telemetry] 参考目标 ≥10×）；不在本卡要求其它阶段零进程。
- **证据**：链接键字段表、静态/共享替换矩阵、TOCTOU/部署故障注入日志、live process 脚本输出、`npl cache clean` 目录清单。

### G1-5 调用方编译摘要与 ABI/对象/链接输入分离

- **依赖/入口**：G1-2；`lib/npl/compiler/control/nplm-write.scm`、`lib/scheme/internal/frontend/nplm-load.scm`、`apps/npl/cache.scm`、`lib/npl/compiler/driver/module.scm`。
- **交付**：
  - 保留 `.nplm` 既有 `format 3` 读取兼容性与 `iface-hash` 的 ABI 兼容契约（现有测试/旧消费者语义不改）；
  - 新增调用方编译摘要（例如 `compile-digest`；字段/命名可调整）：覆盖调用方编译实际消费的导出宏（syntax-rules/procedural 及其闭包）、隐藏绑定/hidden-exports、传递依赖摘要、IPO effects/ret-types、IPO constants、可被消费的 `ipo-inline` 模板、以及按消费保留的 debug/profiling 输入；
  - 明确规范化规则：**只**规范化经证明无语义影响的位置（例如开启 `--strip-debug` 且非 profiling 时，不进入调用方编译产物的纯源位置变化可规范化；debug/profile 消费时保留位置/信息）；接口稳定但对象变更时：不重编下游，但必须使链接输入失效并重链；
  - 旧格式、缺失/损坏/无法验证的摘要按完整接口输入保守失效（不得假命中）。
- **独立验收**（新增 `tests/unit/grace-caller-summary.scm` + 旧接口夹具 `tests/fixtures/grace-old-nplm/`）：
  - `private-body-same-abi-relink`：改模块私有函数体 → `iface-hash` 不变、调用方 compile-digest 不变、模块对象摘要变化 → 下游模块 0 重编译、链接输入失效并重链（若 G1-4 链接缓存已存在则 link miss；否则正常链接）、运行行为更新；**入口编译命中及其计数归 G1-3/G7-1 验收，本卡不依赖/不断言入口编译次数**；
  - `macro-hidden-transitive-digest`：分别改导出 `syntax-rules`/程序式宏、隐藏宏辅助绑定、传递依赖的可见宏/模板 → 受影响调用方 compile-digest 改变并重编译；不改私有 helper 不误触发；
  - `ipo-effects-consts-inline`：在 `--ipo` 下改 effects/ret-type、常量、`ipo-inline` 模板（含参数/正文）→ 消费方重编译且行为正确；只改不消费的私有体不触发；
  - `debug-profile-consumption`：开启/关闭 `--strip-debug`、`--profile`、移动源码行号：在 debug/profile 实际被消费时对应缓存失效且调试/剖析信息正确；在 stripped+无 profile 模式中确认无语义影响的纯行号移动不导致错误重编（按定义规范化）；两种模式切换产物互不串用；
  - `old-and-invalid-summary`：无新摘要的旧 `.nplm` 可读取并编译；修改旧接口必保守 miss；截断/坏摘要/未知版本按保守失效处理；不产生错误产物；
  - **[验收] 主指标/性能目标**：50 模块单函数体改动：重编译模块数=1、下游模块 0（主指标；入口命中/0 编译由 G1-3 与 G7-1 验收）；报告编译阶段调用量相对全量的比值（[Telemetry] 参考目标 ≥5×，500 模块 ≥10×）与摘要生成对编译 p50 的开销（预算 <2%）；报告 `.nplm` 大小变化。
- **证据**：新旧 `.nplm` 对比、摘要字段说明、逐项失效/不失效矩阵、50/500 模块编译计数（入口计数引用 G1-3/只在 G7-1 验收）。

### G1-6 缓存鲁棒性：损坏、并发、清理与用户原地编辑

- **依赖/入口**：G1-1、G1-2、G1-3、G1-4（统一 scan/module/entry/link 缓存不变量；不要求 G1-5）；`apps/npl/cache.scm`、`apps/npl/commands.scm`、`apps/npl/io.scm`、新增（或统一）缓存清单/锁模块。
- **交付**：
  - 统一所有新缓存命名空间（scan/entry/link/runtime 等）的条目格式：`format`/`version`/`key`/`inputs`/`outputs+digests`；未知版本忽略并重建；部分目录/临时目录忽略/清理；
  - 跨进程同键互斥/原子创建：同一 key 并发冷构建只允许一个生产者，其余成功复用或安全重试；锁超时/崩溃恢复不留下永久锁；原子 rename 不覆盖有效条目为半成品；
  - `npl cache clean` 统一清理新缓存目录（含 `--build`/`--all` 与项目级/`NPL_HOME` 缓存）；保持现有 symlink/越界保护；清理不删除 SDK/用户输出/正在使用中的必要文件（与 G1-4 recipe 配合）；
  - 不原地写入私有缓存条目；缓存目录内文件权限/内容校验；损坏注入恢复。
- **独立验收**（新增 `tests/unit/grace-cache-robustness.scm` + shell 压测脚本）：
  - `corrupt-every-artifact`：对 scan/module/entry/link 条目分别删除清单、截断对象/接口、改一个字节、写入非法 datum、改权限为不可读（可恢复模拟）→ 一律按 miss 重建或清晰错误，不复用坏产物；
  - `partial-and-crash`：预置 `.stage-*`/半写目标/缺失输出；下次命令清理/忽略并使用新 stage；构建中途由测试终止子进程后再次运行不崩溃且得到正确输出；
  - `concurrent-cold-same-key`：8 个进程同时构建同一项目/同一键，全部退出 0、最终缓存可验证、包装脚本记录每键编译/链接各 1 次（主指标：无重复生产/无污染）；报告总 wall time 与单次冷构建比值（参考数据，不作额外硬门槛）；
  - `clean-new-namespaces`：`npl cache clean`/`--build`/`--all` 从自定义 `NPL_HOME` 清理所有新命名空间；不删除 `$HOME` 下其它文件；symlink 逃逸拒绝；`--orgasm` 语义保持；
  - `user-output-edit-and-private-cache`：编辑用户输出后重新构建命中并恢复正确输出，缓存 artifact 内容/摘要不变；不原地写入缓存（inode/mtime 检查）；
  - **[验收] 主指标/开销**：损坏/并发/TOCTOU 注入后绝不产生错误复用（0 次坏命中）；同键 8 进程只发生 1 次生产；热路径清单校验使 50 模块热构建回退 ≤2%；报告并发/注入场景额外开销与绝对耗时。
- **证据**：损坏注入矩阵、并发进程日志/计数、清理目录前后快照。

### G1-7 原生/SDK 产物缓存键与部署布局验证

- **依赖/入口**：G1-2/G1-4；`apps/npl/native.scm`、`apps/npl/commands.scm`、`lib/npl/compiler/driver/{shared,link,module}.scm`、`tools/nplup`（若 SDK 安装/构建路径涉及产物缓存）。
- **交付**：
  - 复用 SDK 已提供的静态 archive 与共享 runtime，不重复构建；保持现有显式 `--native=static|shared` 链接模式；`ensure-native-package!` 的配置/构建缓存键覆盖源/头文件/CMake 配置/生成文件/工具链/链接模式/平台/编译器身份（内容敏感，不只路径/版本字符串），修改输入正确重建或失效；未变时跳过 `cmake` 配置与构建；
  - SDK 层（若 `nplup`/安装路径会生成或缓存 runtime、头文件、生成配置）缓存键覆盖完整头文件、生成文件、编译配置与工具链；原子发布，损坏检测；
  - 发布产物继续验证部署依赖与布局：static 与 shared 分别测试输出目录/相对依赖位置；Windows 共享 DLL/runtime 暂存；Unix rpath/加载路径在移出构建目录、清理私有缓存后仍可运行；不得把私有缓存路径作为运行时依赖。
- **独立验收**（新增 `tests/unit/grace-native-cache.scm`；必要时 C/脚本包装 `cmake`/`ninja`）：
  - `native-warm-zero-build`：含 CMake native package 的项目二次 `npl run` 不调用 `cmake`/`ninja`（PATH 包装计数=0），仍正确链接运行；
  - `native-key-coverage`：逐项改 package 源/头文件/CMakeLists/生成配置、切换 static/shared、改 cc 包装内容/版本、SDK 头文件 → 正确重建或失效，输出行为/部署内容正确；改无关文件不误重建；
  - `sdk-archive-reuse`：已有 SDK 静态 archive/shared runtime 不重建（mtime/计数不变）；损坏/替换后的 SDK 产物若被检测到则重建，不假命中；
  - `deploy-layout-static-shared`：构建后在干净工作目录/新 `NPL_HOME` 运行；shared 模式下检查并实际启动产物能解析 runtime/native 共享库，拷贝/布局符合 `driver-stage-runtime-files!` 与 rpath 规则；删除私有缓存后新进程仍能运行（依赖不指向缓存）；模拟缺失库时保留清晰加载错误，不静默成功；
  - **[验收] 主指标/性能目标**：热路径命令调用 0 次 cmake/ninja（消除型主指标）；报告静态/共享两种模式启动 p50/p95 与子进程计数，并给出相对基线的加速倍率（不作为统一倍率门槛）。
- **证据**：native/SDK 缓存键字段表、cmake/ninja 包装日志、部署目录树与运行输出。

### G1-8 可选快速链接器（mold/lld）探测、指纹与回退

- **依赖/入口**：G1-4；`lib/npl/compiler/driver/{driver,link,shared}.scm`、`apps/npl/commands.scm`、配置/环境解析。
- **交付**：
  - 显式配置优先（用户显式 `NPL_CC`/链接器配置不被覆盖）；仅当配置开启或探测策略允许时验证**有效 CC** 与目标是否支持所选快速链接器（实际链接探测或受支持能力验证，失败即回退普通路径）；
  - 实际选择（cc/linker 路径、版本/内容、探测结果、参数）纳入链接缓存指纹；选项变更/替换包装器必须失效；
  - 不支持平台/缺失工具时保持现有行为与诊断（不伪装成功）；默认行为在实测决定前不变。
- **独立验收**（新增 `tests/unit/grace-fast-linker.scm`；需要实际 mold/lld 的用例在支持环境执行，否则显式报告 SKIP 原因并仍测回退路径）：
  - `explicit-config-precedence`：显式 `NPL_CC`/链接器配置始终优先，未被自动探测改写；选择的实际命令出现在 trace/链接缓存键中；
  - `probe-target-support-and-fallback`：伪造不支持/失败的包装器（探测返回非零）→ 回退默认链接器，构建成功且 trace 记录回退原因；只有探测成功且能产出可运行二进制才启用快速链接器；
  - `fingerprint-included`：替换包装器/链接器二进制内容或改选项 → 链接缓存 miss 并重链；同一选择命中不重链；
  - **[验收] 主指标/实验数据（研究/可选）**：显式开启路径的探测/回退/指纹正确性为主指标；在已安装并验证支持的环境（Linux x86_64 优先装 mold/lld）报告大链接负载（500 模块/多对象）链接阶段相对默认链接器的实测耗时/倍率（[Telemetry] 目标 ≥2×，仅作数据与 go/no-go）；默认路径无探测/零回退且相对基线不回归 >2%。本卡与 THP 不共用默认启用门槛：未证实收益则保持显式 opt-in/默认不变即可验收，不伪造加速。
- **证据**：探测/回退日志、链接缓存键、支持环境性能对比 JSON 与 go/no-go 记录。

### G1-9 持久构建进程原型（可选，按测量决定默认）

- **依赖/入口**：G1-1..G1-4；`apps/npl/commands.scm`、`lib/npl/compiler/driver/*`；新增受控构建服务模块（NPL 优先，C 仅进程/IPC 边界）。
- **交付**：
  - 原型通过显式开关启用（如 `NPL_BUILD_DAEMON=1`）复用常驻编译/扫描工作进程，减少重复进程启动与初始化；默认路径不变；
  - 明确协议版本/工具链指纹/选项隔离，跨项目请求无状态泄漏；客户端断开/服务崩溃/版本不匹配自动安全回退到普通路径；
  - 提供空闲超时/退出清理，不遗留孤儿进程；与缓存条目校验/原子发布协同；输出与普通路径逐字节或行为一致。
- **独立验收**（新增 `tests/unit/grace-build-daemon.scm`）：
  - `daemon-reuse-and-isolation`：连续构建不同项目/选项/错误源，输出与普通路径一致；无跨项目缓存/错误状态污染；trace 显示服务复用；错误请求不杀死服务或客户端正确重试；
  - `crash-mismatch-fallback`：杀掉/崩溃服务、伪造错误协议版本、关闭 IPC → 客户端回退普通构建成功，无挂起/僵尸进程；
  - `cleanup-idle`：空闲超时/显式停止后进程退出，无孤儿；清理缓存不破坏运行中的构建；
  - **[验收] 主指标/实验数据（研究/可选）**：启用后的复用/回退正确性、无跨项目污染与清理为主指标；报告 50/500 模块热/单改场景相对仅缓存路径的 p50/p95/倍率及冷启动/首次 daemon 成本（[Telemetry] 目标观察是否 ≥2×）；未达决定性收益则保持开关默认关闭并给出 no-go 数据，报告即满足验收。
- **证据**：复用/回退计数、跨项目隔离测试输出、相对仅缓存路径的 p50/p95 与 no-go/默认决策。

### G1-10 `npl test --affected` 模块级选择与原因解释（分阶段 PR）

- **依赖/入口**：G1-1、G1-2、G0-8；`apps/npl/test.scm`、`apps/npl/cache.scm`、`apps/npl/commands.scm`、共享前端/依赖扫描（复用而非第二套解析）。
- **分阶段合入（控制单 PR 体积）**：
  - **PR-1（核心选择，M 规模）**：`--changed`/Git `--base`/默认 HEAD 变更集、模块反向依赖/原因链、未知输入扩大、`dynamic-input` 候选基本扫描、Git ignored 空 diff 反例与默认入口保守选中、基础运行时读取反例；复用 G0-8 Git store/fixture 工具。
  - **PR-2（完整边界与回查，L 规模）**：项目显式非输入声明配置及未声明对照、删除/改名/公共初始化/多变更/失败组合、全量回查与性能/覆盖边界报告；PR-1 可先合入但任务状态保持“核心已合入，完整契约未完成”，整卡完成需 PR-2。
  - 测试分层：选择逻辑/小型夹具进 `tests/unit/grace-test-affected.scm`；Git/子进程/并发/注入/回查进 `tests/grace/smoke` 与 `tests/grace/stress`。
- **交付**：
  - CLI 选项 `--affected`；变更集来源必须显式可测：提议 `--changed PATH`（可重复）与 Git 默认 `--base REV`（默认 `HEAD`，含工作区未提交与未跟踪文件）；非 Git 且无 `--changed` 时给出明确错误（不静默全量/空集）；未知/无法解析输入保守扩大；
  - 复用扫描/反向依赖图得到测试←模块（含传递 import、inline 库、include）反向闭包；为每个选中测试输出稳定原因链（例如 `selected <test> <- <module> <- <changed-file>`）；
  - 保守规则：测试文件自身改动必选；包清单/锁/依赖/构建配置/搜索路径变化、文件删除、改名、公共顶层初始化改动、未匹配/未知输入、图解析失败 → 扩大到全部测试（或明确更大的安全集合）；
  - **未知动态读取的测试进入保守候选**：静态扫描测试/其依赖源中的运行时输入操作（`read-file`/port 读文件/`load`/`eval`/动态 import 等）；若不能证明读取的具体路径及内容已进入依赖图，则把该测试标为 `dynamic-input` 保守候选，在**任何无法证明变化覆盖其输入的 `--affected` 运行中都选中它**并输出原因（若能静态解析字面路径可作为附加边，但未解析/动态形式一律保守）。这覆盖“测试 B 不 import 某已知源码文件、只在运行时有路径地读该文件”的图外边；
  - **空变更集必须区分“确实没有改动”与“Git 没看到改动（被 ignore/未跟踪等）”**：默认 Git 入口返回空 diff 不等于确认测试输入未变化（被 `.gitignore` 忽略的生成文件/运行时输入变化时 `git diff` 仍为空）。只有能确认变更集覆盖测试输入（例如纳入并检查 ignored/untracked 输入、或对照显式输入清单/内容快照确认无变化）时才可把空集视为“无变化”并跳过 `dynamic-input` 保守候选；**否则即使 Git 输出空集，也必须运行/选中动态读取候选或按未知输入扩大**。默认实现应检测被忽略/未跟踪的运行时输入变化（或保守运行动态候选）而不是以空 diff 直接零选中退出；
  - **零选中的显式安全契约**：仅当能确认无输入变化（上述覆盖校验通过），或所有改动路径都命中**项目显式声明的非输入清单/规则**（版本化配置/清单中的 ignore 声明；可由 CLI 指定但必须记录为项目声明）且项目不存在未被覆盖的 `dynamic-input` 保守候选时才允许 0 选中并退出 0（输出固定提示、不启动测试进程）。**不得按目录名自行假定非输入**（`.git`、`build`、`cache` 等目录里文件仍可能被测试运行时读取；未在项目声明中的任何路径不自动忽略）。**任何项目内未在静态输入图中证明为已知源/接口/include 的文件（数据、fixture、配置、未跟踪新文件、未知扩展名等）一律视为未知输入并扩大为全部测试**；测试运行时读取的输入不在静态图中同样落入未知输入/保守候选规则；未声明 ignore 时任何非空改动至少不能零选中；
  - 全选中与正常运行结果一致；支持现有 `-j`/backend/coverage 组合（不支持组合明确报错）；提供改动集/选中数/预计跳过执行量统计。
- **独立验收**（新增 `tests/unit/grace-test-affected.scm`，临时项目 50 模块/20 测试，Git 与非 Git 两种）：
  - `leaf-change-selects-only-reverse-deps`：改叶子模块 → 只选反向依赖它的测试，原因链完整；未受影响测试不启动（包装脚本记录测试进程数）；
  - `test-change-self`、`multiple-changes-union`：改测试自身只选自己；多文件改动取并集并去重；
  - `conservative-expansions`：删除/改名模块、改 `package.meta`/lock/依赖、改公共初始化、未知新文件、项目内数据/配置/fixture、损坏/不可解析依赖 → 选中全集；原因输出说明 `conservative: <reason>`；
  - `git-default-and-explicit-changed`：在临时 git 仓库分别测试默认 `HEAD` 改动（已修改+未跟踪）、`--base`、`--changed`；非 Git 无 `--changed` 明确非零错误不执行测试；
  - `zero-selected-declared-non-input-only`：无动态读取候选的临时项目，仅改**项目显式声明的非输入**路径 → 0 测试、退出 0、输出固定提示、不启动测试进程；改同一项目内未声明的 `.git/` 或 `build/`/缓存/数据/未知文件 → 不得零选中（必须扩大全集/保守候选），证明仅目录名不构成忽略依据；
  - `git-ignored-runtime-input-empty-diff`：临时 Git 项目 `.gitignore` 忽略如 `gen/runtime.txt`（或生成目录内文件）；提交初始状态后，测试在运行时 `read-file` 该被忽略文件并断言其内容；仅修改该被忽略文件（断言 `git diff HEAD`/默认状态 diff 为空/不显示该文件），运行默认 `npl test --affected`（走 Git 默认入口，无 `--changed`）：断言 **不得**因空 diff 零选中而跳过，动态读取测试/候选必须被选中并执行，注入的失败被捕获；若实现用输入覆盖校验/检测 ignored 文件，也必须给出选中原因；
  - `dynamic-read-candidate-known-source`：测试 A `import` `lib/b.sld`；测试 B **不 import** 它，只在运行时通过 `read-file`/port 读取同一个 `lib/b.sld` 并断言其内容（另加 `load` 变体）；修改 `lib/b.sld` 后断言选中 A（反向依赖）**并**选中 B（`dynamic-input` 保守候选，即使 `lib/b.sld` 已是静态图中的已知源码），注入 B 失败时能被捕获；若 B 是动态路径/变量拼路径也必须进入候选；
  - `runtime-read-input-counterexample`：项目测试用运行时 `read-file` 读取一个未被任何模块 import 的数据文件（另加 `load`/`eval` 读取变体）并断言其内容；修改该数据文件后断言 `--affected` **不得**零选中，选中全部测试/该测试，运行能捕获注入的失败；证明静态 import 图缺失的边不会导致漏选；
  - `full-run-backcheck`：CI/测试脚本在合成项目中注入一处只被 1 个测试触发的失败（通过修改源），断言受影响运行失败集合与全量运行失败集合一致（漏选即失败）；
  - **[验收] 主指标/性能目标**：选择正确性/动态读取保守候选/空集 Git 覆盖校验/显式非输入边界/原因可核对为主指标；报告 20 测试/50 模块中改 1 个叶子只跑 1 个测试的选中数、端到端 wall time/全量对比（[Telemetry] 参考目标 ≥5×，不作为硬倍率门槛）；全选中场景额外开销 ≤10%；报告选中数/跳过执行量/原因链样例。
- **证据**：选择原因输出样例、项目显式非输入声明清单与未声明对照、Git ignored 空 diff 反例、dynamic-read 已知源码/数据反例测试输出、命中测试进程计数、全量回查对比、耗时 JSON。

### G1-11 `npl test --affected` 函数级探索与全量回查（后续/研究）

- **依赖/入口**：G1-10；`apps/npl/test.scm`、`lib/npl/compiler/mir/*`/IPO 摘要、现有 coverage/profile 数据；新增实验选项（如 `--affected-functions`），默认不启用。
- **交付**：
  - 在模块级基础上利用静态调用图（可复用 IPO/直接调用分析或编译输出）与必要时的覆盖数据，将变更定位到函数级并选择真正调用受影响函数的测试；
  - 对高阶调用/`apply`、`eval`、动态 `load`、反射/FFI 回调、未知依赖、未知运行时文件读取、无法建立调用图或覆盖缺失的情况保持保守（退回模块级/全集或 `dynamic-input` 保守候选），并输出原因；
  - 提供全量回查流程/CI 任务，比较 affected 与全量运行失败集合，记录节省测试数与执行时间；未达收益时保持实验开关关闭并公开数据。
- **独立验收**（新增 `tests/unit/grace-test-affected-fn.scm`）：
  - `function-edit-narrows-tests`：同一模块内两个互不调用的函数各被不同测试覆盖/静态可达；只改一个函数时选择测试数少于模块级（[Telemetry] 参考目标 ≥2× 减少），失败回查在该固定语料上 0 漏选；
  - `higher-order-eval-load-conservative`：函数通过 `apply`/作为参数传递/回调/`eval`/`load`/未知动态加载间接调用时，保守选中所有可能调用者对应测试（构造 fixture 断言不会漏掉间接依赖测试）；
  - `coverage-or-callgraph-missing-fallback`：无覆盖/图缺失/解析失败 → 退回模块级或全集并输出原因；
  - `full-run-backcheck-report`：脚本/CI 生成 affected 与 full 的失败集合比较，跑固定语料后的报告必须分别写明：(a) 固定语料漏选数（必须 0）；(b) **分析覆盖边界**——静态调用图覆盖的函数/调用点比例、覆盖缺失/高阶/动态/未知输入的保守回退数量与清单、未纳入精确选择的范围；(c) 节省执行量；故意破坏图（测试桩）时能被回查捕获。回查 0 漏选只证明该固定语料，不得外推为全局零漏选；
  - **[验收] 主指标/实验数据（研究/可选）**：固定语料零漏选 + 覆盖边界报告 + 显式保守回退为主指标；在代表性 50 模块项目单函数改动选定测试执行量相对模块级报告绝对/倍率（[Telemetry] 参考目标 ≥2×）与图构建/回查成本；未达收益或覆盖边界不可接受则保持默认关闭并记录 go/no-go。
- **证据**：函数级选择/保守分支测试输出、固定语料回查 + 覆盖边界报告、go/no-go 与默认决策。

---

## 4. Track 2：MIR 关系分析与检查消除（G2）

> 入口：`lib/npl/compiler/mir/{types,contify,lower,print}.scm`、`lib/npl/compiler/backend/{inline,inline-fast,inline-extra,numeric,expression}.scm`、`lib/scheme/internal/orgasm.scm`、`lib/npl/compiler/driver/driver.scm`。语法/运行时语义以 `npli`（ORGASM）与编译前实现为双重 oracle；任何“消除检查”的测试都必须同时有反例和异常/副作用一致断言。

### G2-1 DBM 差分约束域、分支事实、合流/回边/收敛与失效

- **依赖/入口**：G0-5；`lib/npl/compiler/mir/types.scm`（在现有 `tenv`/`penv`/`renv`/VRP 接口上扩展或替换内部表示，不改变 MIR 可观察语义）。
- **交付**：
  - 整数差分约束域 `x - y ≤ c`，支持常量/区间边界、等式真边双向约束、非等式仅在已有区间/差分事实允许时细化；只从已知精确整数/语义明确操作引入事实（含符号、常量与可证明的 fixnum 结果）；
  - 长度事实绑定到**已证明相同的容器值**（同一容器值/别名绑定），不把相等长度的不同容器混同；支持字节向量/向量类型与可变性；
  - 定义并实现：分支合并（交集/保守取弱）、循环回边固定点/收敛、资源上限（仅降低精度，达到上限回落为未知并保留检查）、别名/未知调用/可变绑定（`set!`、可捕获续延、未知副作用调用）/容器变量重绑定等事实失效规则；
  - 本卡不公开新 CLI 开关；仅内部可关闭分析用于单测。公开的 `--no-dbm` 关闭开关随第一个降级任务 G2-2 交付；完整报告/跨后端 parity 留给 G2-5。
- **独立验收**（新增 `tests/unit/grace-mir-dbm.scm`；夹具源码放 `tests/compiler-checks/grace-mir/`，测试脚本用 `--emit=mir` 断言 checked/unsafe 原语与运行结果）：
  - `domain-branch-equalities`：`x = y`、`x = y + c`、先比较相等再进入 then/else、区间边界 x>=-1 等产生预期证明；`x - y ≤ c` 链式关系能推出目标边界；
  - `loop-closure-and-convergence`：`i=0; while i<len(v): ... i=i+1`、递减循环、嵌套循环回边；证明在回边合并后仍成立，固定点终止；不可证明的循环（可能负增长/溢出）不外推；
  - `length-alias-safety`：`w = v`、`(vector-length v)` 绑定、相同容器多别名允许用长度证明；两个不同向量即使运行时可能同长、静态未证明相同，不得借用彼此长度（负例）；
  - `invalidation-rules`：在证明后 `set!` 变量、未知调用、捕获/调用 continuation、重新赋值容器、可变绑定遮蔽、未知函数返回值使用等场景，相应事实失效并保留原检查；不得因失效规则漏判；
  - `resource-cap-safe`：用可配置上限/人为缩小上限使分析截断，触发上限时 MIR 保留检查、函数运行结果/异常与无上限/关闭分析一致，且原因可观察（内部诊断；完整报告在 G2-5）；
  - `baseline-keeps-target-check`：每个声称属于 DBM 能力的正例先在冻结基线/关闭分析时确认**旧 VRP 仍保留目标检查**，新分析才消除（不得把旧 VRP 已完成示例当 DBM 证据）；负例在所有配置都保持检查，且结果/错误/副作用顺序与基线一致；
  - **分析成本/精度**：对固定 bounds-light 程序编译时间相对基线回退 ≤5%，bounds-heavy 程序 ≤20%；记录 pass 耗时与证明事实数；精度目标由上述正例在所有新能力夹具中确实产生 `%unsafe-*`/证明且负例无 `%unsafe-*` 证明。
- **证据**：DBM 转移/失效规则文档、正反例 MIR 摘录/旧 VRP 保留检查证明、循环/上限测试输出、pass 耗时。

### G2-2 向量/字节向量读取检查消除

- **依赖/入口**：G2-1；`mir/types.scm`、`backend/inline-fast.scm`、`backend/expression.scm`、`backend/inline.scm`、`mir/to-core.scm`。
- **交付**：
  - 为 `vector-ref`、`bytevector-u8-ref`（及等价栈/内部路径）在已证明精确 fixnum 索引、非负、索引小于已证明同容器长度、容器类型/别名成立时，降级到零检查 `%unsafe-vector-ref` / `%unsafe-bytevector-u8-ref`；
  - 保持类型检查、可变性与越界异常语义；对无法证明的情况保留原检查；对 inline 后端与 ORGASM 的 `%unsafe-*` 语义双端一致；
  - **交付公开 `--no-dbm` 关闭开关**（首个降级交付；`nplc` CLI 可用；项目构建路径 `npl build` 必须至少与本开关解析一致：要么同步透传到编译器生效，要么明确报 unknown/unsupported 选项——**不得 `nplc --no-dbm` 可用而 `npl build --no-dbm` 静默忽略**；完整所有 `npl` 子命令透传/文档/报告由 G2-5 补齐）；关闭后回到旧 VRP/保守检查路径；记录每条检查消除/保留原因（完整报告在 G2-5）。
- **独立验收**（新增 `tests/unit/grace-mir-bounds-read.scm`；夹具 `tests/compiler-checks/grace-mir/read-positive-*.scm`、`read-negative-*.scm`）：
  - `positive-baseline-keeps-target-check`：每个正例先用 `--no-dbm`/冻结基线确认旧 VRP 仍保留目标 checked 读取（选旧 VRP 不能证明的夹具），新 DBM 才消除；避免把现有优化当成本卡成果；
  - `positive-lowered-in-mir`：循环/分支内已证明的向量读取在 `--emit=mir` 中为 `%unsafe-vector-ref` 且对应函数中无 checked `vector-ref`；字节向量同理为 `%unsafe-bytevector-u8-ref`；SSA/汇编中不再出现该访问的越界分支/检查（用 `--emit=ssa` 对比/检查计数）；
  - `dynamic-check-count-zero`：G0-5 动态计数显示目标任务越界检查执行次数从循环迭代数降为 0；结果与 `npli`/`--no-dbm` 编译产物相同；
  - `no-dbm-basic`：`nplc --no-dbm` 解析/非法值报错/帮助可发现；正例在 `--no-dbm` 下保留 checked 检查、默认消除；两种产物行为一致；
  - `no-dbm-consistent-cli-parsing`：`npl build --no-dbm` 至少满足二者之一并测试：已透传则编译产物/行为与 `nplc --no-dbm` 等价，或尚未实现透传时明确返回 `unknown option` 非零错误（stderr 含 `--no-dbm`）且不静默成功；覆盖 `npl run`/`npl build --lib` 等已存在项目编译入口的同类解析一致性；不得出现接受参数但未传给编译器/静默忽略；
  - `negative-negative-index-empty-unknown`：负字面量/可能为负的索引、空容器（长度可能 0）、未知来源向量/字节向量、未知索引类型、非 fixnum 索引仍保持检查；传入越界/负索引/错误类型时抛出与基线相同的异常且不越界读取；
  - `aliases-and-branches`：`i<len` 的 then 分支、`i<=len-1`、`0<=i<len` 组合、容器别名 `w=v` 可证明；`else` 分支不误证明；合流后未知索引保留检查；
  - `call-mutation-invalidation`：证明后发生未知调用/续延/可变容器绑定改动则后续访问恢复检查；已证明只读/长度固定的事实不被错误丢弃或保留过度；
  - **副作用/异常顺序**：在错误索引与异常路径上，前置表达式/写操作/错误对象类型与消息与基线一致；不得提前或延后求值；
  - **[验收] 主指标/性能目标**：目标动态检查执行数 N→0 是本卡主指标；报告 check 主导读取热循环（如 1000 万次已证明读取）原生执行时间相对基线的 p50/p95/倍率（[Telemetry] 目标 ≥2×，仅作数据）；G2-8 用固定基准组验收 −60%/−15% 的总体目标。
- **证据**：正例 MIR/SSA 片段与旧 VRP 保留检查基线、动态检查计数、`--no-dbm` 对照、负例异常对照、微基准 p50/p95。

### G2-3 向量/字节向量写入、字节域与写屏障

- **依赖/入口**：G2-2；`mir/types.scm`、`backend/inline-fast.scm`（`%unsafe-vector-set!` 与 nobarrier 变体）、`inline.scm`/`expression.scm`、GC 写屏障路径。
- **交付**：
  - 为 `vector-set!`、`bytevector-u8-set!` 证明索引/长度/容器类型及**可变性**（仅已验证可变的新建/可变参数容器；字面量/不可变容器不降级），字节向量值必须证明在 u8 值域（0..255，来自字面量/`bytevector-u8-ref`/已证明字节值等）；
  - 复用正确写屏障：降级后的向量写仍保留 GC 写屏障，禁止在未证明安全时选用 `%unsafe-vector-set-nobarrier!`；定义并测试屏障/可变性条件；
  - 保持越界/不可变/字节值越界/类型错误异常，以及参数求值顺序/副作用。
- **独立验收**（新增 `tests/unit/grace-mir-bounds-write.scm`；夹具 `write-positive/negative-*.scm`）：
  - `positive-baseline-keeps-target-check`：正例在 `--no-dbm`（由 G2-2 交付）下仍保留目标 checked 写入，新 DBM 才消除；
  - `positive-write-lowered`：已证明可变向量/字节向量写入在 MIR 中为 `%unsafe-vector-set!` / `%unsafe-bytevector-u8-set!`，无 checked 写入；MIR 不含 `%unsafe-vector-set-nobarrier!`；
  - `negative-immutable-literal`：对字面量/不可变向量或字节向量 `set!` 必须保留检查/报错，不能降级为 unsafe；错误类型/消息与基线一致（构造运行时可修改判定，确保不会因静态类型误判）；
  - `negative-bounds-and-byte-domain`：负下标、越界、索引等于长度、未知长度/未知容器、可变绑定、合流/回边后不成立；字节值 `-1`/`256`/未知 fixnum/非 fixnum/浮点不降级；错误路径一致；
  - `write-barrier-gc-stress`：老年代向量/字节向量写入年轻对象/值，在 `NPL_GC_NURSERY_BYTES=4096`、`NPL_GC_VERIFY=100` 及强制 minor/major GC 测试中值保持、无悬挂/丢对象；覆盖循环内大量写入与容器搬迁（如适用）；测试脚本断言屏障相关符号/路径未消失；
  - `side-effects-on-error`：值表达式、索引表达式的副作用在正常与异常路径都只按原顺序发生一次；错误前的输出/修改与基线一致；
  - **[验收] 主指标/性能目标**：目标动态检查执行数 N→0 与写屏障/GC 正确为主指标；报告已证明写入热循环（例如 1000 万次 `vector-set!`/字节写）原生时间相对基线 p50/p95/倍率（[Telemetry] 目标 ≥2×，仅作数据）；GC 测试无退化。
- **证据**：正例 MIR 与 `--no-dbm` 基线、不可变/域负例输出、GC 压力运行记录、微基准。

### G2-4 算术证明义务：fixnum 结果范围、除数非零与 min÷-1 慢路径

- **依赖/入口**：G2-2（使用其交付的 `--no-dbm` 与首个降级框架；算术域分析来自 G2-1）；`mir/types.scm`、`backend/{numeric,inline-extra,expression}.scm`、MIR 原语/后端降级路径（如新增 `%fx*`/无检查算术原语，须同时实现 QBE 与 ORGASM 语义）。
- **交付**：
  - 将算术优化拆成独立证明义务并记录：
    1. 操作数均为非负/精确 fixnum，且结果范围证明落在 fixnum 区间 `[MIR-FIXNUM-MIN, MIR-FIXNUM-MAX]` → 省略 fixnum 标签/溢出慢路径；
    2. `quotient`/`remainder` 除数已证明非零（及非负数域等适用条件）→ 省略除零检查；
    3. `MIR-FIXNUM-MIN / -1`（或其他可能溢出/不是 fixnum 结果的除法）已证明不发生时才能走快路径；否则保留慢路径/通用路径并保持精确 bignum/异常结果；
  - 结果必须是精确数值语义；不证明就不降级（保守）。不得把非 fixnum/未知类型/可能溢出的表达式当 fixnum。
- **独立验收**（新增 `tests/unit/grace-mir-arith.scm`、`tests/property/grace-arith-bounds.scm`；夹具 `arith-*.scm`）：
  - `positive-baseline-keeps-target-check`：涉及 DBM 新能力的每个正例在 `--no-dbm`（G2-2 交付）下仍保留目标溢出/标签/除零检查，新 DBM 才消除；
  - `fixnum-range-proof`：有界循环累加/乘法（如 `i` 在 0..1000，`acc` 上界证明，且旧 VRP 不能证明）消除溢出/标签检查，MIR/SSA 断言目标慢路径分支消失；结果与 `npli`/`--no-dbm` 相同；
  - `divisor-nonzero-proof`：循环变量/常量 `3`/经分支 `if (not (= d 0))` 证明非零时去掉除零检查；`d` 可能为 0 时保留检查且抛与基线相同异常；检查负数/余数符号语义；
  - `min-div-minus-one-slow-path`：对 `MIR-FIXNUM-MIN`、`-1`、`MIR-FIXNUM-MAX` 边界组合，即使除数非零也不能走错误快路径；结果与基线精确相等（含 bignum/异常）；
  - `overflow-boundaries`：`MIR-FIXNUM-MAX + 1`、`MIR-FIXNUM-MIN - 1`、乘法溢出、bignum/有理数/浮点输入 → 精确结果/类型/错误与基线一致；属性测试随机生成表达式+边界值与 `npli` 比对，seed 可复现；
  - `proof-scope-invalidation`：分支合流、回边、`set!`、未知调用后不保留过期范围证明；不会把未知调用结果当固定范围；
  - **[验收] 主指标/性能目标**：三类目标检查消除/保留正确性为主指标；报告检查主导算术循环（每迭代多个已证明加法/比较/除法）原生时间 p50/p95/倍率（[Telemetry] 目标 ≥2×，仅作数据）、检查消除数、编译时间和代码体积变化。
- **证据**：`--no-dbm` 保留检查基线、三类义务的证明/失败报告、边界表、bignum/异常对照、微基准。

### G2-5 完整 `--no-dbm` 透传/文档、原因/计数报告与 ORGASM/QBE parity

- **依赖/入口**：G2-2..G2-4；`lib/npl/compiler/driver/driver.scm`、`apps/npl/commands.scm`（若需全局传递）、`lib/npl/compiler/mir/print.scm`/优化入口、`lib/scheme/internal/orgasm.scm`、`lib/npl/compiler/backend/*`。
- **交付**：
  - `--no-dbm` 关闭开关已随首个降级任务 G2-2 交付；本卡补全所有项目编译路径透传（`npl` 全局/`build/run/test/repl` 等适用路径）、帮助/文档、组合选项与非法参数处理；关闭时禁用 DBM 新证明/降级并回到旧 VRP 行为；其他不相关优化不退化；
  - `--mir-report PATH` / `NPL_MIR_REPORT`：机器可读报告（JSONL/JSON），按函数/位置记录每 pass 耗时、尝试检查、消除/保留、稳定原因码（如 `nonneg-unknown`、`len-unknown`、`alias-unknown`、`join-mismatch`、`mutable-binding`、`call-invalidate`、`not-exact-int`、`div-zero-unknown`、`min-div-minus-one`、`analysis-cap`、`type-unknown`）；报告开关关闭零开销、内容确定性排序；
  - ORGASM/QBE parity：新降级原语在 ORGASM 共享 MIR 与 QBE 后端语义一致（含异常/副作用/边界），必要时更新 `lib/scheme/internal/orgasm.scm`/共享语义边界而不是复制实现；
  - 动态检查计数与报告集成（G0-5）。
- **独立验收**（新增 `tests/unit/grace-mir-config.scm`、`tests/fixtures/grace-mir-parity/`）：
  - `no-dbm-effect-and-scope`：同一正例 `nplc` 默认 MIR 含 unsafe，加 `--no-dbm` 恢复 checked（与旧基线一致）；负例两者都不 unsafe；`npl build/run` 透传开关且行为一致；未知/重复选项错误稳定；`--no-dbm` 不改变语法/运行时语义；
  - `report-reasons`：对构造的正/负例断言报告中每个保留检查的原因码正确（覆盖上列至少主要类别），pass 耗时字段存在且非负/单调，JSON schema 稳定；关闭报告时文件不生成、stderr 不多输出；
  - `three-way-observable-parity`：固定矩阵（正例/负例/越界/除零/min÷-1/可变/异常/写屏障/副作用）在 (a) `nplc` 默认 AOT、(b) `nplc --no-dbm` AOT、(c) `npli`/ORGASM 上运行，stdout/stderr/退出码/副作用顺序完全一致；对正例验证 MIR 确实消除检查，对负例验证保留检查且异常一致；
  - `backend-primitive-parity`：直接/间接生成的 unsafe 原语、标量/域检查在 QBE 与 ORGASM 输出逐项一致（含字节值 raw 行为、写屏障触发）；属性/夹具在 `NPL_GC_NURSERY_BYTES=4096`、`NPL_GC_VERIFY=100` 下通过；
  - **[验收] 开销**：`--no-dbm` 与默认无报告运行时相对基线执行差异在噪声内（报告）；报告生成仅编译期且关闭时 <1% 编译开销；不引入运行时开销。
- **证据**：报告样例、三端差分测试输出、`--no-dbm` MIR 对比、pass 耗时。

### G2-6 完整 DBM / 稀疏表示 / 按需分析策略对比实验

- **依赖/入口**：G2-5；`mir/types.scm` 的域/求解实现与 CLI/实验开关（如 `NPL_DBM_STRATEGY=full|sparse|demand` 或 `--dbm-strategy`）。
- **交付**：
  - 实现/原型化三种策略（完整 DBM、稀疏表示、围绕检查点的按需分析），共享同一事实语义、失效规则和降级接口；非法策略值报错；
  - 在固定热循环/大函数语料上记录每个 Pass 耗时、内存/事实数量、无证明原因分布、动态检查数、编译时间与代码体积；
  - 默认策略由可重复数据决定；在证据不足前保持现有默认并在报告写明。
- **独立验收**（新增 `tests/unit/grace-mir-strategy.scm` + 实验脚本 `tools/bench_grace.py mir --strategy`）：
  - `strategy-equivalence`：三种策略在正/负夹具语料上可观察结果、异常、消除检查集合（或至少默认与 full 在正例上消除集合一致且负例不增加 unsafe）一致；非法参数稳定报错；`--no-dbm` 与策略组合行为明确；
  - `pass-telemetry`：报告每策略 pass 耗时/原因/动态检查与资源使用；固定 seed 结果可重跑；
  - **[验收] 主指标/实验数据（研究/可选）**：三策略同语义与可复现对比数据为主指标；若切换默认策略，需在 bounds-heavy 大函数/大 DBM 语料上报告分析耗时相对 full 的绝对/倍率（[Telemetry] 目标观察 ≥2×）且固定语料证明精度不弱化；若没有策略达到目标且不损失精度，保持默认 full 并提交 no-go 数据即可验收；报告各热循环的绝对耗时与内存。
- **证据**：三策略对比 JSON/表格、原因分布、默认决策记录。

### G2-7 EMI 差分 fuzzer 扩展至 ≥100,000 用例

- **依赖/入口**：G2-5；`tools/check-emi-diff.scm`（沿用其生成/比较框架，不另起一套）。
- **交付**：
  - 生成器覆盖向量/字节向量边界读写下标（0、len-1、len、负数、未知）、循环/分支、算术边界（fixnum 溢出、除零、min/-1）、可变绑定、高阶/未知调用失效、异常路径与副作用顺序；EMI 变换保持语义等价（死分支、冗余绑定、分支反转等扩展）；
  - CLI 支持 `--cases N`、`--shard K/N`（确定性划分、不相交覆盖）、`--seed S`、`--report PATH`、并行/批量编译打包独立用例（同一程序可容纳多个独立用例但输出带稳定用例标记且异常隔离，不能改变语义）；失败保存可复现输入/seed/命令及最小化用例；
  - 报告累计用例数、触发检查消除类型/次数、异常路径覆盖、每 shard 耗时；默认小程序烟雾测试，完整 100,000 用例按分片在 CI/夜间聚合。
- **独立验收**（新增 `tests/unit/grace-emi-fuzz.scm` / harness 自测）：
  - `shard-coverage-deterministic`：`K/N` 所有分片用例 ID 并集完整且互不重叠，同 seed/分片生成结果稳定；用例数 1000 小样本上原/EMI、`nplc` 默认/`--no-dbm`、`npli` 全部一致；
  - `mismatch-repro-saved`：通过故意注入一个返回不同输出的包装编译器/损坏用例模拟不一致，断言运行非零失败且保存完整 repro（源、seed、分片、命令、首个差异），用保存命令可稳定复现；
  - `check-elimination-and-exception-coverage`：报告确实记录触发的检查消除（正例）与异常路径（越界/除零）计数；非法/空分片/错误参数报错；
  - **[验收] 主指标/工程量**：确定性的分片覆盖/复现/检查消除与异常路径覆盖统计为主指标；报告并行分片/批量打包相对顺序逐案编译的吞吐/耗时（[Telemetry] 目标观察 ≥2×，不达标仅报告）；100,000 用例累计报告在约定 CI/夜间预算内完成并保存原始 JSON；常规 unit smoke 使用小规模（如 ≤200 用例）且时间可控。
- **证据**：分片并集约 100,000 的汇总报告、消除/异常覆盖统计、失败复现样例。

### G2-8 MIR 固定基准组与性能验收

- **依赖/入口**：G2-2..G2-7；`tools/bench_grace.py mir`、`bench/grace/mir/` 固定基准组与基线 JSON；发布报告 `docs/grace-results/mir.md`。
- **交付**：
  - 固定正例/负例/对照基准组（向量/字节向量读、写、算术循环、混合循环、越界/异常控制），记录动态边界检查数（G0-5）、原生执行时间、编译时间、代码体积（ASM/对象大小）、每用例 p50/p95 与 max 退化；
  - CI 性能阈值来自可重复基线（固定机器/工具链/选项/预热与样本数）；回归检测同时看动态检查数与时间；
  - 对固定基准组达到：动态边界检查执行数减少 ≥60%、原生执行时间总体（报告几何/加权口径，至少正例集合）下降 ≥15%、检查主导正例 ≥2×、每个用例退化报告清晰（不得隐藏回归）。
- **独立验收**：
  - 基准脚本可重跑并校验结果正确性（每个基准同时校验输出/异常）；负例动态检查/结果与基线一致；`--no-dbm` 对照数据完整；
  - CI 断言门槛通过（macOS arm64、Linux x86_64）；报告包含编译成本/代码体积/各用例退化；若某指标未达标，任务不得标记“性能达标”，报告公开剩余开销与下一步实验。
- **证据**：固定基准组 JSON/表格、动态检查数与时间前后对比、CI 阈值提交、退化清单。

---

## 5. Track 3：确定性纤程、重放与探索（G3）

> 入口：`runtime/{virtual-thread.c,virtual-thread-sched.c,virtual-thread-root.c,virtual-thread-helper.c,io-poller.c,thread-sched.c,clock.c}`、`lib/npl/thread/virtual.sld`、`lib/npl/thread.sld`、`lib/npl/time.sld`、`lib/npl/time/native/time.c`、`apps/npl/test.scm`。原则：单 carrier 隔离调度器，默认生产多 carrier 路径不改；所有等待/唤醒复用现有 waiter/join/timer 生命周期；未适配/未获准操作 **fail fast**（明确异常）而非悄悄降级到真实时间/线程。  
> 语义提案（实现前写入文档并由测试冻结）：调度器 RNG 独立于用户/测试数据随机源，**调度器不得消耗/污染用户随机源**；虚拟时间在无 ready 纤程时推进；同刻事件按 `(deadline, 事件序号)` 确定顺序；monotonic 时钟随虚拟时间前进，wall/UTC 语义在文档固定（建议固定基点 + 虚拟偏移或明确读取真实墙钟不影响调度），所有时钟读取路径在确定性上下文内均受控；正常返回/异常时取消并清理未结束子纤程、timer、waiter 与根，恢复动态参数；**无法判断任意 C/FFI 调用是否阻塞**，因此采用明确边界：只有显式声明/白名单的受控非阻塞 FFI/原语可在确定性上下文运行，未获准或可能阻塞的 FFI/真实 I/O/原生线程明确报错（受控适配器见 G3-8）。

### G3-1 确定性调度器公开 API（分阶段 PR；含最小清理契约）、单 carrier 隔离与 RNG 边界

- **依赖/入口**：G0-4、G0-8；`runtime/virtual-thread*.c`、`lib/npl/thread/virtual.sld`（以及若需要的内部 C 原语）；新增 `tests/unit/grace-det-core.scm`（纯逻辑）与 `tests/grace/smoke/grace-det-core-smoke.scm`（包装/隔离/GC）。
- **分阶段合入（控制单 PR 体积；整卡完成需两阶段）**：
  - **PR-1（核心 API，M 规模，P1 先合入）**：隔离单 carrier、start/yield/join、seed 就绪选择与 100 次同 seed 轨迹、runnable/join waiter 最小清理、FFI 白名单边界、同纤程 `call/cc` 保持合法、跨边界 continuation 安全拒绝。
  - **PR-2（边界加固，M/L 规模）**：RNG 状态 oracle/隔离测试、嵌套/例外/GC 小 nursery 压力、FFI 拒绝完整矩阵、continuation 跨边界错误/清理重复压力、吞吐报告；PR-1 可先合入但任务状态保持“核心已合入，边界加固未完成”，整卡完成需 PR-2。
- **交付（公开 API 必须同时交付最小安全清理，不留给 G3-5）**：
  - 导出 `(with-deterministic-scheduler seed thunk)`（工作位置优先 `(npl thread virtual)`；返回 `thunk` 结果，异常原样传播）；隔离的单 carrier 执行上下文，不启动生产 carrier/helper/poller/timer 线程；与生产全局调度状态互不污染；嵌套行为明确（建议内层明确报错或完全独立并测试）；
  - **最小清理契约随 API 一起交付（范围严格限定在 G3-1 已支持能力）**：thunk 正常返回、抛异常、或返回时仍存在未结束的 **runnable 子纤程 / join waiter** 时，必须按固定规则取消/等待这些纤程、移除其 waiter/registry 项、恢复动态参数/线程局部状态与 GC root 计数，再返回或重抛原异常；不得留下孤儿纤程或 join waiter/根。**虚拟 sleep/timer 的清理不在 G3-1 验收，随 G3-2 交付；mutex/condvar 等同步等待的清理随 G3-3 交付**（G3-1 不得先承诺不支持能力的清理）；
  - **continuation 跨边界安全行为从首版公开入口就生效（限定拒绝语义，不误伤合法同纤程 call/cc）**：合法在同一确定性纤程/同一调度器作用域内捕获并调用 `call/cc` 必须保持既有语义（正向测试保护，不能因安全拒绝把 PR #104 的 Direct SSA 纤程 `call/cc` 行为破坏）；只有 continuation 逃逸到调度器外、另一纤程或另一调度器上下文时才明确拒绝——首版允许的拒绝语义是抛出**可捕获错误**（错误类型/消息固定可识别）、不崩溃、不破坏 carrier/外层与生产调度器、不遗留 root/栈/registry 状态；完整支持语义/压力矩阵留给 G3-5；
  - 在隔离调度器中控制虚拟纤程创建/start/yield/join、就绪选择（seed 决定同一 random-choice 域的选择；同 seed 可重复）、基本同步原语由 G3-3 覆盖；复现现有 wait 注册/唤醒生命周期而非复制一套；
  - **RNG 边界**：调度器使用独立 RNG，返回值/调度选择不得调用、推进或改变用户 `(npl random)`/测试数据随机源；如需可复现测试数据，提供独立可播种的数据 RNG 上下文。多个纤程共享同一个用户全局随机源时，各纤程取到的序列本来就随调度顺序变化——契约只保证调度器不消费用户 RNG、同一调度下结果确定；要跨调度得到相同每纤程数据需各自独立种子。seed 类型/合法性校验（建议接受任意精确整数，固定规范编码用于 token；非法值清晰报错）；
  - **FFI 边界**：不试图检测任意 C 函数是否阻塞；定义显式受准接口（如编译期/运行时注册为非阻塞、无调度器回调逃逸的 FFI/`virtual-thread-block!`），确定性上下文中仅允许白名单/受准原语执行，未获准 FFI、真实 socket/文件阻塞、原生 `make-thread`/`thread-start!` 等抛明确可捕获错误，且不产生后台线程；有副作用/可能阻塞的 C 调用需显式拒绝并记录原因。
- **独立验收**（新增 `tests/unit/grace-det-core.scm`，CLI/运行可用 `NPL_DET_TRACE`）：
  - `same-seed-100-identical`：固定场景（多纤程 start/yield/就绪竞争/join）同一 seed 连续 100 次（进程内循环或固定工具）轨迹事件序列与 digest 完全一致；不同 seed 在存在可随机选择处产生至少两种不同顺序（证明 seed 真正参与就绪选择，而非固定 FIFO 假冒）；
  - `minimal-cleanup-contract`：thunk 正常返回/抛异常/仍留有 runnable 子纤程或等待中的 join waiter 时，断言这些纤程被取消并按契约执行 `dynamic-wind` after、join waiter/registry/GC root 计数回到进入前、异常对象原样重抛、动态参数恢复；重复/嵌套场景无泄漏；**不在此卡使用虚拟 sleep/定时器或 mutex/condvar 等待场景**（sleep/timer 清理在 G3-2 验收，同步等待清理在 G3-3 验收；G3-5 再做组合/完整矩阵/C longjmp/压力）；
  - `continuation-boundary-safe-first-version`：在同一确定性纤程内捕获并调用 `call/cc` continuation 必须正常工作（`same-fiber-callcc-preserved` 正向回归）；仅在块内捕获后在块外/另一纤程/另一调度上下文调用时，首版可明确拒绝并抛**可捕获错误**，断言不崩溃、不破坏外层/生产调度器、无残留 root/stack/registry/纤程状态；正常块后生产虚拟线程仍可用（完整支持矩阵/压力留给 G3-5）；
  - `isolation-and-nesting`：块外正常生产虚拟线程/调度不受影响；嵌套行为按文档（若禁止则明确错误且外层状态完好）；块内创建的生产行为/线程计数不泄漏；
  - `rng-boundary`：调度器操作前后用户随机源状态/下一次输出不变（通过可控种子用户随机源为 oracle 断言“不消耗”）；调度器 seed 改变不改变用户随机序列；同一用户随机源被多纤程消费时，同调度顺序下结果一致，不同调度顺序可产生不同分配结果且文档明确该边界（不错误承诺全局隔离）；独立 per-fiber 数据 RNG 可复现；
  - `ffi-allowlist-boundary`：受准/纯非阻塞 FFI（测试辅助原语）可运行且结果正确；未获准的阻塞 FFI 包装、原生线程启动、`virtual-thread-block!`、真实阻塞 I/O 在确定性上下文抛出明确错误；断言没有新 OS 线程/后台 timer/poller 被创建（运行时计数/包装检查）；错误后状态可清理；任意 C 函数是否阻塞不通过自动分析猜测；
  - `seed-validation-and-exceptions`：非法 seed/非过程 thunk 报错稳定；thunk 抛异常原样传播（异常对象/消息/清理）；小 nursery `NPL_GC_NURSERY_BYTES=4096`、`NPL_GC_VERIFY=100` 下重复运行无崩溃；
  - **[验收] 主指标/性能目标**：同 seed 100 次一致性、最小清理无泄漏、RNG 不消耗用户源、FFI 边界 fail-fast 为本卡主指标；报告 10k yield/join 在确定性单 carrier 相对生产多 carrier 的绝对耗时/倍率（[Telemetry] 目标观察 ≥2×，不达标仅报告并解释），以及无 OS 等待的计数证据。
- **证据**：同 seed/异 seed 轨迹摘要、最小清理测试输出、RNG 状态前后记录、FFI 边界测试、调度吞吐基准。

### G3-2 虚拟时钟、定时器、同刻排序与时钟语义

- **依赖/入口**：G3-1；`runtime/{clock.c,io-poller.c,virtual-thread.c,thread-sched.c}`、`lib/npl/time.sld`/`lib/npl/time/native/time.c`、`lib/npl/thread.sld`。
- **交付**：
  - 确定性上下文内的虚拟时钟：仅在无就绪纤程时推进到最近虚拟定时器 deadline；定时器按 `(deadline, 顺序/创建序号)` 稳定排序与唤醒；同 deadline 事件次序固定；
  - 受控时钟读取：`current-jiffy`、`current-second`、SRFI 18 `current-time`、`(npl time)` 的 `current-time 'time-monotonic`/`time-utc`（及 `time-resolution` 等）在确定性虚拟纤程内使用虚拟时钟约定，不同时泄漏真实时间影响调度/轨迹；范围外调用保持原语义；
  - `virtual-thread-sleep!` 与 **join timeout** 使用虚拟时间；0/负/非法 timeout 与真实实现错误/语义一致；join timeout 到期/异常及作用域退出时移除 timer 不残留（**mutex/condvar timeout 与公开取消/terminate API 不在本卡交付/验收，归 G3-3**）；
  - 不使用真实 `nanosleep`/poller 定时等待；支持 `sleep 60s` 在进程内毫秒级完成。
- **独立验收**（新增 `tests/unit/grace-det-clock.scm`、`tests/fixtures/grace-det-clock/`）：
  - `virtual-sleep-60s-p95`：固定场景创建/执行 `virtual-thread-sleep! 60` 并 join，进程内重复 100 次（含预热）测量进入调度器到 join 完成墙钟 p95 ≤10 ms（CI 机器值记录；同时报告 p50/p95/最大与虚拟时间推进 60 s）；断言无真实 `sleep` 系统调用/定时等待（poller/等待计数为 0，实际耗时远小于虚拟时间）；
  - `advance-only-when-idle`：有 ready 纤程时读取时钟多次不推进；全部阻塞后跳到最近 deadline；推进到 deadline 后同时刻 timer 唤醒顺序符合 `(deadline, sequence)`；不同启动顺序仍稳定；
  - `same-instant-order`：多个 timer 同时到期的唤醒/继续执行顺序精确匹配预期且同 seed 重复 100 次一致；sleep 0/负值/超长值/超时 join 的返回值/异常与生产实现一致；
  - `clock-consistency`：虚拟纤程内 monotonic 类时钟随虚拟时间单调不减、sleep 后差值等于虚拟时长；wall/UTC 按文档约定（测试断言该约定与文档一致且不用于调度）；跨虚拟线程/父纤程观察值确定；`time-resolution` 不导致非确定性；
  - `timer-cleanup-join-timeout-and-error`：join timeout 到期/等待目标异常/作用域抛出异常后 timer 从队列移除、后续不触发虚假唤醒；无残留 waiter（公开取消/terminate API 触发路径归 G3-3 验收）；
  - `scope-exit-cleans-timers`（随 G3-2 能力交付）：在 `with-deterministic-scheduler` 内启动 sleeping 子纤程（以及等待 join timeout 的子纤程），分别正常返回、抛异常，断言 timer 队列/等待者/roots 清空、wind after 按契约执行、无虚假唤醒或残留；**不含外部取消/terminate**（公开取消 API 由 G3-3 交付/验收）；G3-1 不验收该能力；
  - **[验收] 性能**：`sleep 60s` 场景 p95 ≤10 ms（消除型：从 60 s 到毫秒级）；1,000 个虚拟定时器/1 秒虚拟时间推进总墙钟 <100 ms；报告每虚拟滴答/事件调度开销；若长期 sleep 基准与基线相比 ≥10×–200× 记录绝对值。
- **证据**：虚拟等待 p95 原始样本、时钟语义文档、timer 顺序/join timeout/作用域清理测试输出。

### G3-3 受支持同步原语与等待生命周期复用

- **依赖/入口**：G3-1/G3-2；`runtime/{virtual-thread.c,thread-sched.c,thread-lifecycle.c}`、`lib/npl/thread.sld`、`lib/npl/thread/virtual.sld`；复用 wait 注册/唤醒/join 结构。
- **交付**：
  - 在确定性上下文中支持并验证：虚拟线程 start/join（超时语义基准由 G3-2 提供，取消路径在此验收）、**mutex lock/unlock（含 timeout/owner 检查）**、condition-variable wait（经 mutex-unlock!+condvar 协议，含 timeout）/signal/broadcast、**公开取消/terminate/interrupt API** 与等待唤醒；虚拟 `sleep`/基础 join timeout 由 G3-2 覆盖；
  - 就绪/等待队列选择由调度器 seed/确定规则决定；复用现有等待记录/唤醒生命周期，确定性模式不创建 helper pthread；保持 SRFI 18 的错误/异常语义（abandoned mutex、join timeout exception、terminated thread exception、取消时 wind/清理）；
  - 未支持的同步/阻塞操作按 G3-1 契约明确拒绝；不把原生线程/真实 I/O 混入重放。
- **独立验收**（新增 `tests/unit/grace-det-sync.scm`）：
  - `mutex-contention-deterministic`：多纤程争抢 mutex + yield 场景同 seed 100 次获取/释放轨迹一致、不同 seed 可探索不同顺序；互斥不变量（无同时持有）与进度（全部完成）断言；超时/中断行为正确；
  - `condvar-wait-signal-broadcast`：单/多 waiter、signal 唤醒一个（选择确定/可复现）、broadcast 唤醒全部；等待时原子释放并重获互斥；异常/取消等待者移除、不丢唤醒；
  - `sync-timeout-and-public-cancel`：mutex-lock/mutex-unlock（condvar wait timeout）超时按虚拟 deadline 精确触发、返回/异常与生产一致；公开 `thread-terminate!`/interrupt 取消等待中/运行中/休眠中目标时 waiter/timer 移除、wind after 恰好一次、异常语义一致、后续 join 可继续；join timeout 基础语义引用 G3-2，测试覆盖取消与 timeout 交互；
  - `wait-lifecycle-reuse-no-leak`：每场景前后 runtime waiter 计数/队列长度/GC roots 恢复基线（C/诊断或重复压力），没有残留 helper/carrier；大量循环后对象计数稳定；
  - `scope-exit-cleans-sync-waiters`（随 G3-3 能力交付）：在 `with-deterministic-scheduler` 内让子纤程等待 mutex/condvar/join timeout，分别正常返回、抛异常、公开取消等待者/持有者，断言 mutex waiter/condvar waiter/join waiter 移除、超时 timer 移除、锁状态与 wind/参数清理正确、无残留唤醒；G3-1 不验收该能力；
  - **[验收] 主指标/性能目标**：同步语义正确、确定性可复现、等待生命周期复用且无泄漏为主指标；报告 10,000 次受控 mutex/condvar/join 循环在确定性单 carrier 相对生产多 carrier 同逻辑负载的绝对 wall/吞吐/倍率（[Telemetry] 目标观察 ≥2×，不作统一倍率门槛）；无真实线程/定时器创建。
- **证据**：同步场景轨迹摘要、超时/公开取消测试输出、不变量测试输出、等待计数/作用域清理检查、吞吐基准。

### G3-4 死锁判定与等待关系报告

- **依赖/入口**：G3-1..G3-3；调度器等待图/队列状态、`lib/npl/thread/virtual.sld` 错误对象/诊断。
- **交付**：
  - 定义“无就绪任务且无未来可推进事件”判定：无 ready 纤程、无未到期/有效 timer、无外部可完成事件（外部事件仅按 G3-8 契约视为可推进）；若所有挂起等待形成无法满足的等待关系即判死锁；
  - 输出等待关系/环：等待者标识（名称/id，稳定可读）、等待类型（join/mutex/condvar/sleep?）、目标对象/持有者、环路径；建议通过可捕获异常的结构化字段/稳定诊断文本提供（错误对象包含可读取说明或在 stderr 输出稳定行，按文档固定）；死锁时确定性清理全部纤程/timer/waiter/roots 并传播错误（不永久挂起）；
  - sleep/timer 存在时不得误判死锁（推进虚拟时间）；超时/取消可解除等待时不得误判。
- **独立验收**（新增 `tests/unit/grace-det-deadlock.scm`）：
  - `join-cycle`：A join B、B join A（3 节点环）→ 调度器快速抛死锁错误，诊断包含每个参与者的等待边/环（名称/ID 稳定排序），同 seed 重复输出一致；
  - `mutex-condvar-deadlock`：A 持锁等 condvar，B 等该锁；或 A 持锁 join B，B 等同一锁（含 abandoned/owner 语义）→ 正确识别；仅一个等待者等待正常会由另一 ready 完成时不得误报；
  - `timer-not-deadlock`：唯一等待是虚拟 sleep 时不判死锁，虚拟时间推进后正常完成；sleep+join timeout 与真实等待混合正确；
  - `cancel-breaks-wait`：外部取消/超时让等待可满足时不误报；死锁异常后重复运行/后续调度正常，无残留 timer/waiter/GC root（压力测试/计数）；
  - `no-hang-and-state-clean`：所有死锁场景在墙钟 <50 ms 内返回（不含测试进程启动）、不崩溃/不挂起；重复 100 次输出/错误一致；
  - **[验收] 性能/规模**：构造 1,000 个纤程的等待链/环检测 <5 ms（或报告实际），输出边数线性可行；无泄漏/内存线性。
- **证据**：诊断输出样例、死锁/非死锁矩阵、清理与重复运行记录。

### G3-5 正常退出、异常、取消与 continuation 逃逸的所有权与清理

- **依赖/入口**：G3-1..G3-4；`runtime/virtual-thread*.c`、`runtime/trampoline.c`（GC root 恢复/清理边界）、`dynamic-wind`、参数化/waiter/timer 管理。**G3-1 已交付 runnable/join waiter 最小清理与 continuation 跨边界安全（可拒绝）；G3-2 交付 sleep/timer 清理，G3-3 交付同步等待清理**；本卡补齐取消/完整 continuation 支持或拒绝压力/C longjmp/全部等待类型组合/资源所有权完整契约与压力。
- **交付**：
  - 文档化并实现**完整**生命周期契约（最小集合已在 G3-1）：
    - `thunk` 正常返回：仍存活/未 join 的子纤程按固定规则取消并等待其 wind 清理（或明确拒绝方案须测试），移除 timer/waiter、释放 GC roots、恢复参数；返回 thunk 值；
    - 异常抛出：同样清理所有子纤程/资源后原样重新抛出异常（动态参数/wind 正确回滚，根计数恢复）；
    - 取消/terminate 子纤程：从队列/join waiter/timer/poller 等待移除、执行 `dynamic-wind` after、释放 root，等待者收到既有取消异常语义；
    - continuation 逃逸/跨边界调用：vthread 私有 CPS root 防止逃逸破坏 carrier；逃逸时释放/报错明确、不遗留栈/根；`call/cc` 捕获后块外调用等按既有边界测试；
  - NPL 侧用 `dynamic-wind` 配对；C 边界遵循运行时清理和 GC root 恢复（`npl_gc_root_count_internal`/restore landing 与 `npl_cleanup_push/release_to` 等现有机制，不新建旁路清理）；
  - 所有动态参数/线程局部 cell/current-* 状态跨清理恢复；跨测试无泄漏（调度器状态、waiter、timer、GC root、fd、pthread）。
- **独立验收**（新增 `tests/unit/grace-det-cleanup.scm`、C 运行时测试 `tests/runtime/deterministic_scheduler_test.c`；G3-1 的最小清理测试已覆盖正常/异常/子纤程基本路径，这里做完整/压力扩展）：
  - `full-return-and-exception-matrix`：覆盖 G3-1 之外的多层嵌套子纤程、held mutex/condvar/join timeout/poller waiter 组合在正常返回与自定义异常对象下的清理、wind after 顺序、root/registry/timer/waiter 归零与原异常 `eq?` 传播；
  - `cancel-and-join-semantics`：取消等待中/运行中/休眠中纤程，joiner 收到正确异常/状态；after 恰好一次；重复取消幂等；取消挂起中的 mutex/condvar/join 后等待队列不残留；
  - `continuation-escape-safe`：捕获 continuation 在块外/另一纤程调用被明确处理（错误或受控），不 crash/不破坏调度器；块后生产虚拟线程仍正常；
  - `dynamic-parameters-and-wind`：parameterize 继承/本地修改/清理恢复；wind before/after 异常路径各一次；嵌套 scheduler 清理互不破坏（若支持）；
  - `c-root-restore-and-no-leak`：C 测试通过 raise/longjmp 穿越回调/异常路径验证 root 计数恢复到进入前进度、waiter/timer 计数 0；含 C 边界清理（`npl_cleanup_*`/root restore landing）路径；NPL 重复 1,000 次正常/异常/取消区块后内存/对象/句柄稳定；
  - **[验收] 主指标/开销**：完整清理矩阵与 C longjmp 后 root/waiter 计数准确归零、无泄漏为主指标；报告 1,000 次创建-取消-清理循环耗时（[Telemetry] 目标观察 <1 s，非硬倍率门槛）与内存曲线；清理不触发真实 OS 等待；失败路径必须快且确定。
- **证据**：完整生命周期契约文档、C/NPL 清理测试输出、root/waiter 计数记录、1000 次循环资源曲线。

### G3-6 重放令牌与 `NPL_DET_SEED`

- **依赖/入口**：G3-2（G3-1 的最小清理契约已随公开 API 交付；G3-5 的完整矩阵不阻塞重放令牌）；调度器轨迹/事件摘要、`lib/npl/thread/virtual.sld`、运行时环境读取、`apps/npl/test.scm`（环境入口）；令牌 API/输出格式。
- **交付**：
  - 失败/测试可获取重放令牌，包含：用例标识、用例/输入版本（输入/源文件内容摘要）、调度器版本、seed、事件摘要（逻辑轨迹 digest，不含地址/真实时间）；定义规范字符串/JSON 编码与解析；
  - `NPL_DET_SEED` 在同构建同输入下按 seed 重放确定性调度；令牌使用/校验（版本或输入摘要不匹配时明确报错/警告，不假装可重放）；`NPL_DET_TRACE` 提供逻辑轨迹输出供测试计算摘要；
  - 提供必要的可观测 API（例如返回/查询最后轨迹摘要，或测试经环境 trace 文件计算）使进程内测试可校验；事件摘要稳定跨平台（无指针/no real timestamps）。
- **独立验收**（新增 `tests/unit/grace-det-replay.scm`、`tests/fixtures/grace-det-replay/`）：
  - `same-seed-100-trace-and-failure`：包含同一时刻 join/取消/超时的场景同 seed 连续 100 次（进程内/夹具）轨迹事件序列 digest 与失败点（失败用例抛错时异常/位置/序）完全一致；输出 token 的 seed/digest 相同；
  - `known-ordering-bug-explored-and-replayed`：构造已知顺序错误场景（共享状态 check-then-act + yield），不同 seed 中至少一个触发失败、至少一个通过；记录失败 seed 生成 token；用 `NPL_DET_SEED=<seed>` 或 token 再次运行稳定复现同一失败步骤/摘要；换 seed 可按预期不总是失败；
  - `token-fields-and-mismatch`：token 包含所有规定字段且稳定排序；改动源/输入或调度器版本后校验失败或明确 mismatch 错误（不静默错误重放）；损坏/缺字段 token 报错；`NPL_DET_SEED` 非法值报错；
  - `cross-platform-digest-stability`：token digest/轨迹只含逻辑事件，macOS/Linux 同输入同 seed 结果相同（在 CI 对比或固定环境断言）；不记录地址变量；
  - **[验收] 性能/开销**：轻量场景 100 次同 seed 运行进程内总耗时记录（token/摘要生成开销 <1 ms/次，不影响调度 p95）；重放运行与首次运行开销差 <10%。
- **证据**：失败/通过 seed 列表、token 示例与校验错误、轨迹摘要比较、跨平台结果。

### G3-7 批量探索与失败轨迹缩减（后续）

- **依赖/入口**：G3-6；测试运行器/实验脚本（`apps/npl/test.scm` 或 `tools/`）、令牌/轨迹层。
- **交付**：
  - 批量探索多个 seed/范围内调度，记录每 seed 的通过/失败/token；可分片并行且结果顺序稳定（与 worker 调度无关）；持久化失败轨迹；
  - 失败缩减：对失败轨迹做确定性最小化（缩减调度决策/事件/并发任务/重复步骤），保持同失败签名（异常/断言/关键事件）且缩减后 token 重放仍失败；输出缩减前后轨迹与 token；
  - 不把探索结果污染默认配置；报告探索调度数、失败数、缩减后大小、耗时。
- **独立验收**（新增 `tests/unit/grace-det-explore.scm`）：
  - `explore-finds-known-bug`：已知 race fixture 在小 seed 范围内探索找到 ≥1 失败并生成可重放 token；无故障场景全部通过退出 0；
  - `parallel-determinism`：不同 worker 数/分片划分得到相同失败 seed 集合、排序与 token 摘要；分片完整不丢 seed；
  - `shrink-preserves-failure`：缩减后的最小轨迹/决策数 < 原始（至少对构造的带冗余 yield 的失败用例减少 ≥50% 步骤），用缩减 token 重放 ≥100 次仍失败且失败签名相同；原始 token 仍可重放；缩减不存在时报告保持不变（明确）；
  - **[验收] 主指标/实验数据（研究/可选）**：探索/缩减可复现与固定失败保持为主指标；报告并行相对逐 seed 串行的吞吐/倍率（[Telemetry] 目标观察 ≥2×，不作统一门槛）、每秒探索调度数、同 wall time 内命中失败数（与无确定性/串行对比按 RFC 分项）；未达收益则默认不变并提交 go/no-go。
- **证据**：探索/缩减报告、token、并行确定性输出、吞吐对比。

### G3-8 外部完成事件契约与受控适配（可选）

- **依赖/入口**：G3-3/G3-6；I/O/阻塞操作 C 边界、`io-poller.c`、测试适配层。
- **交付**：
  - 明确重放契约边界：默认真实 I/O、原生线程、阻塞 FFI 在确定性上下文内明确拒绝（G3-1 已测）；可选原型通过受控适配器/模拟输入/事件记录序列将外部完成事件纳入确定性调度（事件有序、带逻辑时间/关联 waiter）；
  - 若实现原型：提供受控接口（如测试内注册输入/完成事件、mock 读取/完成脚本）、记录/回放外部事件摘要并纳入 token；未模拟/记录的事件明确报错而非读真实系统；
  - 若不实现原型（保留默认拒绝），提交设计边界与选项评估报告（独立验收接受边界+拒绝测试完整性）。
- **独立验收**（新增 `tests/unit/grace-det-external.scm`）：
  - `unsupported-external-rejected`：真实 socket/文件阻塞、原生线程、阻塞 FFI 在确定性上下文明确报错且无真实 fd/线程副作用；
  - `simulated-event-replay`（若原型启用）：受控输入/完成事件按脚本在虚拟时间注入，调度轨迹/token 同 seed+脚本 100 次一致；脚本篡改/缺事件/版本不匹配报错；不访问真实网络/不创建真实定时等待；事件数量大（如 10,000）时开销 <2× 于等量虚拟 sleep/yield 操作；
  - `record-then-replay`（若支持记录）：对受控可重复操作记录事件序列后离线重放得到同输出/token；
  - **[验收] 性能/决策**：报告事件回放吞吐/开销；若未启用原型，报告外部事件边界文档与不启用理由，默认保持拒绝且现有测试通过。
- **证据**：边界文档、事件脚本/replay 测试输出（或 no-go 评估）、token 摘要。

### G3-9 `npl test` 确定性集成与分项性能报告

- **依赖/入口**：G3-6/G3-5；`apps/npl/test.scm`、`apps/npl/commands.scm`、测试运行环境变量；新增 `tests/unit/grace-test-deterministic.scm`。
- **交付**：
  - `npl test` 支持确定性测试入口：`NPL_DET_SEED`（及必要 CLI 参数/重放 token 入口）传给测试进程/测试夹具；失败测试输出/打印可重放 token（含用例/输入信息）；`--affected`/`--parity`/`-j`/backend 组合行为明确；
  - 每个测试进程/用例隔离确定性调度状态（失败/异常不影响后续测试）；报告分项：虚拟长等待场景与原本无等待场景**分开**统计 wall time/调度数/失败数，并给出“相同时限内探索调度数/命中失败数”；
  - 默认不使用 `NPL_DET_SEED` 时 `npl test` 行为/开销不变；集成到 CLI 使用/帮助/文档。
- **独立验收**（新增 `tests/unit/grace-test-deterministic.scm`，临时项目含虚拟 sleep 60s 测试与无等待测试）：
  - `test-det-seed-and-token`：`NPL_DET_SEED=s npl test` 两次运行输出/结果一致；失败测试 stderr/输出含可解析 token；用 token/seed 重放同一失败；非法 seed/损坏 token 返回明确错误；
  - `isolation-across-tests`：同一命令含失败/异常测试与后续确定性测试，后续不受污染且结果稳定；并行 `-j` 下每个测试状态隔离；
  - `report-separates-wait-vs-nowait`：报告分别列出虚拟长等待套件 wall/p95（`sleep 60s` 用例 p95 ≤10 ms）和原无等待套件 wall/调度数/失败数；不把长等待节省混入无等待倍率；默认模式输出/退出码与原行为兼容；
  - **[验收] 主指标/性能目标**：虚拟长等待 `sleep 60s` 用例 p95 ≤10 ms（RFC）与分项报告正确为主指标；报告虚拟长等待套件端到端相对真实固定 sleep 基线的绝对/倍率（[Telemetry] 目标观察 ≥10×，200× 作为 G7-3 研究目标单独记录）；原无等待场景相对 G0-4 基线报告调度吞吐/开销（实测数据，不用长等待节省冒充）；普通 `npl test` 无 flag 时开销 <2%。
- **证据**：集成运行日志、token、分项 JSON/报告（长等待与无等待分开）、普通模式回归对比。

---

## 6. Track 4：标准库与运行时布局，双端一致性（G4）

### 6.1 JSON 磁带、批量解码与按需索引

> 入口：`lib/npl/json.sld`（共享扫描/解码边界先抽取到独立 NPL 内部模块，避免复制语义）、`tests/unit/json-test.scm`、`tests/unit/json-ext-test.scm`、`tests/fixtures/web-data/`、`tools/bench_grace.py json`。保持现有对象表示为有序 alist、重复键保留、键类型参数（symbol/string）、`null` 参数、精确/raw/inexact 数字模式、端口/generator/逐字符上限/深度上限及错误行为。

#### G4.1-1 共享扫描/解码边界与语义契约冻结

- **交付**：
  - 抽取共享扫描与解码边界（字符/字节源抽象、lookahead 归属生成器缓存、字符计数/上限、深度、字符串转义/代理对、数字语法与模式解析、错误构造、生成器/accumulator/写入校验路径），`json-read`/`string->json`/`json-lines-read`/`json-sequence-read`/`json-generator`/`json-fold` 与新磁带/视图复用同一语义；
  - 先固化语义契约测试（旧实现作为冻结 oracle）：端口与生成器的一字符 lookahead 跨 `json-generator`/`json-read` 重建保留；`json-lines-read` 重置字符计数；`json-sequence-read` 跳过 `#x1E`；嵌套深度/字符上限边界精确到 +1 触发；对象键类型按每次对象解析时的参数；重复键保留且顺序稳定；`exact`/`raw`/`inexact` 数值表示和错误消息/`json-error?` 分类保持；
  - 其他库（`json-pointer`、canonicalize、writer/accumulator）不因重构改变可观察输出。
- **独立验收**（新增 `tests/unit/grace-json-boundary.scm`、差分语料；现有 json 测试全部通过）：
  - `legacy-oracle-differential`：冻结的旧解析行为（保存旧结果/错误表或对照副本）与新共享边界在覆盖语料上结构、键序/重复键、数字模式、错误原因、限制边界完全一致；
  - `streaming-lookahead-and-limits`：端口/生成器组合交错读取（例如 `json-generator` 中途换 `json-read`、同一 port 连续读取后读原始字符）、生成器返回非 char 的错误、EOF 缓存、行/序列模式边界、深度/字符 limit 精确值 ±1；
  - `keys-and-modes`：`json-object-key-type` 动态切换、重复键顺序/计数、`json-null` 自定义值、exact/raw/inexact 模式切换及溢出/非法数错误保持；
  - `cnpl-differential-fixture`：同一夹具 `npli`/`nplc` 输出一致（含错误退出/错误分类）；
  - **[验收] 开销**：重构后现有 `string->json`/`json-read` 吞吐相对 G0-3 基线退化不超过 3%；共享边界不新增完整物化路径的额外复制；为后续任务提供稳定基准。
- **证据**：语义契约测试清单、旧/新差分结果、边界/错误表、回归开销数据。

#### G4.1-2 JSON 磁带/视图表示、所有权与并发读取原型

- **依赖/交付**：G4.1-1；在共享边界上原型化连续输入磁带：
  - 常见 8 字节记录（tag/flags + offset/length 或内联标量，具体布局写入设计注释/测试）；大偏移/超长值使用扩展表示（escape 标记+旁表/64 位扩展），定义阈值以便小规模单测覆盖；
  - 输入所有权：视图持有输入字节/字符串的 GC 引用或复制规则明确，端口关闭/原缓冲区生命周期结束后视图仍安全；若接受外部可变字节向量，要么复制要么定义不可变租约（首版建议安全持有）；
  - 视图存活/GC：视图可在多次 GC/搬迁后使用；随机读取并发安全（只读视图+每次查询独立 cursor，或明确线程不共享 cursor）；越界/截断/损坏记录返回可捕获错误，不读越界内存；
  - 与现有完整物化复用同一扫描语义（键/序/重复键/数字模式/限制/错误），模式/参数在视图构建时冻结或明确读取规则。
- **独立验收**（新增 `tests/unit/grace-json-tape.scm`、属性/压力测试）：
  - `record-layout-sizes`：常见标量/短字符串/小对象/数组记录实际编码为 8 字节（或记录相称上限），大偏移/长字符串走扩展路径且可从单测注入的边界阈值验证编码/解码正确；总磁带大小/内存成本可报告；
  - `ownership-and-lifetime`：从字符串/字节/端口构建后释放源/关闭端口/强制多次 GC（小 nursery+`NPL_GC_VERIFY=100`）再访问视图结果正确、无悬挂；源为可变字节向量时遵循文档所有权规则（修改源不影响或按租约报错）；截断发生在任意字节位置都返回明确错误不崩溃；
  - `concurrent-readers`：同一只读视图被多线程/多纤程并发随机访问，所有结果与物化 oracle 一致；视图制造后不被并发修改；越界下标/损坏 offset 报错；
  - `semantic-differential`：合法/非法语料、exact/raw/inexact、string/symbol 键、重复键/顺序、嵌套/限制与现有解析完全一致；
  - **[验收] 主指标/性能数据**：布局编码、所有权、并发、越界与语义差分正确性为主指标；报告 10 MiB 混合语料构建磁带（扫描+记录写入）相对旧路径完整物化 `string->json` 的吞吐/倍率（[Telemetry] 目标观察 ≥2×，不作统一门槛）与峰值内存/年轻代分配/记录密度；构建时间不含输出物化，单列；不实现无根据的固定大小截断（大输入必须正确走扩展）。
- **证据**：布局说明、大小/内存/构建吞吐数据、所有权/并发/损坏测试输出、差分结果。

#### G4.1-3 批量解码与完整物化性能

- **依赖/入口**：G4.1-2；`lib/npl/json.sld` 的连续输入路径（`string->json` 及新内部分配/批量解码原语）、必要时 `runtime/` 批量字节/字符串原语（仅可测热点，语义策略留 NPL）；`tools/bench_grace.py json --materialize`。
- **交付**：
  - 在连续输入路径实现批量扫描/字符串快速解码（无转义/无代理项直接切片，含转义时批量解码）、数字惰性解析后批量物化、数组/对象预分配/批量构造、避免每字符临时端口/字符串/闭包分配；保持**完全相同的返回表示**（有序 alist、向量、重复键、键类型、数字模式对象/类型）与验证/错误/限制语义；
  - 端口/生成器非连续路径可保留原逐字符实现但共享语义边界；明确记录其性能不回退；`string->json` 的尾随字符/全量验证行为不变；
  - 测量分项：输入读入（若从文件）、扫描、解码/物化、结果保留分配、GC 次数/暂停、峰值 RSS；单列理论下限（读入+结果分配）说明剩余开销。
- **独立验收**（新增 `tests/unit/grace-json-materialize.scm` + 大基准）：
  - `representation-and-errors-identical`：覆盖合法/非法/限制/精确模式/raw/inexact/重复键/Unicode/代理对语料与冻结旧 oracle 完全一致；异常类型/原因/触发时机不变；不把非法输入接受或把重复键合并；
  - `limits-preserved`：字符/深度上限精确在边界触发，批量 fast path 不绕过计数；嵌套极深/超长字符串/数字错误路径正确；
  - `streaming-path-regression`：`json-read`/generator/lines/sequence 行为与性能相对基线无回退（≤3%）；无过读（同一端口后续字节不被吃掉）；
  - **[验收] 性能**：10 MiB 与 100 MiB 完整物化吞吐均 ≥2× 基线（目标 5×–10×，记录实际），年轻代分配量下降 ≥50%，峰值 RSS 不回退 >10%；每个尺寸报告冷/热 p50/p95、绝对值、倍率、分配、GC；CI 阈值来自可重复实测。
- **证据**：10/100 MiB 基准 JSON/表格、分配/GC/RSS、表示差分测试、读入与分配下限。

#### G4.1-4 一次性校验、按需查询与预建索引/路径计划复用

- **依赖/入口**：G4.1-2；可选 API（默认不影响现有入口；命名/可见性定稿前写入文档并由测试固定）：
  - 校验：`json-validate`（端口/generator/连续输入，不物化，错误与限制同现有）；
  - 视图查询：路径/JSON Pointer 查询/小块字段访问，返回语义与对物化结果执行相同查询一致（标量返回值/容器按定义返回视图或快照均需固定并测试）；
  - 索引/路径计划：结构索引构建、路径计划缓存/复用，比较磁带跳转、结构索引、路径计划复用与现有物化后访问；索引可预建/复用并测量首轮构建与回本查询次数。
- **交付**：
  - 所有策略共享 G4.1-1/2 扫描/解码语义，不复制解析器；内存所有权/视图生命周期/并发安全/越界错误遵循 G4.1-2；
  - 文档给出选择策略（何时只校验、何时磁带跳转、何时建索引、何时仍应完整物化），默认 API 保持现有入口；首版惰性视图/索引为可选 API，是否改默认由数据决定。
- **独立验收**（新增 `tests/unit/grace-json-view.scm`、性能脚本）： 
  - `validate-only-parity`：合法语料全部通过；无效语料（语法/代理项/控制字符/深度/字符 limit/数字模式）错误分类/原因/边界与完整解析一致；不产生完整对象图（分配/峰值远低于物化）；报告相对完整物化的吞吐/内存数据（预期显著更高，[Telemetry] 目标观察 ≥2×，不设额外硬门槛）；
  - `query-oracle-parity`：随机/边界路径查询（对象键、数组索引、转义/Unicode 指针、重复键、缺失键、越界/类型错误、空文档/深层）与物化后 `json-pointer-get`/等价 oracle 结果/错误一致；视图生命周期与多线程并发查询正确；返回表示/数字模式按契约；
  - `index-and-plan-correctness`：磁带跳转、结构索引、路径计划复用对所有查询结果一致；索引构建中/后损坏或越界处理明确报错；索引生命周期/GC 安全；重复查询不泄漏状态；
  - **[验收] 主指标/实验数据（研究/可选）**：校验/查询/索引/指针/生命周期正确性与与物化 oracle 一致为主指标；在 G0-3 已冻结的查询路径/访问比例/查询次数/预建索引基线上报告：100 MiB 一次性选择性查询相对“完整物化 + 查询”的绝对耗时/内存/倍率（[Telemetry] 目标观察 ≥2×，向 200× 研究推进，不设统一硬门槛）；重复小比例字段查询分别报告现有物化后访问、磁带跳转、预建索引（含首轮构建总耗时、摊销后单次、回本查询次数）；索引构建必须有同样的正确性/内存数据；当物化访问更优时报告边界，默认 API 不变；无收益则提交可复现 no-go 报告即可验收。
- **证据**：策略对比 JSON（10/100 MiB、访问比例、构建+查询总成本、回本点）、错误/表示差分、视图并发/生命周期测试、go/no-go/默认决策。

### 6.2 紧凑哈希表

#### G4.2-1 紧凑哈希表布局原型与不变量

- **依赖/入口**：G0-6、G0-8；`runtime/hashtable.c`、`runtime/{npl.h,gc.c,bibop.c}` 中哈希表 GC 访问/写屏障路径、`lib/npl/hashtable.sld`/`hashtable.scm`、SRFI 125 测试。
- **分阶段合入（控制单 PR 体积；整卡完成需三阶段）**：
  - **PR-1（布局核心，M 规模）**：新布局/探测/容量/resize/删除重插不变量与参考模型差分、基础 SRFI 125/公开 API 回归；可用 `tests/runtime/hashtable_compact_test.c` + `tests/property/hashtable-model.scm` 快速部分验证。
  - **PR-2（GC 集成，M/L 规模）**：GC 标记/搬迁/`hash_epoch`/写屏障/不可变表/复制与 `NPL_GC_VERIFY` 小 nursery 压力；更新 `gc.c`/`npl.h` 边界，只有 PR-2 通过才可启用新布局为默认。
  - **PR-3（回调/重入/实验，M 规模）**：自定义 hash/等价回调错误传播、回调中修改/替换/resize 重试、回调中 GC、长跑/实验数据报告；PR-1/2 可先合入但整卡完成需 PR-3。
- **交付**：
  - 原型并实现分组控制字节布局（如分组 control bytes + 紧凑 key/value 槽，替代每槽 3 个 `NplVal` 的当前 24 字节布局；可按实验选择合适探测/控制编码），分别评估元数据布局、容量选择、`fastrange` 映射、桶探测、哈希算法；记录仅改变桶映射的单独收益；
  - 定义并测试完整不变量：覆盖所有可用桶（无不可达槽/探测上限错误）、空槽终止、删除标记/tombstone 处理、resize 重哈希去 tombstone、容量/负载边界、GC move epoch（eq/eqv 地址键搬迁后重哈希）、GC 扫描与写屏障（键/值以及控制/紧凑存储的所有权）、不可变表、复制/清空/遍历；
  - 保持自定义 hash/equivalence 回调语义：错误传播（返回值/异常不吞）、回调期间表被修改/替换（重启探测/重试）、回调触发 GC、错误后表可继续使用；沿用 SRFI 125 行为与公开 `hash`/`string-hash` 语义；
  - 若新布局改变 GC 可见对象（例如新增元数据字段/字节向量），同步更新 `gc.c` 标记/搬迁/写屏障及 `NplHashTable` 访问，保持精确 GC/`NPL_GC_VERIFY`。
- **独立验收**（新增 `tests/runtime/hashtable_compact_test.c` 注册 CMake；`tests/property/hashtable-model.scm`；`tests/unit/grace-hash-compact.scm`；现有 hash/srfi 125 测试全跑）：
  - `layout-invariants`：直接构造/操作各种容量（含 0、最小、非 2 幂请求换算）、插入/删除/重插/清空/复制后断言所有 key 可查、删除后可终止、无重复/丢失；删除重用不破坏探测；所有可用槽可被访问/迁移逻辑覆盖；
  - `model-differential`：随机操作序列对所有 kind（eq/eqv/string/equal/general）与参考模型比较结果/大小/异常，覆盖不同键分布、负载、删除重插；property seed 可复现；
  - `gc-and-move-epoch`：小 nursery（`NPL_GC_NURSERY_BYTES=4096`、`NPL_GC_VERIFY=100`）强制 minor/major GC/搬迁，eq/eqv 键值查找到位；老表写年轻 key/value 屏障正确；表对象/存储被正确标记不丢；`hash_epoch` 重哈希路径在布局下工作；复制/不可变表 GC 后正确；
  - `callbacks-and-retry`：自定义 hash/等价回调抛错时错误原样传播且表保持可用；回调内修改同一表/替换内容/resize 后探测重试结果正确不挂；回调中 GC 后重试正确；回调次数/短路符合预期；
  - **[验收] 性能/原型数据**：无代表性负载吞吐回退 >3%；报告旧布局 vs 新布局的元数据/槽内存、不同桶映射单独收益、容量/探测/哈希实验数据；最终硬门槛在 G4.2-3。
- **证据**：布局说明与不变量清单、C/属性/GC/回调测试输出、原语/布局实验数据。

#### G4.2-2 内置键带密钥哈希与可控种子上下文

- **依赖/入口**：G4.2-1；`runtime/hashtable.c`、运行时初始化（`runtime/` 或 `npl.h` 内部随机种子）、测试环境/子进程配置。
- **交付**：
  - 评估对适用内置键（如 string/equal 内部键哈希）采用成熟带密钥哈希（如 SipHash/带密钥派生），每个隔离测试上下文有可控种子（例如 `NPL_HASH_SEED` 或上下文 API；默认种子来自 OS 熵，不可用固定常量）；
  - 种子仅影响内部桶映射/抗碰撞，不改变表语义与公开 hash 函数的既有契约/测试预期；自定义 hash/equivalence 的 general 表仍完全走用户回调；GC move epoch 重哈希/表复制使用正确种子；
  - 记录种子隔离策略（不同进程/测试上下文默认不共享可预测种子；固定种子可重放性能/碰撞测试）及安全边界（不宣称对抗恶意同进程能力之外的 DoS 防线）。
- **独立验收**（新增 `tests/unit/grace-hash-keyed.scm`、必要时 runtime 测试接口）：
  - `seed-context-isolation`：固定 `NPL_HASH_SEED` 的子进程碰撞模式/基准行为可重复；不同默认上下文种子不同（通过诊断/基准可观察且不依赖时间巧合）；同进程多表/复制/搬迁使用一致种子；非法种子值报错；
  - `semantic-regression`：SRFI 125/(npl hash) 现有测试全部通过；`hash`/`string-hash` 公开结果契约保持；eq/eqv/string/equal/general 键查找/删除/重插/GC/callback 测试通过；general 表不被替换为密钥哈希；
  - `collision-resistance-benchmark`：用已知在旧 FNV/固定哈希下碰撞的构造键集，带密钥哈希（测试固定未知种子给攻击者的场景）报告查询吞吐/最坏链长相对旧实现的变化（[Telemetry] 目标观察 ≥2×，不作统一门槛）；普通随机键/工作负载相对 G0-6 基线回退 ≤3%；
  - **[验收] 主指标/决策（研究/可选）**：种子隔离/语义兼容/碰撞与普通负载数据为主指标；若无法同时做到普通无回退与对抗明显收益，保持原型开关默认关闭并提交可复现 no-go 数据即可验收。
- **证据**：种子来源/隔离说明、碰撞对抗前后数据、SRFI/语义测试输出、go/no-go。

#### G4.2-3 紧凑哈希表内存与查询性能验收

- **依赖/入口**：G4.2-1/G4.2-2；`tools/bench_grace.py hash`、`bench/grace/hash*`、发布报告 `docs/grace-results/hash.md`。
- **交付/验收**：
  - 基准集：1,000,000 整数键与 1,000,000 字符串键（混合长度/共享前缀），测插入、命中/未命中查询、删除重插、遍历/复制、不同负载与键分布、GC 强制 minor/major 与长跑；测量峰值 RSS、表结构占用、ns/op、GC 暂停；macOS arm64 与 Linux x86_64 各跑。
  - **正确性/回归**：所有 G4.2-1 测试、SRFI 125 语义、GC 搬迁/写屏障/回调测试通过；代表性吞吐（baseline 固定集）无回退（≤3%）；删除重插/不同负载/分布均报告；
  - **[验收] 性能硬门槛**：代表性 1M 整数键与 1M 字符串键峰值内存相对 G0-6 基线下降 ≥35%；查询吞吐 ≥2× 基线；同时报告仅桶映射收益与完整布局收益；长跑/不同负载/分布无内存漂移或错误；若某项未达标，任务不得标记通过，公开剩余开销与下一步实验。
- **证据**：两平台原始 JSON/汇总表、内存构成分解、删除重插/负载/分布/GC 长跑结果。

### 6.3 Linux 透明大页实验

#### G4.3-1 Linux THP（`MADV_HUGEPAGE`）受控实验

- **依赖/入口**：G0-6；`runtime/{bibop.c,alloc.c,bytevector.c,gc.c}`、Linux `mmap`/`madvise` 封装、构建/环境开关（如 `NPL_THP=1`，默认关闭）；测试 `tests/runtime/thp_test.c`（Linux 条件编译，非 Linux 显式 SKIP）。
- **交付**：
  - 在归属明确且可单独控制的 BIBOP 映射或大 bytevector 上实验 `madvise(MADV_HUGEPAGE)`；确保地址页对齐（2 MiB 对齐查询/处理）、映射长度/所有权/释放 `munmap` 配对、多线程/GC 并发安全；
  - 检查内核配置/可用性（`/sys/kernel/mm/transparent_hugepage/enabled`、`/proc/self/smaps` Userfault?)；`madvise` 失败（ENOSYS/EINVAL/EPERM）时清理并安全回退普通页，不报致命错误/不泄漏；
  - 独立开关控制按映射类型（BIBOP/大对象）以便分项量化；记录诊断计数（请求/成功/失败、映射大小/对齐）仅在实验模式/诊断用。
- **独立验收**：
  - `alignment-ownership-and-fallback`（C 测试）：验证对齐/映射所有权、启用后分配/写入/读取/释放多轮无崩溃/无双重映射；人为使 madvise 失败路径正常回退且无泄漏；契约/GC/精确 GC 语义测试通过；macOS 明确跳过并记录原因；
  - `no-default-change`：默认（未开启）运行时行为/性能与基线一致（回归 ≤2%）；不会在非 Linux 调用 Linux API；
  - **[验收] 主指标/实验数据（研究/可选）** `tools/bench_grace.py thp`（Linux）：对齐/所有权/回退正确性与可复现实验数据为主指标；按映射类型/平台分别报告 TLB miss（`perf stat` 可用时）、RSS、minor faults、分配延迟、GC 暂停、长跑；[Telemetry] 目标观察 TLB miss/缺页 ≥2× 改善且 RSS/暂停不实质回退，但**不设统一默认启用门槛**，且与快速链接器的显式 opt-in 验证独立；只有在明确平台/分配类型子集有可复现净收益时才可考虑 opt-in/默认，否则保持默认关闭并提交 no-go 报告即可验收。
- **证据**：Linux 实验 JSON/表格、内核配置/平台、默认不变/go-no-go 记录。

### 6.4 ORGASM / QBE parity

#### G4.4-1 `npl test --parity` CLI 与 runner 复用

- **依赖/入口**：`apps/npl/test.scm`、`tools/expect-runner.scm`、`lib/npl/test.sld`/`lib/npl/test/expect.sld`（`(npl test expect)` runner）、`tools/test-environment.sld`、`tests/fixtures/`。
- **交付**：
  - **明确区分两种输入契约与失败类别**：
    - **经典 fixtures**（`tests/fixtures` / expect 运行器）：保留现有独立 `expected.out`/`expected.err`/`expected-status` 契约与 Guile oracle。每个后端（`nplc` 编译运行 / `npli` 加载运行）独立对照同一 expected 文件判定：预期非零状态（expected-status≠0）只要该后端成功运行且 stdout/stderr/status 全部匹配预期即通过；**编译失败或加载失败必须作为独立类别报告并失败**（不能因为 stdout/stderr 为空/状态非零而误满足 expected）。
    - **项目测试**（`npl test` 发现的普通测试）：每个后端自身必须通过（各自 exit 0，符合现有测试语义）；在此前提下比较各端 stdout/stderr/退出状态是否可比较/一致，任何一端普通测试失败→`test_failure`，输出差异→`mismatch`，都不是“一致非零通过”。若测试本身需要负例（期望非零/错误输出），必须走经典 fixture 预期文件契约，而不是普通项目测试。
  - 运行结果记录分开字段并稳定报告：`build_status`（编译/加载前构建）、`load_status`、`run_status`、stdout/stderr 捕获、类别（`pass` / `build_failure` / `load_failure` / `test_failure` / `mismatch`）；失败输出定位 fixture/测试、backend、surface、期望 vs 实际及类别；不得把编译失败/加载失败混成 stdout/status 比较；
  - 复用现有测试发现、包环境（`in-project`/package-meta args/project map/native paths）与 expect 比较契约；需要比较 Scheme 返回值的测试必须显式以稳定编码打印（文档规定，例如 `write` 到 stdout 或固定序列化）；不依赖未指定/实现相关的打印；保留独立预期文件与可用 Guile oracle（原 expect runner 行为不破坏）；
  - 并行/复用：与 `-j` 配合并行测试；同一测试的编译产物/临时目录生命周期用 `dynamic-wind` 清理；不重复编译同一入口/链接；支持 `--native`、`--manifest` 等现有包选项一致；与 `--coverage` 等不支持组合明确报错；`--parity` 关闭时零行为/性能变化。
- **独立验收**（新增 `tests/unit/grace-parity-cli.scm`；临时项目+包装脚本）： 
  - `both-backends-observed-and-compared`：包装/日志证明每个普通测试分别执行 nplc 编译运行与 npli 加载运行；两者均通过且输出一致才 `pass`；返回显式稳定编码比较有效；
  - `failure-categories-distinct`：分别注入普通测试一端/两端退出 1、stdout 差异、stderr 差异、nplc 编译失败、npli 加载失败；断言结果分类分别为 `test_failure`/`mismatch`/`build_failure`/`load_failure` 且命令非零；**两端普通测试都退出 1 必须判失败（`test_failure`），不得因状态一致而通过**；诊断包含 backend/surface/category/期望实际；
  - `expected-negative-fixture-contract`：经典 fixture 设定 expected-status=1 且各端 stdout/stderr/status 匹配 → 各端独立通过、整体通过；任一后端输出/状态不符 → 失败；编译失败或加载失败即使状态非零/输出为空也必须报告 `build_failure`/`load_failure`，不得误判满足预期负例；
  - `expected-files-and-guile`：与 `(npl test expect)` 现有 fixtures 一起运行，独立 expected 与 Guile oracle（若可用）保持；native-only/明确不支持用例可按排除表报告；
  - `parallel-and-cleanup`：`-j` 并行多测试结果稳定、临时目录/子进程清理、失败后其余结果仍汇总并返回非零；中断不遗留产物；
  - **[验收] 主指标/开销**：失败分类正确、预期负例契约不漏判、普通测试双方通过及结果可比为主指标；普通 `npl test` 无 `--parity` 开销变化 <2%；报告 `--parity` 总耗时/并行数据，不要求统一的 ≥2× 倍率。
- **证据**：五类失败分类/预期负例测试输出、CLI 日志、并行耗时数据、不支持组合错误、现有 fixture runner 回归。

#### G4.4-2 首批稳定 parity fixtures、排除表与 CI gate

- **依赖/入口**：G4.4-1；`tests/fixtures/`、`tools/run-tests.scm` 或新增 `tools/check-parity-fixtures.scm`、CI 配置、`docs/reference/testing.md` 更新。
- **交付**：
  - 选定并提交首批双方（nplc/npli，必要时 Guile）支持且结果稳定的 fixtures（优先现有稳定 fixture 集合；覆盖标量/列表/控制/异常/字符串/端口等无环境依赖项）；需要时间的用例用受控输入/固定语义断言，随机/地址/真实 I/O 用例明确指定受控数据或排除；
  - 排除表（机器可读）记录每个排除项的原因与后端边界（native-only/时间/随机/地址/真实 I/O/未实现语义等）；CI gate 运行首批稳定集合，发现回归/不匹配失败；
  - 文档记录如何添加 fixture、稳定返回编码约定、排除审查规则。
- **独立验收**（新增 `tests/unit/grace-parity-fixtures.scm`）：
  - `batch-all-pass`：CI gate 对首批 fixtures 全部运行并通过；失败注入（临时改 expected/包装输出）使 gate 非零；至少包含正常输出、stderr、非零退出、异常路径、Unicode、跨边界用例；
  - `exclusions-validated`：排除表每项有非空原因/边界，路径存在或已删除标注；任何 fixtures 目录中新发现的被排除项必须在表中（无静默跳过）；表解析稳定且支持按后端/平台标记；
  - `stable-output`：同 fixture 重复/跨平台（macOS/Linux）输出稳定（无地址/随机/时间/本地路径）；Guile oracle 可用时通过，不可用不误判；
  - **[验收] 主指标/CI**：稳定 fixtures 覆盖与失败检测、排除原因/后端边界完整、CI gate 可复现为主指标；并行/分片可复用不重复编译同一 fixture，报告相对顺序流程的耗时/倍率（不作统一 2× 门槛）；CI 实际耗时阈值来自基线且不增加整体 gate 时间预算。
- **证据**：首批 fixture 列表、排除表、CI gate 运行日志、耗时对比、文档链接。

---

## 7. Track 5：S-expression View DSL（G5）

> 入口：`lib/npl/sxml.sld`、`lib/npl/doc/html.scm`、新增 View/NPL HTML 库（建议 `lib/npl/view.sld` 及内部序列化模块）、`lib/npl/doc.sld`；mynpl 侧适配层入口通过可配置 `MYNPL_ROOT`（默认 `../mynpl`，相对 NPL 检出目录）+ `$MYNPL_ROOT/lib/npl/ui/sxml/lib/npl/ui/sxml.sld`（已有 `mount-vnode`/`ui-for`/`define-component`/`vnode-*`）。**NPL 侧跨仓验收只认固定 mynpl commit SHA**：`bench/grace/mynpl.rev` 记录 pin（初始为 `5ae236f19d453d52b3729652faca354b1c4e46297d7acf830acc3609d4e8240e`，变动需经评审更新并同步本文；`MYNPL_REV` 仅允许显式覆盖且 CI 要求等于 pin 并干净工作树；不接受本地未提交改动作为验收证据；mynpl 开发可在其仓库独立测试，跨仓验收在 pin 上复跑）。  
> **工作语法默认提案**（采用可逆默认推进，不阻塞开工；共享语法等 HTML 与 mynpl 两个真实消费者示例跑通后再冻结，见 §10）：使用 SXML 风格节点 `(tag (@ (attr value) ...) child ...)`，标签/属性名为静态字面量，文本/属性值可为表达式；首个公开子集只暴露已完整实现上下文规则的类型（动态文本、带引号普通属性、URL 属性策略），`srcdoc`/`srcset`/动态事件/脚本样式等按 G5-1 明确处理/拒绝，`raw` 只通过显式信任入口暴露。详见 G5-1/G5-3。

### G5-1 View DSL 卫生宏与 HTML/SSR 首个公开安全子集（完整上下文规则随入口交付）

- **交付（首个公开渲染入口只暴露已完成上下文检查的子集；G5-3 不再补必要规则，只做对抗验证/fuzz/审计）**：
  - 卫生宏编译 HTML/SSR 模板（不引入变量捕获；用户局部绑定与宏内绑定互不干扰）；评估/复用 `(npl sxml)` 的转义/序列化规则与 `npl doc` 的渲染入口（共享序列化模块，避免复制 HTML 规则；`doc` 现有输出不变）；
  - 明确并文档化 HTML 语法与**属性/上下文分类表**：允许的静态标签、空元素（void）闭合规则、嵌套/自闭合规则、属性顺序、布尔/普通属性表示、动态文本接受类型、文档/片段输出与 doctype（若支持）；每个属性名必须落入明确分类，未分类/动态属性名不进入首版公开子集；
    - **普通文本/属性**：静态标签/属性名合法；动态文本与普通属性按上下文正确转义；属性始终带引号（建议双引号），转义 `&`、`"`、`<`、`>`、控制/换行等（与独立 oracle/现有 sxml 规则对照）；标签/属性名不得来自动态值；
    - **URL 属性**：`href`/`src`/`action`/`formaction`/`cite`/`poster`/`background` 等按协议策略处理：允许相对路径及 `http`/`https`/`mailto`/`tel` 等白名单；拒绝/安全化 `javascript:`、`vbscript:`、危险 `data:`、大小写/空白/控制字符/前导实体混淆；动态危险 URL 与静态危险 URL 采用同一分类/策略（不能静态字面量绕过）；
    - **带嵌入文档/URL 列表语义属性**：首版明确**拒绝** `srcdoc`（嵌入 HTML 文档）与 `srcset`（URL 列表候选语法）等特殊属性，在宏展开期给出清晰错误（若后续要支持某一属性，必须随该属性实现并测试完整解析/策略后才开放）；不得把其值当普通字符串透传；
    - **受限上下文**：事件属性（`on*`）、`<script>`/`<style>` 元素及其动态内容/属性、动态 `style` 等按文档在**宏展开期**拒绝并指出上下文/位置（AOT 与 VM 展开均报错）；静态脚本/样式若需使用必须走显式信任入口，不在默认安全模板子集中；不允许先接受再运行时不转义；
    - **`raw` 信任边界**：默认模板宏不暴露/不允许 raw（误用为编译期错误或显式未信任错误）；仅显式信任渲染入口（如单独 trusted renderer/参数并文档警示）输出原始 HTML 且表达式只求值一次；信任入口外不能借 raw 绕过分类/转义；动态拼标签/属性名不可绕过静态名检查；
  - **求值次序与次数**：动态属性按属性书写顺序、文本子节点按文档顺序从左到右求值，每个动态表达式恰好求值一次（含嵌套表达式/错误路径之前已求值者不重算）；展开期拒绝发生在任何运行时代码之前；静态折叠不能导致重复求值；
  - `render-html`/写端口/返回字符串 API 语义明确；与 SXML `sxml->xml` 现有测试兼容（若共用序列化器必须跑全量回归）。
- **独立验收**（新增 `tests/unit/grace-view-core.scm`、`tests/fixtures/grace-view/`；首批安全规则必须在此通过，不能待 G5-3）：
  - `hygiene-shadowing`：模板外/内同名局部变量（`div`、`attr`、`raw`、`text`、`key`、临时生成符号）不被宏捕获/反捕获；宏在库/顶层/局部作用域展开一致；生成符号不冲突；
  - `static-dynamic-same-output`：同一模板静态写死与动态插入同值输出逐字节一致；嵌入片段/条件表达式（若定义）一致；Unicode/空文本/多属性/嵌套结构正确；AOT 与 VM（`nplc` vs `npli`）输出一致；
  - `void-and-nesting`：`br`/`img`/`input` 等空元素无闭合标签且子节点策略按文档（拒绝子节点或忽略必须固定并断言）；非空空元素输出成对标签；标签/属性名合法性静态校验；错误嵌套/非法标记处理一致；`doctype`/fragment 行为按文档；
  - `eval-order-once`：用带计数副作用函数分别放属性/文本/嵌套表达式，断言调用顺序为文档顺序、每个恰好一次；渲染抛异常时已求值记录符合求值次序，不出现重复求值；同一模板多次渲染独立求值；
  - `escape-and-url-policy-ready`：文本/属性 `& < > " '`/控制字符/Unicode/极长字符串与独立转义 oracle 逐字节一致且属性不能逃逸；URL 白名单/危险协议（大小写/空白/控制字符/实体/`javascript:`/`data:text/html`/`vbscript:`）静态与动态行为一致并断言；
  - `restricted-and-raw-boundary`：`on*` 动态属性、`<script>`/`<style>` 动态内容/属性、动态 `style`、`srcdoc`、`srcset` 在 `nplc` 编译与 `npli` 加载时均于展开期拒绝（若允许静态普通 `srcdoc` 等则必须明确测试同一策略；建议首版全部拒绝）；默认模板用 raw 编译失败，显式信任入口按文档输出且只求值一次；动态拼标签/属性名失败；
  - `static-dynamic-error-timing-parity`：对每一类非法静态字面量与动态表达式（`srcdoc`/`srcset`/事件属性/脚本样式/动态 style/危险 URL/非法标签属性名/raw 未信任）建立统一夹具，分别在 `nplc` 编译（宏展开）与 `npli` 加载（展开/加载阶段）运行；断言两边错误时机同类（都在运行任何渲染代码前、同一阶段类别）、错误诊断类别/上下文/位置一致，不存在解释器能过而编译失败或反之；合法静态/动态等价模板两边输出一致；覆盖 AOT/VM parity；
  - `sxml-doc-regression`：现有 `sxml-test.scm`/`net-web-security-test.scm`/`npl doc` 输出 golden 测试全部通过；若复用 `doc/html.scm` 入口，输出字节不变；
  - **[验收] 主指标/性能目标**：安全上下文分类与公开子集语义/卫生/求值一次/输出正确为主指标；报告代表性 HTML 页面（静态骨架+动态文本/属性）相对“构造等价 SXML 列表后 `sxml->string`/现有 doc 渲染路径”的吞吐/分配（[Telemetry] 目标观察 ≥2×，不作硬性合并门槛；G5-2 再做折叠优化并报告）。
- **证据**：语法/求值/属性分类与 URL/受限上下文/raw 策略表、卫生/输出/顺序/安全测试输出、AOT/VM 差分、性能基线对比。

### G5-2 静态折叠、常量池与共享序列化（与动态路径共用同一安全规则）

- **依赖/入口**：G5-1；View 库宏展开器与序列化模块（静态折叠和运行时渲染共享同一套转义/属性分类/URL/受限上下文/raw 规则）、`lib/npl/compiler` MIR/常量池能力的合理使用（NPL-first；C 仅必要运行时边界）。
- **交付**：
  - 静态折叠：展开期拼接/规范化相邻静态标签、属性、文本为尽量少的池化常量（编译期字符串常量/常量池），不在运行时逐节点构造/追加常量片段；**静态字面量路径与动态路径使用同一属性分类、转义、URL 策略、受限上下文与 raw 规则**：静态 `srcdoc`/`srcset`/事件/脚本样式/危险 URL 等必须与动态等价输入同样被拒绝或按同一策略处理，静态折叠不得绕过检查或把未检查字面量直接拼接输出；
  - 运行时动态片段直接写入端口（无中间整页字符串/每节点临时对象）；相邻静态/动态按正确边界合并，不改变 HTML 输出；动态/静态转义仍用共享规则；
  - 共享序列化规则确保静态折叠路径与纯运行时路径对同值输出逐字节一致；提供返回字符串与写端口（流式）API，端口 API 避免整页驻留分配；
  - 提供可观察证据（MIR/SSA/常量池/函数调用或分配计数）证明静态片段合并不是仅*口头上*折叠。
- **独立验收**（新增 `tests/unit/grace-view-perf.scm`、`tests/fixtures/grace-view-static/`）：
  - `folded-code-inspection`：对含多段相邻静态文本/标签的模板，`--emit=mir`/`--emit=ssa` 中静态字面量片段数量/大小显示为合并后的常量池条目（不出现逐片段运行时字符串拼接/逐字符 escaping 调用）；动态模板仍保留一次求值与正确转义；
  - `static-dynamic-same-safety-boundary`：构造静态字面量/动态同值的受限属性、危险 URL、`srcdoc`、`srcset`、事件/脚本样式、引号/标签文本；断言两条路径被同一分类规则拒绝或逐字节相同安全输出，静态折叠不能把字面量绕过检查；列出覆盖检查清单；
  - `byte-identical-corpus`：静态/动态/混合模板语料输出与 G5-1 基线逐字节一致（含空属性、转义、Unicode、void、嵌套、动态错误路径）；
  - `streaming-port-allocation`：写端口 API 渲染大静态页面/大量动态文本时，年轻代分配与峰值内存显著低于“先构造整页字符串再写出”（目标分配下降 ≥50%）；返回值 API 正确分配一次结果；
  - `order-once-preserved`：折叠未改变动态表达式求值顺序/次数，错误路径副作用与 G5-1 一致；
  - **[验收] 主指标/性能目标**：静态片段真正池化合并（MIR/SSA 证据）+ 静态/动态同安全规则逐字节一致为主指标；报告代表模板（头部、导航、表格行/列表、动态字段）相对 G5-1/等价 SXML 基线的渲染 p50/p95/倍率与年轻代分配（[Telemetry] 目标观察 ≥2× 与 −50%，不设统一硬门槛）；报告静态/动态比例、模板大小、字节输出校验和。
- **证据**：MIR/SSA/常量池证据、静态/动态安全边界矩阵、分配/吞吐基准 JSON、字节一致差分。

### G5-3 安全对抗验证、模糊测试与策略边界审计

- **依赖/入口**：G5-1（核心规则已在首个公开入口交付；本卡不复补未实现规则，若发现漏则修 G5-1 并加回归）；`tests/unit/grace-view-security.scm`、`tests/property/grace-view-escape.scm`、恶意夹具、独立 HTML 解析/转义 oracle。
- **交付**：
  - 对 G5-1 的完整规则表做系统性对抗验证：转义 oracle、属性/值引号逃逸、标签/属性名注入、URL 混淆语料（大小写、空白、控制字符、实体、编码、`javascript:`/`vbscript:`/危险 `data:`）、URL 列表/嵌入文档属性（`srcdoc`/`srcset` 拒绝策略）、事件/脚本/样式/`style` 动态上下文、raw 信任入口滥用、动态文本/属性组合注入；
  - 属性/fuzz 测试：随机生成文本/属性名/属性值/URL 输入，用独立 HTML 解析/分类器与转义 oracle 验证渲染结果不产生新标签/属性/危险协议/上下文突破；覆盖模板静态文本/属性与动态值；
  - 审计并文档化策略边界：哪些 HTML 元素/属性/上下文不在首版安全子集、如何报错、`raw` 信任范围、UI 适配层事件 prop 与 HTML 策略的差异；对新发现绕过补回 G5-1 测试与实现；
  - AOT/VM parity、错误路径副作用顺序；性能测量报告（非统一门槛）。
- **独立验收**：
  - `escape-oracle-property`：属性测试对随机/边界文本与属性值，新渲染转义与独立 oracle（冻结 sxml/专属 HTML escaper）逐字节一致或安全等价；属性始终带引号且无法闭合标签/属性；
  - `url-adversarial-matrix`：所有混淆/危险协议向量与静态/动态/raw 边界均被拒绝或按文档安全化；`srcdoc`/`srcset` 拒绝不因静态折叠/不同后端绕过；白名单 URL 与相对路径/Unicode 域名/编码正确；
  - `context-injection-no-bypass`：动态事件属性、`<script>`/`<style>`、动态 `style`、动态标签/属性名、raw 未信任使用在编译期/加载期均失败；显式信任入口只对文档声明范围原样输出、不泄漏到默认路径；错误位置/上下文诊断清晰；复用 `static-dynamic-error-timing-parity` 对 AOT/VM 错误时机做对抗语料回归（两端一致）；
  - `fuzz-no-xss`：随机/种子语料经独立 HTML 解析器验证不引入新标签/属性/危险协议；AOT/VM 输出一致；失败保存 seed/输入/最小 repro；
  - **[验收] 主指标/性能目标**：零漏判/零 XSS 绕过、策略边界与覆盖文档完整为主指标；报告含大量需转义字符的 1 MiB 动态文本/属性转义吞吐/分配相对逐字符基线的数据（观察值，不设统一 ≥2× 合并门槛）。
- **证据**：策略边界表、转义/URL/上下文/fuzz 测试输出、fuzz seed/repro、性能数据。

### G5-4 keyed 节点语义与 mynpl 适配层

- **依赖/入口**：G5-1（共享节点语法核心与 HTML 安全/属性分类边界；G5-3 对抗审计可并行，不作为适配核心的前置）；mynpl 适配层（在 mynpl 现有 `(npl ui sxml)`/`mount-vnode`/`ui-for` 边界上扩展或新增适配库，不复制 NPL 侧 HTML 序列化）、共享节点语法核心；NPL 与 mynpl 两端运行示例。
- **交付**：
  - mynpl 适配层将共用节点语法展开为现有 UI 类型（`mount-vnode`/`vnode`/场景节点/信号/`ui-for`），保留 reactive/事件 props 等 UI 语义（HTML 侧受限动态上下文策略与 UI 侧事件支持按后端参数化，共享核心语法/静态校验，不把 HTML 策略误套 UI 或反之）；
  - 定义 key 身份：固定比较规则（建议 `equal?` 于明确允许的标量键类型，如字符串/符号/精确数；非法键类型明确报错）、作用域为**同级兄弟节点**且同级 key 必须唯一（含混合 keyed/unkeyed 规则、空/动态列表规则）；`ui-for` 或 keyed 子节点重排复用 Owner/Scene Node/组件状态，仅移除/改变 key 的节点销毁并执行 cleanup；
  - 先有 HTML 与 UI 两端可运行示例（NPL HTML/SSR 示例 + mynpl headless/场景示例）再冻结共用节点语法；文档记录共用子集、后端差异（HTML void/安全 vs UI props/events）；
  - 跨仓库交付约定：mynpl 改动独立提交；NPL 侧通过 `MYNPL_ROOT`（默认 `../mynpl`，可配置绝对/相对路径）定位，`bench/grace/mynpl.rev` 固定记录的 mynpl commit SHA 为唯一验收基线（初始 pin `5ae236f19d453d52b3729652faca354b1c4e46297d7acf830acc3609d4e8240e`）；跨仓验收前检查 `git -C "$MYNPL_ROOT" rev-parse HEAD` 等于 pin 且工作树干净，拒绝本地未提交改动作为证据；mynpl PR 更新 pin 必须在 NPL PR 中同步提交 `mynpl.rev` 记录并评审。
- **独立验收**（mynpl 新增 `tests/unit/ui_view_adapter_test.scm`、`tests/unit/ui_view_keys_test.scm` 等；NPL 侧 `tests/unit/grace-view-shared.scm`；两端示例脚本；跨仓检查）： 
  - `adapter-mount-and-props`：共享节点语法在 mynpl 挂载为预期 node kind/props/text/children；静态属性只设一次、动态信号/公式/0 参 thunk 正确更新（复用现有 `ui_l1_test` 模式断言 `node-prop-ref`/节点树）；
  - `keyed-reorder-preserves-state`：同级重排/插入/删除只复用相同 key 的节点与 Owner/状态（用 `eq?` 节点身份和每项状态计数器/cleanup 计数器断言）；移除项 cleanup 一次、新 key 新建、未变化的 key 状态保留；
  - `key-identity-and-uniqueness`：同类型/值相等 key 按固定比较器冲突报错（重复 key 在初始/更新列表、动态生成列表都检测，报错明确指出父级/重复 key）；不同父级相同 key 允许；无 key 节点不碰撞；非法键类型/动态键改变时行为按文档（旧节点清理/new 创建）；
  - `shared-syntax-both-examples`：HTML 与 mynpl 两个真实示例均成功运行并产生预期输出/场景（提供测试命令）；共享子集变化需同时更新两端测试；HTML 侧安全/raw 规则在 NPL 测试通过，UI 侧事件 prop 合法通过；
  - `cross-repo-pin-and-clean-check`：跨仓验收使用 `MYNPL_ROOT`（默认 `../mynpl`）与 `bench/grace/mynpl.rev` pin；HEAD 不等于 pin 或工作树有未提交改动时测试明确失败（CI 不允许覆盖 pin；本地开发覆盖仅 dev 模式且标注非验收证据）；pin 提交上两个示例/适配测试可重复通过；不出现本机用户目录等机器绝对路径依赖（通过 `MYNPL_ROOT`/配置解析）；
  - `gc/owner-cleanup`：重排/卸载后 scene/owner 引用释放、GC 压力无泄漏；headless frame 可运行；
  - **[验收] 主指标/性能目标**：key 身份/同级唯一/重排状态与节点身份保留/双端示例可运行/适配语义正确为主指标；报告 1,000 个 keyed 行重排/更新场景相对“全部销毁重建”的节点创建数/耗时/倍率（[Telemetry] 目标观察 ≥2×，不作统一门槛）；适配层相对手写 `mount-vnode` 等价树开销报告目标 ≤5% 或给出解释；报告分配/节点数。
- **证据**：两端示例运行输出、key/所有权/清理测试、重排性能与身份复用证据、共享语法冻结文档（必须在两个真实消费者示例跑通后再冻结）。

---

## 8. Track 6：包能力声明和依赖审计（G6）

> 入口：`apps/npl/{manifest,resolve,commands,main}.scm`、`lib/scheme/internal/frontend/package-meta.scm`（共享字段语义/平台条件）、`package.meta`/`package.lock` 读取路径；默认只读、旧包可读。`caps` 条件语法采用可逆默认（§10：RFC 示例 + 现有 `pkg-eval-feature-expr`/条件作用域复用），不阻塞开工；必须满足 RFC 例子 `(caps (fs.read net native-ffi))`、显式空清单与平台条件双向一致。**按入口写明 schema 兼容性**：CLI（`apps/npl/manifest.scm` 的 `read-package` 及使用它的 `resolve/build/run/test/audit`）当前只接受 `schema-version 3`；共享前端 `package-meta.scm` 的 native 元数据路径（`pkg-active-native` 等）支持 schema 1/2/3，必须保留该现有行为，不把两者混为一个“都支持全部 schema”的承诺。

### G6-1 `package.meta` `caps` 共享解析与校验（按入口写明 schema 兼容）

- **交付**：
  - 在共享前端 `package-meta.scm` 实现可选 `caps` 字段语义（解析/平台条件求值/能力集合/诊断），`apps/npl/manifest.scm` 复用同一实现（或显式共享接口）而非第二套解析；共享字段语义/平台条件对两入口一致（同一 schema-3 manifest 的 caps 解析结果一致）；支持：
    - 未声明（字段缺失，状态 `undeclared`）与显式空清单（如 `(caps ())`，状态 `empty`，有效能力集合为空）严格区分；
    - RFC 示例 `(caps (fs.read net native-ffi))`；允许能力词汇至少覆盖 `fs.read`、`net`、`native-ffi`（完整白名单及未知/非法能力行为按可逆默认：未知/非法/错误类型/重复均明确错误并指向字段/位置）；
    - 平台条件：与现有 `(when (feature? ...))`/OS 条件求值复用同一 `pkg-eval-feature-expr`/条件作用域语义；CLI 与共享前端在当前平台得到相同有效能力清单与原始声明证据；
  - **schema 兼容矩阵（逐入口测试/文档）**：
    - CLI（`read-package` 路径）：只接受 `schema-version 3`；schema 1/2 继续按现状拒绝（错误行为不变）；schema-3 接受可选 `caps` 并按上校验；
    - 共享前端 native 元数据路径：继续支持 schema 1/2/3 的 `native` 元数据读取（旧包无 caps 可读）；`caps` 定义在 schema-version 3，若 schema 1/2 出现 `caps` 按固定清晰诊断处理（建议拒绝并说明 caps requires schema 3），不得静默忽略；同一 schema-3 caps 在 CLI 与共享前端结果/错误/平台条件一致；
  - schema-3 字段白名单更新（不误把 caps 当未知字段拒绝）；重复字段/重复能力/非法结构报错稳定；解析结果暴露原始声明与当前平台有效声明给 audit/warning。
- **独立验收**（新增 `tests/unit/grace-package-caps.scm`；CLI 测试用临时项目）： 
  - `absent-vs-empty`：旧包/无 caps 得到 `undeclared`；`(caps ())` 得到 `empty` 且有效集合为空；两者在 API/CLI/audit 输出可区分；
  - `valid-declaration`：RFC 示例解析为能力列表；多个有效声明/顺序保持；能力 `fs.read`/`net`/`native-ffi` 正确；schema-3 校验接受 caps；
  - `invalid-and-duplicate`：非法能力名、重复能力、非列表/字符串替代 symbol、空参数形式错误、重复 `caps` 字段、在错误 schema 等按默认规则报错，错误稳定含路径/字段；不得静默忽略未知能力；
  - `platform-condition-parity`：含 `(when (feature? ...))` 或 OS 条件的声明在当前平台生效/不生效均与共享前端函数结果一致；同时测试「条件在当前平台为假」的分支（如 windows/darwin 互换）不会泄漏到有效能力；同一 schema-3 manifest 在 CLI 与共享前端结果完全一致；
  - `schema-matrix-per-entry`：CLI 接受 schema-3（含/不含 caps）、拒绝 schema-2（即使无 caps，保持现状）；共享前端可读取 schema-2 native 元数据且无 caps 不报错；schema-2 含 caps 得到固定错误/诊断且两入口一致（不静默忽略）；旧 schema-3 包无 caps 可读，既有 manifest/resolve 测试通过；
  - **[验收] 主指标/开销**：字段语义/平台条件/按入口 schema 矩阵/旧包兼容正确为主指标；解析/校验不调用外部进程；manifest 读取/校验热路径相对基线开销 <2%（微基准或构建 manifest 读取阶段）；报告时间。
- **证据**：字段语法/白名单/条件语义文档、schema 兼容矩阵与逐入口测试输出、共享前端与 CLI 一致性测试、错误诊断样例。

### G6-2 有效 `(native ...)` 未声明 `native-ffi` 的告警

- **依赖/交付**：G6-1；共享前端/CLI 诊断通道与调用方（`apps/npl/commands.scm`、`manifest/resolve`、`native` 相关命令），确保告警只发一次且不破坏 stdout/机器输出：
  - 当某包在当前平台存在**生效**的 `native` 声明（`(native ...)` 或平台激活部分），且其 `caps` 未在当前平台提供 `native-ffi`（包括未声明或显式空清单/条件后不含）时，发出稳定告警（含包名/路径/缺少能力/建议）；旧包仍可读/继续构建；
  - 平台未激活的 native 声明不告警；有效声明了 `native-ffi`（含条件在当前平台激活）不告警；告警不阻断退出码（默认策略）且不重复刷屏（每次外层 CLI 命令每包一次；`npl` 调用 `nplc` 时不双重告警）；
  - 默认仍只是报告/告警，不引入安装门禁/运行时强制（后续独立设计）。
- **独立验收**（新增 `tests/unit/grace-package-warning.scm`，临时项目 + 包装 nplc 检测重复）： 
  - `warning-matrix`：无 caps+native → 告警；`(caps ())`+native → 告警；`(caps (net))`+native → 告警；`(caps (native-ffi))`+native → 无告警；conditional native 在非当前平台 → 无告警；conditional `native-ffi` 当前平台激活 → 无告警；
  - `emitted-once-and-no-build-spam`：`npl build/run/test` 仅每包告警一次（无内层 nplc 重复）；直接 `nplc --package-meta` 也按文档告警一次；exit code/构建结果不受影响；stdout 不混入告警（走 stderr）；机器可读 audit/JSON 输出仍可解析；
  - `old-package-still-builds`：带 native 的无 caps 旧夹具告警后仍成功构建/运行；修复声明后告警消失；
  - `audit-diagnostic-mapping`：同样条件在 audit 报告中有对应稳定诊断码/证据；诊断文本路径/字段完整；
  - **[验收] 开销**：判定不执行 cmake/pkg-config/构建脚本；告警逻辑对 manifest 读取增加 <1 ms/包（或 <2%），不改变无 native 项目的热路径；报告实测。
- **证据**：告警矩阵输出、一次性/退出码测试、旧包构建日志、开销微基准。

### G6-3 `npl audit` 只读依赖/能力/证据审计

- **依赖/入口**：G6-1/G6-2；`apps/npl/{commands,main,manifest,resolve}.scm`、共享前端/包解析复用；新增 audit 模块（NPL 优先）。
- **交付**：
  - 命令 `npl audit [--json] [--manifest PATH] [--verify-git] [--scan]`（选项最终定稿）；**默认严格只读且零外部进程**：复用已有解析的依赖树与锁文件、本地 path 依赖与 store checkout 元数据（若已存在），不 fetch、不写锁文件、不写缓存/store、默认不启动 git/cmake/ninja/cc/编译器/pkg-config 或运行构建脚本/依赖代码；缺失/坏锁或缺失依赖按契约报告 unresolved/错误，不自动解析安装；
  - **checkout 验证证据三态明确区分（不得混淆）**：
    1. `lock-recorded`：来自 `package.lock` 的坐标/精确 commit（仅锁文件证据，不证明本地存在或匹配）；
    2. `checkout-present`：本地 store checkout 路径存在（可按目录结构/`.git` 存在性检查，但不运行 git，不声称已验证提交内容）；
    3. `checkout-verified`：只有显式 `--verify-git`（复用现有 resolver 的只读 checkout 验证逻辑，允许只读调用 git `rev-parse`/`status` 等）时才填充，报告 `verified` / `mismatch` / `dirty` / `error` 及工具/命令证据；默认无该选项时输出 `verification: unverified` + 原因（process-free audit; 用 `--verify-git` 验证），**绝不把 present 当 verified**；
    - `--verify-git` 必须明确标注为可选外部验证模式，不改变默认零外部进程承诺；只读（不 fetch/checkout/reset/写 lock/store）；**现有 `verify-checkout`/Git 验证中的 status 调用必须使用 `git --no-optional-locks status --porcelain ...`（或等效 `GIT_OPTIONAL_LOCKS=0`）并只读 `rev-parse`**，避免普通 `git status` 刷新 `.git/index` 违反只读验收（若需兼容旧 git 无法识别该全局选项，明确报错/回退不写模式而非省略）；
  - 输出（人类可读 + `--json` 机器可读、稳定 schema/版本、稳定排序）包含按物理路径去重的各包：
    - 身份：name/version/manifest path、依赖关系与状态；
    - 能力声明：未声明 / 显式空 / 原始声明 / 当前平台有效能力 / 平台条件与生效依据；
    - native/链接证据：当前与各平台 `native` 声明、static/shared prebuilt 路径、`system-libs`、`link-flags`/`lib-dirs`、`pkg-config` 名称（仅列出不执行）、缺失/未解析文件/条目；
    - 依赖关系：依赖边（path/export/github/lock pin 证据）、去重与冲突/循环报告；Git 依赖分别列出上述三态证据及来源；
    - 证据来源：每项标注来自 `package.meta` 字段/子句、`package.lock` 条目、本地 checkout 存在性/显式验证结果、或源码扫描（G6-4）；稳定诊断码（如 native 缺 native-ffi、unresolved native path、undeclared/empty caps、unverified checkout 等）；
  - 默认退出语义写入文档并测试（建议审计完成 exit 0，发现错误级不可解析输入非零；可提供 `--strict` 将告警转非零；不改变默认构建）。
- **独立验收**（新增 `tests/unit/grace-audit.scm`，临时多包项目 + 包装外部工具 + 真实本地 Git store 夹具）： 
  - `graph-dedupe-and-edges`：菱形/重复路径依赖/可见库去重按物理路径唯一；依赖边/export 可见性正确；缺失锁/缺失路径/Git store 缺失报告 unresolved 而非网络访问；`--json` schema 可被 `(npl json)` 解析且重复运行字节稳定（排序/路径规范化）；
  - `caps-and-native-evidence`：旧包/undeclared/empty/有效能力/平台条件（当前生效/不生效）输出准确；static 与 shared prebuilt、system libs、pkg-config 名称、缺失 native 文件标注 unresolved；每条证据来源可追溯；
  - `read-only-no-execution-default`：运行前记录 lock 文件/mtime/字节、store、项目树、NPL_HOME/cache 快照；在 PATH 放入伪造 `cmake`/`ninja`/`cc`/`pkg-config`/`git`/`nplc` 脚本写 sentinel 并退出 1；项目内含 CMake build 脚本/依赖 Scheme 顶层副作用写 sentinel；默认 `npl audit` 后断言 sentinel 不存在、lock/store/cache 未变、0 个子进程；只读文件系统下 audit 仍可工作；
  - `git-store-evidence-states-real-fixture`：在测试临时 `NPL_HOME/store/git/github.com/...` 创建**真实本地 Git 仓库**并放入锁文件记录的精确 commit（`git init`/commit/checkout 由测试设置）；默认 audit 断言：lock-recorded commit 正确、checkout-present=true、verification=`unverified`（无 git 调用、sentinel 未触发）；删除/改名 checkout 目录后 present=false/unresolved；显式 `--verify-git` 对匹配 checkout 报 `verified`，篡改工作树/错误 commit 报 `dirty`/`mismatch`（并记录证据）；**在默认与 `--verify-git` 前后记录 `.git/index` 的字节内容/哈希与 mtime/stat，断言均不变**（验证 status 使用 `--no-optional-locks`/不刷新索引；若实现普通 `git status` 刷新了 index 则本测试失败）；默认与 `--verify-git` 均不修改 lock/store（只读断言）；`--verify-git` 中 git 不可用/失败报告 unresolved/error 不崩溃；
  - `diagnostics-and-exit`：malformed caps/manifest/lock 报稳定诊断非零；native 缺 native-ffi 与 G6-2 一致；`--json` 时 stdout 纯 JSON、诊断到 stderr（或按固定 schema 字段）；`--strict` 行为按文档；
  - **[验收] 主指标/性能目标**：默认 0 外部进程、三态证据准确、只读/诊断覆盖完整为主指标；报告合成 200 包本地依赖树审计的绝对 p95/内存与 0 构建/查询子进程计数（CI 阈值来自实测基线，不强制与外部参考比统一倍率）；`--verify-git` 另列耗时与进程证据。
- **证据**：JSON/人类输出样例、三态 Git 证据夹具测试日志、只读 sentinel 测试日志、200 包耗时/进程计数。

### G6-4 `npl audit --scan` 源码声明扫描与覆盖标注

- **依赖/入口**：G6-3；新增原始源码扫描器（NPL 优先，按库/工具/测试声明等包内文件范围，含可解析的 `include`），复用词法/原始读取能力但**不展开宏、不编译、不执行**、不启动编译器子进程。
- **交付**：
  - 可选 `--scan` 扫描包源码中 `define-c-function`、`define-c-primitive` 等 C/FFI 声明，报告文件、位置（行/列或稳定定位）、声明类型/名称，作为 `native-ffi` 能力证据；
  - 正确处理注释/字符串/`#;` datum comment/`quote` 等（不把纯文本误报为声明），识别 `(begin ...)` 等静态可见位置；对通过 include/macro 生成/条件读取/动态加载无法确定的情况明确标记未解析（`unresolved`）与扫描覆盖范围（扫描/跳过/解析失败文件数、缺失 include、宏未展开的覆盖声明），不得把“未直接看到”输出为“干净”；
  - **未解析项有界且可归因（避免合法仓库全量告警噪音）**：可解析的 `include` 递归扫描，不因使用 include 就列 unresolved；真正缺失/循环/不可解析 include 每文件/每原因归因；语法错误/不可读文件按文件报告；动态 `load`/`eval` 等运行时入口按出现位置去重；无法静态展开的宏/生成声明以**文件/宏定义或包级 coverage gap** 汇总（含受影响调用计数/样本位置），不得为每个宏调用点生成重复 unresolved；每条 unresolved 必须含类别（`missing-include`/`syntax-error`/`macro-unexpanded`/`dynamic-load`/`unreadable` 等）、位置或范围、证据；去重/聚合后报告 `scan.complete=false` 与按类别计数；不得为降噪隐藏真实缺口；
  - 扫描结果与 caps 声明/audit 证据整合（声明缺失但有源码 FFI 证据时报告事实与差异，不自动修改包）；默认 `--scan` 关闭时零扫描开销；扫描严格只读不运行代码。
- **独立验收**（新增 `tests/unit/grace-audit-scan.scm`；夹具含多文件/注释/字符串/macro/include/语法错误）： 
  - `direct-declarations-and-false-positives`：直接/`begin` 内声明被准确报告（文件/位置/名称）；注释、字符串、`#;` 注释、quote 数据中的伪声明不误报；`define-c-function`/`define-c-primitive` 两类均覆盖；清理/重复扫描结果稳定排序；
  - `unresolved-and-coverage`：缺失 include、语法错误文件、宏生成的声明/无法确定展开的顶层形式、动态 `load`/`eval` 等被标为 unresolved/覆盖缺口，报告明确未覆盖范围；一个文件解析失败不使整个审计崩溃，且不把未解析当无能力证明；
  - `unresolved-bounded-attribution`：夹具含多层可解析 include（不得误报 unresolved）与 1000 次调用同一宏包装器/生成式声明的文件；断言 unresolved 每条都有类别/位置或范围/证据，`missing-include`/`syntax-error`/`dynamic-load` 等按类别计数准确；重复宏调用聚合为有界条目（文件/宏级 gap + 调用计数/样本，不产生 1000 条重复噪音；具体上限与结构按文档固定并在测试断言）；`scan.complete=false` 且摘要按类别/文件可解释；不得通过丢弃 unresolved 噪声而隐藏真实语法错误/缺失 include；
  - `read-only-and-no-execution`：扫描含顶层副作用/宏的夹具不会执行代码（sentinel 不创建），不调用 nplc/编译器（包装 sentinel），lock/store 不变；只读目录可运行；
  - **[验收] 主指标/性能目标**：声明/误报/未解析/覆盖标注准确、0 编译器/外部调用且不执行代码为主指标；报告 100 个源文件（合计约数 MB）原始扫描的绝对耗时/吞吐及相对编译器展开/deps 参考流程的[Telemetry] 观察倍率（目标观察 ≥2×，不作统一门槛）；不启用 `--scan` 时 `npl audit` 不增加扫描开销；扫描内存有界；报告文件/声明/未解析统计。
- **证据**：扫描结果/覆盖 JSON、误报/未解析/只读测试输出、性能数据。

---

## 9. Phase 0–3 出口与端到端验收（G7）

> 这四项是**阶段/发布门禁**，不是重复的实现任务；每项可独立在其前置条目完成后运行验收脚本并产出报告。它们负责把单项收益汇总到 RFC 的端到端目标与 200× 研究口径，并记录未达标剩余开销。每份 G7 报告必须分别输出两个布尔字段：`experiment_complete`（对照、固定输入、命令、原始数据、分项成本/分解齐全）与 `target_met`（RFC 数值/200× 目标是否达到）。**未达 200× 但 `experiment_complete=true` 的有效实验有明确决策价值，可满足阶段实验出口并指导下一轮；不得把 `target_met` 写成 true。** 研究/可选卡（G1-8、G1-9、G1-11、G2-6、G3-7、G3-8、G4.1-4、G4.3-1）以可复现实验 + 明确 go/no-go + 默认不变满足其依赖。

### G7-1 原生构建端到端出口与 200× 实验报告

- **依赖/入口**：G0-7 冻结基线、G1-1..G1-7（G1-8/9 为独立研究/可选，若未达收益提交 no-go 报告即可，不阻塞本出口）；`tools/bench_grace.py build --check`、G0-7 冻结的固定 50+ 与 500+ 模块项目、`docs/grace-results/build.md`。
- **验收命令/断言**：
  - 50+ 模块热缓存无改动：从启动 CLI 到应用开始（定义计时边界为 `npl run` 进程起点到子应用打印 ready/首条输出前的可控标记，文档固定）p95 ≤30 ms；阶段 trace 证明 scan/module/entry/link 均跳过或命中且编译/链接子进程数为 0（全链路零进程只在此验收，不在单卡 G1-4）；
  - 仅函数体变更且调用方编译摘要稳定：p95 ≤100 ms；模块重编译数 =1、下游重编译数 =0、入口编译命中、链接按真实输入变化重链；行为与独立冷构建一致；
  - 接口/宏/内联模板变更：受影响下游重编译数量精确、无关模块 0；链接输入变化必重链；同路径替换/构建中输入变化 TOCTOU/损坏/清理/共享部署故障/用户编辑输出等 G1-4/6 验收在端到端场景通过；
  - 冷构建、无改动、单函数体改动、接口改动分别报告受影响范围/计数/成本；500 模块重复；固定基准集的 200× 研究目标拆分为分项指标与端到端倍率；`experiment_complete` 与 `target_met` 分列，未达则公开剩余开销与下一实验；
  - 平台：macOS arm64 与 Linux x86_64 代表性运行；Linux aarch64 兼容性（正确性与可重复性）；原始 JSON 与报告发布。
- **证据**：`build.md`（含 `experiment_complete`/`target_met`）、原始 JSON、CI 阈值与完整命令。

### G7-2 JSON 端到端出口与 200× 实验报告

- **依赖**：G0-7 冻结基线、G4.1-1..4（G4.1-4 为研究/可选，按 G0-7 对照提交可复现实验 + go/no-go/默认不变即可满足依赖）；`tools/bench_grace.py json --check`、G0-7 冻结的 10/100 MiB 语料/查询集合、`docs/grace-results/json.md`。
- **验收**：10/100 MiB 完整物化吞吐 ≥2× 基线、年轻代分配下降 ≥50%（`target_met` 按此与 200× 分列）；相同返回表示/验证/错误语义差分通过；一次性校验/选择性查询、重复查询（现有物化后访问、等价预建索引、磁带跳转/结构索引/路径计划，使用 G0-7 冻结的查询次数/访问比例，含首轮索引构建与回本查询数）数据齐全；分项报告读入、扫描、解码、结果分配、GC、RSS、冷/热 p50/p95；完整物化 200× 研究目标与重复小比例字段查询挑战各自报告 `experiment_complete`/`target_met`；默认 API 行为仅在数据支持时变更并给证据；跨平台。
- **证据**：`json.md`（含两个布尔字段）与原始数据、差分/错误测试摘要、策略/回本分析。

### G7-3 可控并发端到端、重放与 200× 分项报告

- **依赖**：G0-7 冻结基线、G3-1..G3-9；其中 G3-7（批量探索/缩减）与 G3-8（外部事件契约/可选原型）以可复现 no-go/边界评估报告 + 默认不变满足依赖，不阻塞本出口；`tools/bench_grace.py scheduler --check`、G0-7 冻结的场景/基线、`docs/grace-results/scheduler.md`。
- **验收**：
  - 固定构建与输入，同一 seed 连跑 100 次（含同时到达 join/取消/超时场景）轨迹与失败点完全一致；已知顺序错误由不同 seed 探索触发并通过 token/`NPL_DET_SEED` 复原；外部事件边界文档/原型按 G3-8 决策（若 no-go 则记录边界）；
  - 含虚拟 `sleep 60s` 用例进程内 p95 ≤10 ms；虚拟长等待与原本无等待套件分开报告 wall/p95、调度数/失败数；有真实等待与无等待场景分别对比 G0-7 冻结基线，后者额外比较相同时限内探索的调度数与命中失败数；
  - 相同逻辑场景测试套件端到端争取 200×（报告实测分项：进程启动、调度、虚拟时间推进、重放/探索成本；`experiment_complete` 与 `target_met` 分列，未达 200× 仍可完成实验出口）；默认生产多 carrier 路径无回退（并发压力套件通过）；不损失功能（清理/异常/取消测试全通过）；跨平台/兼容性。
- **证据**：`scheduler.md`（含两个布尔字段）、轨迹/token 样例、长等待 vs 无等待分项 JSON。

### G7-4 跨平台基准矩阵、CI 阈值与阶段总报告

- **依赖**：G0-7 冻结基线、全部任务/阶段出口；研究/可选卡 G1-8、G1-9、G1-11、G2-6、G3-7、G3-8、G4.1-4、G4.3-1 未达目标但提交可复现实验 + 明确 no-go + 默认不变时视为满足依赖；`tools/check-grace.scm`（或统一脚本）串联最小验收；`docs/grace-results/README.md` 汇总。
- **验收**：
  - 冻结基线提交、语料、用户可观察语义、计时边界与工具链；macOS arm64、Linux x86_64 跑代表性基准，Linux aarch64 验证兼容；报告冷/热 p50/p95、绝对值、倍率、峰值内存与关键计数器；
  - MIR（G2-8）、哈希表（G4.2-3）按 RFC 指标记录 `experiment_complete`/`target_met`，THP（G4.3-1）按平台/映射类型记录实验与 no-go；不隐藏失败用例/退化；CI 性能阈值来自可重复实测基线并含噪声余量；
  - 全部新增/现有测试、`tools/ast-grep/lint.sh`、完整 `tools/run-tests.scm --skip-current-fixed-point`（及固定点/完整 gate 按项目要求）通过；每个增量有最小验收记录；
  - 若某 200× 或单卡主指标/目标未达：保留目标和口径，公开剩余开销、分项成本与下一项实验；`target_met=false` 不得写成达标，但 `experiment_complete=true` 的有效实验可支持下一轮并满足阶段实验出口；
  - 阶段出口对照 §0/RFC：Phase 0 基线/计数器；Phase 1 最终产物缓存+编译依赖摘要+小范围 parity+声明式 audit；Phase 2 快速扫描/入口缓存/模块 affected/DBM/JSON/哈希/THP 实验/调度原型；Phase 3 调度重放/探索/HTML+mynpl/扩大 parity+affected/三类 200× 报告。
- **证据**：总报告（含逐项 `experiment_complete`/`target_met` 表）、CI 日志、原始结果归档、未达标项与下一步行动清单。

### 实施顺序建议（与 RFC 阶段对应）

1. **Phase 0**：G0-1 最小脚手架 → G0-2/3/4/5/6（并行负责各自 suite 基线）→ G0-7 汇总冻结完整基线与 200× 对照；后续每条都引用 G0-7 冻结清单。
2. **Phase 1 可验证基础设施**：G1-1/G1-2/G1-4/G1-5/G1-6（最终产物缓存与摘要核心，其中 G1-3 随入口拆分尽早做）、G4.4-1/2（小范围 parity）、G6-1/G6-2/G6-3（声明与 audit）；先交付可证伪的命中/失效与只读/一致性，不做默认变更。
3. **Phase 2 性能与规模**：G1-3/G1-7/G1-10、G2-1..G2-8、G4.1-1..G4.1-3、G4.2-1..G4.2-3、G4.3-1，同时 G3-1..G3-3 原型并验证单 carrier 可行性；G3-4..G3-6 视原型结果推进；每项独立验收，G7-1/G7-2 数据随之形成。
4. **Phase 3 调度探索与生态**：G3-4..G3-9（含 G3-7/G3-8 实验）、G5-1..G5-4（HTML 与 mynpl 适配、双示例后冻结语法）、G1-11（函数级 affected 探索）、G4.1-4 深入（查询/索引策略）、扩大 parity；G7-3/G7-4 发布三类 200× 及分项结果。

---

## 10. 可逆默认与仅需升级决策的事项（当前无阻塞拍板项）

以下事项均按可逆默认推进，并在实现/测试中冻结；只有最后列出的三类升级需要在原型数据与具体选项齐备后再请决策。共享 View 语法必须等 HTML 与 mynpl 两个真实消费者示例都跑通再冻结（不是现在冻结）。

1. **`npl test --affected` 默认**：变更集默认 Git 对比 `HEAD`（含未跟踪）+ `--base REV` + `--changed PATH`；非 Git 且无 `--changed` 明确报错。**Git 空 diff 不等于无输入变化**（被 `.gitignore` 忽略的运行时输入变化仍可能是空 diff）：只有能确认变更集覆盖测试输入（检查 ignored/untracked 或输入清单/快照确认）时才可跳过 `dynamic-input` 候选；否则默认入口即使 Git 空集也必须运行/选中动态读取候选或扩大。零选中仅允许确认无输入变化，或改动全部命中**项目显式声明的非输入清单/规则**且无未覆盖动态候选；不得按 `.git`/`build`/`cache` 等目录名自动忽略。任何项目内未知/数据文件、以及测试运行时读取/`load`/`eval` 的未解析输入，都使对应测试进入保守候选/扩大为全部测试（包括读取已知源码或 ignored 文件的非 import 测试）；原因默认稳定输出到 stderr（或 `--json` 可机器读取），0 选中退出 0 并提示 `affected: 0 tests selected`。
2. **View DSL 默认**：工作语法用 SXML 风格 `(tag (@ (attr value) ...) child ...)`；建议库 `(npl view)`，导出首版安全子集与 `render-html`/端口写入 API；首版拒绝 `srcdoc`/`srcset`（后续随完整解析/策略逐项开放）；事件/脚本样式/动态 `style` 等受限上下文按 G5-1 展开期拒绝；`raw` 仅显式信任入口；key 默认限标量且用 `equal?`、同级唯一。共享节点语法在 HTML/SSR 与 mynpl 两个真实示例通过后冻结并记录文档。
3. **`caps` 与 `audit` 默认**：能力词表首版为 `fs.read`/`net`/`native-ffi` 白名单，未知/重复/非法报错；平台条件复用现有 `pkg-eval-feature-expr`/`when` 作用域；schema 矩阵按入口分别为 CLI 仅 schema 3、共享前端 native 元数据 schema 1/2/3，`caps` 仅 schema 3；`npl audit` 默认严格只读/零外部进程、完成即退出 0（不可解析输入非零），`--strict` 可选将告警转非零；Git 证据按 `lock-recorded`/`checkout-present`/`checkout-verified` 三态，仅 `--verify-git` 显式外部验证才可标 verified。能力声明只报告/告警，不升级为强制门禁。
4. **确定性调度器默认**：API 放 `(npl thread virtual)` 的 `(with-deterministic-scheduler seed thunk)`，最小清理契约随 API 交付；嵌套默认明确拒绝并保持外层完好；wall/UTC 建议固定基点+虚拟偏移（读取真实墙钟不影响调度），monotonic 随虚拟时间前进；`sleep 60s` 验收按“进程内 p95 ≤10 ms”并单列进程启动成本；FFI 采用显式白名单/受准边界（不自动分析任意 C），未获准阻塞操作明确报错；重放令牌/`NPL_DET_SEED` 按 G3-6；外部事件默认拒绝，原型默认关闭。
5. **parity 默认**：经典 fixtures 沿用现有独立 expected/Guile 契约（预期非零匹配即各端通过，编译/加载失败独立失败）；项目测试要求各端自身通过且输出可比，普通测试任何一端失败都判失败；构建失败/加载失败/测试失败/不匹配分开报告；首批稳定 fixtures 与排除表按 G4.4-2，Guile oracle 保持可选。
6. **研究/可选条目默认**：快速链接器、持久构建进程、函数级 affected、DBM 策略、批量探索、外部事件扩展、JSON 惰性视图/索引实验、THP 均默认关闭/显式 opt-in；以可复现实验 + 明确 no-go + 默认不变即可满足依赖，不共用统一默认启用门槛；200× 只作为 G7 研究目标，G0-7 冻结固定对照（50+/500+ 模块、10/100 MiB JSON 物化与重复查询现有路径/等价预建索引/查询次数、调度器长等待/无等待场景），G7 分别记录 `experiment_complete` 与 `target_met`；未达目标的完整实验可指导下一轮，不得标 `target_met=true`。
7. **性能/平台测量默认**：每卡保留自身主指标（调用次数、检查执行数、分配/内存、诊断覆盖、关闭模式额外开销等），RFC 明确数字只作对应轨道门槛，不做统一每卡 ≥2× 合并门槛；JSON/哈希等同时报告峰值 RSS 与运行时 live/alloc 字节并固定主口径；平台矩阵 macOS arm64、Linux x86_64 代表性基准 + Linux aarch64 兼容 gate；CI 阈值取自可重复实测基线。

**仅以下升级需先提供原型数据与具体选项再请决策**（在此之前不改变默认）：

- 改变默认构建工作流（例如把持久构建进程、快速链接器、默认共享 runtime/新的缓存目录策略设为默认）；
- 扩大真实外部事件的重放范围（把 G3-8 从默认拒绝/独立原型扩展为默认重放契约或记录真实 I/O/线程/FFI 事件）；
- 把包能力声明从报告/告警升级为安装门禁或运行时强制，以及相应存量迁移与执行边界。

