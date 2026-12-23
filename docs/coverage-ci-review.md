# NPL 主分支审查与改进计划

范围为 89b494af1956657b85551a445342d98deddec990 到 f54af70522cdae9fe2ceb0a47685b606bbfa4c44 的 master，含 10 个 first-parent 提交和 195 个变更文件。覆盖率及 CI 时序取自同一提交。工作区中已删的 npl-pkg-demo 仍有一条历史 inventory 记录，CI 测试没有目录引用，文档里还有两处示例。 [Actions 50653942737](https://github.com/kimmywork/npl/actions/runs/50653942737) · `coverage/repository-coverage/summary.json` · `coverage/reports/index.html` · [明细 CSV](coverage-below-80.csv)

## 覆盖缺口

| 范围 | 有指标文件 | 行 | 分支 | 条件 | 低于 80% 的文件数（行 / 分支 / 条件） |
| --- | ---: | ---: | ---: | ---: | ---: |
| 仓库 | 286 | 39,059/45,739 · 85.40% | 15,490/21,881 · 70.79% | 23,126/33,178 · 69.70% | 64 / 172 / 180 |
| lib/ | 236 | 34,669/40,016 · 86.64% | 14,247/19,576 · 72.78% | 21,323/29,618 · 71.99% | 43 / 134 / 141 |
| lib/npl/ | 165 | 25,686/29,510 | 9,937/13,700 | 15,214/21,200 | 29 / 100 / 105 |
| lib/scheme/ | 71 | 8,983/10,506 | 4,310/5,876 | 6,109/8,418 | 14 / 34 / 36 |

CSV 列出任一非空指标低于 80% 的 189 个文件及 121 个无 map 的文件，其中 105 个无 map 文件在 lib/。已注册的 12 个零命中文件都在 lib/ 外，包含 lint 和 Rainbow CLI。HTML 来自同一份 LCOV，页面提供行覆盖，函数分母为零。62 个无 map 的 SRFI 文件应先查清 re-export、纯宏和可执行代码，include-only SCM 需随所属库注册。现有探针只扫描缺失的 SLD。关键生产模块应有独立的 map 检查、CLI 入口检查和 C runtime 覆盖。 `coverage/repository-coverage/inventory.json` · `tools/ci/repository-coverage.py:103`

| 优先模块 | 行 / 分支 / 条件 | 建议 |
| --- | --- | --- |
| TLS | 73.22% / 55.67% / 53.85% | 内存 transport 测握手错误、分片、关闭与 EOF，保留真实 socket 冒烟。 |
| Custom port | 65.41% / 55.61% / 52.44% | 同步屏障下测 partial write、close 与 callback 交错、异常及同 stripe 不同端口。 |
| ORGASM 编译 / 优化 / 缓存 | 79.46% / 78.59% / 44.59% 行 | 对照 AOT、冷缓存、热缓存的结果、异常、可变绑定、continuation marks 和 probes，断言实际 cache hit。 |
| List search / fold、option、comparator、range | 46.69% / 61.49% / 52.27% / 65.89% / 73.37% 行 | 表驱动测空、单元素、多个输入长度、提前退出和非法边界，逐项核对 SRFI 别名入口。 |
| Syntax-primitives / syntax-eval / lexer | 59.83% / 72.78% / 83.51% 行 | 补卫生别名、评估器原语错误、非法 token、Unicode 和 span，原生编译与评估器共用 fixture。 |
| Binary / JSON | 84.60% / 87.34% 行 | 补溢出、截断、结束位置、非法字段、转义和深层嵌套的分支。 |
| Time / format | 73.86% / 68.52% 行 | 补跨日归一化、日期边界和 formatter 错误，固定 locale 和输入时间。 |
| PBT / random / random generator | 60.00% / 93.98% / 87.98% 行 | 补种子重放、状态隔离、界限与耗尽。后两者分支为 70.59% 和 66.92%。 |

## 复用与性能

- **PBT。** 每次生成走私有 LCG 与 modulo。奇数乘数和增量会使连续最低位交替，直接影响布尔采样。状态推进行约 20 万命中。为每次运行创建并初始化 (npl random) source，复用 bounded integer 和适用的 SRFI 194 生成器。保留 PBT 边界前缀、异常预期及失败样本输出。seed 序列会改变，应记录 replay 版本并验证同 seed 重现与并发隔离。拒绝取样和超大界限仍需直接测。 `lib/npl/test/property.sld:21` · `lib/npl/random.sld:169` · `lib/npl/random/generator.sld:67`
- **读取和编辑器扫描。** 源码 frontend、端口 reader、Rainbow 与 lint suppression 重复识别部分词法边界。Suppression 逐行扫描缺少块注释、跨行字符串和竖线标识符状态，可能误识别指令。提取字符分类和 token 边界，让严格解析与编辑器恢复各自处理错误。Suppression 直接消费行注释 token。共享 fixture 覆盖注释、转义、Unicode、恢复和 span。 `lib/scheme/internal/frontend/lexer.scm:314` · `lib/scheme/internal/reader/datum.scm:457` · `lib/npl/rainbow/lexer.scm:66` · `lib/npl/lint/suppress.scm:12`
- **构建调度。** CLI cache 与 compiler bundle 各实现 worker pool、错误传递和依赖波次。重复扫描剩余节点和线性成员查找，且每波起新线程。共用 NPL 有界 worker 与异常收尾，用入度和反向边维护 ready queue，将图遍历降到 O(V+E)，只在产物发表时稳定排序。以链、菱形、宽图、失败后全员 join 和 -j1/-jN 产物一致验收。 `apps/npl/cache.scm:184` · `lib/npl/compiler/driver/parallel.scm:22`
- **卫生绑定。** 查找比较行 386.09 亿 probe hits，分散在多个 shard。全局层已有名称索引，词法条目仍逐项扫描。先测步数和层命中，再给长词法层加索引。保存 shadowing、mark/source 和 definition-env 语义，以宏密集输入和 bootstrap 测 CPU、分配及 canonical SSA。 `lib/scheme/internal/frontend/syntax-bindings.scm:134`
- **MIR escape。** 参数列表扫描位置 20.87 亿 hits，每个候选 let 可重复遍历后缀做 use、escape 和 last-use 查询。在现有 pass 内按基本块计算可复用摘要，显式经过 join/capture 边界。用长链 scaling、栈分配和根释放语义验证收益。 `lib/npl/compiler/mir/escape.scm:663`
- **局部热源。** assq 同行约 24.34 亿 hits，98.6% 来自 Expect 1/2。用每 fixture 及非插桩调用栈定位调用方。字符集 interval 插入约 10.52 亿 hits，几乎全来自 Unit 1/4。对批量已排序区间评估线性合并，以逆序、重叠和 surrogate 边界验证。探针命中数受测试权重及每行的站点数影响，CPU 排序需实测。 `lib/scheme/list.scm:182` · `lib/npl/char-set.sld:126` · `runtime/profile-counts.c:348`

## 主分支风险

本地普通 nplc 成功完成编译器源码的 SSA 生成。内置采样未输出样本，macOS sample 也未能附加。因此上文热点按探针计数和可见算法成本排序，CPU 占比与提速仍待采样和对照实测。

| 优先级 | 源码发现 | 修复与验收 |
| --- | --- | --- |
| P1 | ORGASM 读缓存检查版本与 key 后接受解码 chunk，缺少完整结构和指令校验。VM 把 chunk 当作结构正确的内部数据执行，损坏缓存可能令进程崩溃。 | 共享 opcode 描述，校验嵌套常量、指令、跳转与操作数范围。拒绝的缓存按 miss 重新编译。测验证器及冷/热缓存语义。 `lib/scheme/internal/orgasm-cache.scm:255` · `runtime/orgasm_vm.c:635` |
| P1 | Custom port 只在回调正常返回时重新取得 stripe，底层操作会重排 lock stack。write 两个分支在 partial callback 结束后未重新检查关闭状态。 | 将 stripe 交接纳入明确的 unwind 协议，回调后校验端口与计数，覆盖并发关闭、异常和同 stripe 多端口。 `runtime/shared-lock.c:168` · `runtime/port_custom.c:131` |
| P1 | Bundle worker 异常可由 thread-join! 重新抛出并跳过剩余 join。临时目录与输出文件只有常规收尾，异常可留下半成品。 | 用 guard 记录首错并收齐已启动 worker。用 dynamic-wind 关闭资源，原子发表。覆盖 spawn、compile 和输出失败。 `lib/npl/compiler/driver/parallel.scm:22` · `lib/npl/compiler/driver/parallel.scm:230` |
| P2 | Scheme reader 解析一个 datum 会跨多次端口原语。安装 reader_state 有 stripe，后续解析和可变 directive state 缺少整次读取的所有权约束。 | 明确共享端口并发 read 契约，验证同一端口的两个读者与独立端口。 `lib/scheme/internal/reader/datum.scm:521` |
| P2 | 新增的 deferred collection 使 npl_gc_block_end 可在持锁、拥有 C buffer 或正在接管 native 结果时引入 safepoint 与 unwind。 | 审计每类 block-end 的锁和资源生命周期，测 STW、取消和 I/O 交错。其与 #81 的关系待定位。 `runtime/coordinator.c:393` · `runtime/shared-lock.c:119` |
| P2 | 全仓库门槛只计已映射站点，stage 或宽泛 source surface 有命中即可通过 inventory。 | 为关键生产模块声明注册和命中要求，并独立验证每类工作是否按计划执行。 `tools/ci/repository-coverage.py:115` |

审查按 #66 reader/primitive errors、#67 port、#68 GC/CPS、#69 workspace/分模块/seed、#70 VM/诊断、#72 MIR/QBE、#73 bitwise/opcache、#71 lint、#78 cache/并行及 exporter 接线、#79 profiling/CI 回查。修复重复出现的锁或异常清理模式时，需要配套 ast-grep 正反例及有时序断言的测试。ORGASM 的 C 与 Scheme 文件已达 1,582 与 1,056 行，适合沿验证、指令执行、编译器分析的现有边界拆开。

## #81 与 #76 精确 GC

后续的独立分模块、FFI unwind、精确槽扫描和 1 / 4 / 8 carrier 实测见 [Scheduler and precise GC baseline](scheduler-gc-baseline.md)。本节保留前一轮的审查记录，不能代替后续验收状态。

#81 第一份报告在 Apple Silicon carrier 的 GC mark 崩溃。第二份在主线程 npl_apply 后跳向异常地址，同时另一 carrier 在构造同类参数错误。GC slot visitor 没有 bytevector payload 扫描分支。先用 crash 对应 dylib UUID、dSYM 与反汇编解析 +1600。再核对 QBE root slots、continuation 与 FFI 返回值、vthread handoff、old-to-young 屏障。堆查找由候选地址回读 magic，npl_meta_object(meta) 与候选地址的相等检查在该计算下恒成立。独立对象起始位图可作为保守候选加强方案，需量化增加的分配与 GC 成本。 [#81](https://github.com/kimmywork/npl/issues/81) · `lib/scheme/primitives.scm:38` · `runtime/gc.c:92` · `runtime/alloc.c:246`

#76 本轮给现有 harness 增加了三个入口，分别验证逃逸闭包、跨库可变全局槽、已编译 Scheme 经 C 回调闭包。三项均检查对象内容、内部 pair 实际移动和根计数恢复。跨库用例在同一链接单元内，后续需验证独立编译模块和 FFI handle 的异常退出。缩小保守扫描范围前，先明确 C host attach、FFI 及 continuation 保存栈各自的扫描边界。老年代压缩和并行标记需要评估 pinned 对象、指针修正、mark work 和停顿。 [#76](https://github.com/kimmywork/npl/issues/76) · `tests/runtime/qbe_precise_gc_roots_test.c`

当前源码与锁定 seed 构建通过。GC stress 跑完 100 万次分配（1 次 full、54 次 minor）。1 和 4 carriers 的虚拟线程测试都通过 64 个生产模式线程。扩充后的 QBE 精确根套件共 13 项，在 NPL_GC_VERIFY=1 下通过。这些测试未重现 #81。

## #75 M:N 调度基线

macOS arm64，用当前构建的 virtual_thread_test、NPL_STATS=1 和 64 KiB nursery。每配置独立运行 5 次，包含 64 个生产模式线程、helper 和 poller 等待以及后台 full GC。表中 STW 两列为每次进程内最大值的中位数。

| Carriers | 进程耗时中位数 ms | STW 最大值中位数 µs | 停车等待最大值中位数 µs | 停车等待观察到的最大值 µs |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 61.0 | 1,361 | 1,280 | 1,340 |
| 2 | 52.6 | 1,407 | 1,301 | 2,372 |
| 4 | 58.0 | 1,336 | 1,296 | 4,588 |
| 8 | 64.8 | 1,815 | 1,764 | 4,342 |

每轮有 64 次 poller waits，vthread 负载的 cancel_requests 全为零。独立的 thread_lifecycle_test 有一次原生 cancellation，每轮最大延迟是 4、8、1、1、0 µs。现有计数对 helper queue wait、直接阻塞的 carrier 时间、虚拟线程 I/O 取消至恢复均缺少分布。建议用 virtual-thread-block! 与直接阻塞的同一受控 I/O 做对照，采集可运行任务等待和 STW 停车 p50/p95/p99。其次采集 helper 入队、开始、结束和 resumed 的时间戳，让 helper cap 与 offload 边界依据数据调整。该负载的数据不足以确定默认 carrier 数。 [#75](https://github.com/kimmywork/npl/issues/75) · `tests/runtime/virtual_thread_test.c:190` · `runtime/diag.c:168` · `tools/bench_threads.py`

线程 benchmark 新增三条共用负载，每次完成 32 个 10 ms 等待。helper cap 固定为 4，预热 1 次，计时 5 次。单 carrier 的直接等待、helper 和虚拟定时器中位数分别为 377.25、93.90、12.19 ms。四 carrier 的直接等待与 helper 分别为 97.24、96.31 ms。纯定时等待应走已有的 virtual-thread-sleep!，必须同步阻塞的工作在 carrier 饱和时可由 helper 承接。本轮保留默认调度参数，真实 I/O、取消延迟和 helper 占用分布仍需测量。 `tools/bench_threads.py:76` · `lib/npl/thread/virtual.sld:55`

## CI 关键路径与测试设计

| 运行或步骤 | 实测 |
| --- | ---: |
| 上一次主分支 CI 50625642819 | 7 分 29 秒 |
| 当前全程 / Linux gate 完成 | 14 分 59 秒 / 14 分 35 秒 |
| Build toolchain | 116 秒，含 seed 41 秒、构建 49 秒 |
| 最慢的 Coverage SDK（compiler） | 60 秒 |
| Expect 两个测试步骤 | 568 / 308 秒 |
| Unit & Property 四个测试步骤 | 563 / 285 / 358 / 276 秒 |
| Compiler contracts 测试步骤 | 313 秒 |
| Coverage merge/inventory | job 88 秒，主步骤 78 秒 |

[对照运行](https://github.com/kimmywork/npl/actions/runs/50625642819) · [当前运行](https://github.com/kimmywork/npl/actions/runs/50653942737)

1. **一起调整 Expect 和 Unit。** Expect 按下标轮转，control 113.9 秒、hash-tables 107.1 秒、web-data 98.0 秒都落在分片 1。复用 balanced-test-shard，按 75 个 fixture 实测重排，两片预计 437/440 秒，三片约各 292 秒。Unit 的 npli-readline-test 还无单独权重，顺序日志估约 127 秒，regexp-test 约 75 秒。记下 compile/run 分项，分别维护普通与插桩权重，合并 unit/property 的配额规划。两个瓶颈都要下调，单独调 Expect 会把关键路径交给 Unit 1/4。 `tools/run-tests.scm:98` · `tools/test-shards.sld:3` · [Unit 日志](https://github.com/kimmywork/npl/actions/runs/50653942737/job/156302499539)
2. **恢复 PR 分流。** coverage 直接取 upload，多数 job 的条件含 coverage 分支，使窄 PR 也等待完整 SDK 与 suites。普通 PR gate 运行影响集。完整报告留在 master 和定时任务，保留 profiler、runtime、compiler、bootstrap 变更的 PR 覆盖触发。用连续 10 次运行看 p50/p95，建议先以 PR gate p95 8 分钟、完整覆盖 p95 12 分钟为试行目标。 `tools/ci-changes.sld:148` · `.github/workflows/ci.yml:792`
3. **减少重复编译。** 比较 web-data 和 web property/unit 的断言，保留原生与 REPL 共同输入的差分检查，API 变体并入已编译的库级套件。保留 r5rs、control、hash-tables 里的独有 oracle 与边界。Contracts 与 stage1 盘点重复 SSA 生成，把独立需求留在现有入口，共享产物时仍将产物和断言放同一作业。删除测试前比较断言、后端与 probe 差集。 `lib/npl/test/expect.sld:126` · `.github/workflows/ci.yml:502`
4. **缩短 coverage 收尾。** 聚合仅依赖产出 shard 的 jobs，由 Linux gate 分别汇合 sanitizer、lint 和覆盖结果。按源码内容缓存静态 site map，测每进程 JSON 与计数原子操作的成本。保留阈值、分片合并、短路、hygiene 和 native/interpreted parity 的 profiler contracts。 `.github/workflows/ci.yml:792` · `tools/ci/coverage-inventory.sh:33`
5. **保留短 runtime 检查。** Sanitizers 约 78 秒且并行。增加短小的 macOS arm64、多 carrier、16 KiB page 和强制 GC 验证组合，长随机压力进定时任务。无需为 npl-pkg-demo 保留 CI 专用支持，文档示例随目录更换。 `.github/workflows/ci.yml:738` · [示例文档](guide/native-packages.md#L21)

## 后续 PR：在 #82 合并版本上复查

| 范围 | 本轮结论 |
| --- | --- |
| [#78](https://github.com/kimmywork/npl/pull/78) | 缓存清理参数校验、默认 cache home、独占临时文件原语、现有路径必须是目录、并行 smoke 的绝对 build 路径在当前基线已处理。构建编排仍有两个实现；本轮先修复 compiler bundle 的 worker 在失败时收齐再返回，不声称完成 CLI/bundle worker pool 合并或产物原子发表。 |
| [#79](https://github.com/kimmywork/npl/pull/79) | 缺失 profile map、绝对 `--source-dir`、报告 ignore root、profiled load 的脚本身份与错误转换已经有对应处理。本轮拆分全仓插桩和普通 SDK 构建，并按历史耗时重排 fixture，补上两个 unit 权重。覆盖率阈值不变。 |
| [#82 / #74](https://github.com/kimmywork/npl/pull/82#discussion_r4997736259) | 底层 status 入口不应在非法关键字描述上退出进程。新增 malformed / improper / cyclic 输入检查和回归，加固解析向量、完整参数描述和错误记录槽的 GC roots。文本和二进制 custom port 中，关闭后的短写不再调用回调。 |
| [#83](https://github.com/kimmywork/npl/pull/83) | 链接器现在接收独立的 rpath 参数，保留目录名中的逗号，并覆盖含逗号的动态交付目录。相对 package metadata 路径的锚点没有改动。 |
| [#84](https://github.com/kimmywork/npl/pull/84) | 本轮落实 CI 分流、测试分片和部分运行时检查。没有修改调度默认值；取消延迟、真实 I/O 的分布以及更广的精确扫描仍需要单独量测。 |
| [#86](https://github.com/kimmywork/npl/pull/86)、[#87](https://github.com/kimmywork/npl/pull/87)、[#88](https://github.com/kimmywork/npl/pull/88)、[#89](https://github.com/kimmywork/npl/pull/89) | 保留 VitePress 首页布局和一行安装方式，并把 custom port 的公开行为同时写入指南与 API 注释。 |

[#81](https://github.com/kimmywork/npl/issues/81) 仍未定位。新增的并发回归覆盖 8 个虚拟线程，每个执行 256 次可捕获的 bytevector 参数异常，并核对 irritant 身份及跨 yield 的 payload；CI 在 4 carriers 下跑 native 与 interpreter，初始 nursery 设为 4 KiB，后续仍可自适应。Linux 未重现报告的 Apple Silicon 崩溃，不能替代对应平台的 dSYM 符号化和复测。[#76](https://github.com/kimmywork/npl/issues/76) 的独立编译单元及宿主 FFI 精确扫描也不在本轮完成范围。

本地 GCC ASan 加 4 KiB 初始 nursery 时，启用 fake stack 的一次运行在保守栈扫描处失败；按现有 CI 设定关闭 `detect_stack_use_after_return` 后，同一 status harness 通过。这个观测不等于复现 #81，也没有扩展现有 sanitizer 的支持范围。

[#59](https://github.com/kimmywork/npl/issues/59) 缺少可定位到具体 case 的失败样本；分片和检查分层不等于修好 flaky test。[#63](https://github.com/kimmywork/npl/issues/63) 应用库和 [#80](https://github.com/kimmywork/npl/issues/80) formatter 不随本轮关闭。[#85](https://github.com/kimmywork/npl/issues/85) 新增同一 QBE 编译单元内的不可变字符串池；`tests/compiler-checks/p28/string-literal-pool.scm` 的同一宽字符串从 4 份 SSA 定义合为 1 份，可变副本仍然独立。跨模块和链接期去重仍未实现，也不据此推断原应用的链接时间改善。

Reader 后续把 SRFI 105 的花括号重排移到编译 frontend 与流式 reader 共用的 Scheme 实现，覆盖默认花括号内的递归邻接、带点列表、注释和循环 datum label。[Reader reference](reference/reader.md) 说明内置指令、运行时 readtable 和编译边界；[DAP 接入](reference/debug-adapter.md)、[QBE 路径](reference/architecture.md) 和[预编译与裁剪](guide/toolchain/toolchain.md) 仅描述本仓库可验证的实现。异步 I/O、工具链与 native packages 的公开说明已分别在架构、网络与工具链指南中。LLVM、Wasm 与 GUI 的设计未作为现行功能发布。

### CI 分片回算

按 [旧运行](https://github.com/kimmywork/npl/actions/runs/50653942737) 中 75 个 fixture 的起止日志回算，旧分片约为 569 / 307 秒，新分片约为 430 / 446 秒。不含排队、SDK 构建和 setup，不能当作新 CI 的实测耗时，也不代表 fixture 总 CPU 工作量降低。实际节省主要来自普通 PR 和每次推送不再构建、执行插桩 SDK，分片则缩短同批 fixture 的最长等待。

### Linux 调度与 GC 对照

在 2 vCPU 的 Linux x86-64 沙箱，以 `d237c5d` 和本轮源码的 GCC RelWithDebInfo 构建，各运行 5 次 `virtual_thread_test`。设置 `NPL_STATS=1`、`NPL_GC_NURSERY_BYTES=65536`，每组交错运行两版。下表均为中位数；停顿两列先取每个进程内的最大值再取中位数。

| Carriers | 进程耗时，基线 / 本轮（ms） | STW，基线 / 本轮（µs） | STW 停车等待，基线 / 本轮（µs） |
| ---: | ---: | ---: | ---: |
| 1 | 25 / 29 | 1108 / 1144 | 1062 / 1090 |
| 4 | 20 / 30 | 1136 / 1111 | 1062 / 1066 |
| 8 | 29 / 22 | 1395 / 1109 | 1280 / 1065 |

8 carriers 超过可用 CPU 数；1 carrier 的本轮样本也出现一次 73 ms STW 离群值，而同次最大停车等待约 1.1 ms。扫描字节数在重复间波动较大，不能据此调整默认值。该负载没有取消请求；另跑的 5 次 `thread_lifecycle_test` 每次有一次原生线程取消，计数器报告的最大延迟均为 1 µs，这不是虚拟线程 I/O 取消分布。

## #76 精确根与本地压力验收 {#76-精确根与压力-ci-验收}

[后续实现和测量](scheduler-gc-baseline.md#what-is-and-is-not-precise)覆盖逃逸闭包、独立编译的生产者／消费者全局槽、外部 pthread 分离后的全局槽寿命、以及 FFI handle 和 C → Scheme 回调。测试核对年轻代 pair 的地址确实改变且值保持正确；回调普通返回和异常退出均核对根／句柄计数，异常路径还核对存活的 handle scope。全局槽不再进入栈槽地址排序，保守扫描跳过的是明确注册的精确槽，不是整帧。

### 本地复测和历史结果

小 nursery、并发错误、多 carrier 和调度基准按需在 macOS 或 Colima 本地运行。Actions 运行常规验收。`NPL_GC_NURSERY_BYTES=4096` 设置可自适应的初始值，`NPL_GC_VERIFY=10` 每十次 GC 校验写屏障和悬垂引用。固定 4 KiB 的精确根、句柄及状态入口专项另设 `NPL_GC_NURSERY_FIXED=1`。 [本地测试命令](reference/testing.md#local-gc-and-scheduler-pressure-tests)

全量复测时，fixture 使用 Guile 执行差分对照。库检查可将元数据、重复定义、导出来源和自测分为独立进程。unit/property 可用四片，生成通用用例二进制时使用普通 GC 设置，执行时恢复压力设置，并分别记录编译与执行的耗时和状态。独立的 compiler 验收、toolchain、REPL 和 fixture 在压力配置下运行编译器。

[首次压力运行](https://github.com/kimmywork/npl/actions/runs/51236729457)中，35 个 fixture 因缺少 Guile 返回 127；库检查触发子进程看门狗；两个 unit/property 分片达到 job 总时限，其中 `compiler-driver` 也触发了子进程看门狗。固定 4 KiB 的 runtime 专项通过，但该次运行不是全量验收通过的证据。BIBOP 校验现在直接枚举分配位图中的活槽，避免逐个检查稀疏页中的空槽，仍检查相同的写屏障和悬垂引用；负向回归会故意绕过一次 pair 写屏障，然后用正常写入修复，验证两种状态均可区分。

库检查压力分片单独将 full-GC 最低阈值与 headroom 设为 4 MiB，避免临时索引数据晋升后长期占据老年代、反复接受全堆校验；nursery 初始值和校验频率没有降低，也不改运行时默认值。两 vCPU 本地观察中，使用默认 full-GC 阈值的元数据进程在约六分钟时仍在建索引，手动终止；使用 4 MiB 设置的运行约两分钟通过。这不是完整矩阵的耗时，也不是严格配对的性能基准。

### 仍需完成

- **关闭整帧保守扫描**：为编译器生成代码建立完整 safepoint root map 或等价证明，覆盖未注册活值、寄存器、挂起及复制的 continuation，以及 FFI／宿主栈边界。只有证明并复测后才可标记整帧为精确；未知 C 帧和安全性未证明的栈段继续保守扫描。
- **重跑验收**：在 macOS 或 Colima 跑全套压力分片，分别记录定向检查、全量压力和默认配置严格三代自举的结果。修改 GC 相关代码生成时须按 `--relay-codegen` 流程更新 seed，并重新执行严格三代检查。
- **性能实测**：整帧豁免实现后，对同一工作负载和配对构建收集 `NPL_STATS=1`，报告保守扫描字节数与 STW 暂停，补 4 核以上及 macOS 数据。现有数值只支持精确槽跳过，不是整帧改动的收益。老年代压缩和并行标记是可选的下一阶段，不是本次关闭条件。

### macOS 与 Colima 定向验收

macOS 15.5 arm64（10 个逻辑 CPU、16 KiB 页）和 Colima Linux arm64（4 vCPU）均通过固定 4 KiB 的 15 项 QBE 根槽测试、百万次分配、线程生命周期及 1／4／8 carrier 回归。独立编译的生产者在写入全局槽后抛出指定异常，消费者核对异常身份和根槽计数，再收集并核对嵌套 pair 实际搬迁和内容保持。两平台的 `check-separate-compilation` 均通过。macOS 普通配置的严格三代自举生成相同 SSA，SHA-256 与锁定的 `current` 一致。 [macOS 调度数据](scheduler-gc-baseline.md#macos-arm64-follow-up)

首次 macOS 小 nursery 验收通过了 11／18 组检查，按原始日志的退出码重新计数。toolchain 的 shared link 和临时文件清理检查失败，fixture 第 1、3 片分别出现 `control` 和 `web-data` 失败，四个 unit/property 分片共报告七个网络相关测试套件失败。

macOS 链接修复保留了共享运行库通过动态查找访问的可执行文件 TLS 槽，并让解释器在原生程序中通过 `dlsym` 查找的运行库符号保持可见。链接验收覆盖源文件直接链接及先编译对象再链接。临时目录检查识别 Xcode 的普通文件 `xcrun_db`。`web-data` 与 HTTP 边界单测显式直连自己的 loopback 服务器，避免继承宿主机的代理。Trailer 用例的服务器读完请求头后一次写出响应，客户端核对具体的解析上限错误。网络单测的 21 项在 4 KiB 初始 nursery 下通过了原生及解释执行。更新 seed 后，macOS 严格三代自举生成相同 SSA。

## #81 Apple Silicon 崩溃追踪

三份本机崩溃报告的 runtime UUID 均为 `7C666306-76F7-3550-8F4B-CC8031890FD0`，与保留的 `f54af70` 发布版一致。按镜像偏移核对 arm64 指令得到三个故障点。

| 报告 | 指令证据 |
| --- | --- |
| GC mark | `0x1514c` 是 `ldr x0, [x8]`。返回地址 `0x14ea0` 对应闭包环境访客返回，随后用 `capture_count` 计算 `captures[capture_count]`。故障地址超出闭包。PNG 魔数在故障指令执行前已经位于 `x0`。 |
| 主线程 SIGBUS | `npl_apply + 560` 是调用 `run_trampoline` 的返回位置。异常 PC 为 `0x3c1a00003c1a`，报告保留的现场不足以辨别 trampoline 内的具体转移位置。 |
| 内存输出扩容 | 新发现的 `11:09` 报告在 `alloc_under_lock` 调用的 `__bzero` 里触及映射边界。请求为 `0x400010` 字节，调用链经过 `port_write_bytes` 和 `make-bytevector`。 |

扩展 `concurrent-bytevector-errors.scm` 后，本机在并发二进制文件 I/O 和可捕获参数错误下复现了数据校验失败、`raise: invalid handler chain`，以及 young-region 元数据被填充值 `0x2a` 覆盖。`read-bytevector` 把新分配字节向量的内部地址交给 I/O，其他 carrier 此时可触发 GC，而内部地址不能保活宿主对象。三个字节向量 I/O 入口现在用已有的 scoped handle 保留宿主对象，覆盖扩容和阻塞边界。修复后的 PNG 回归在 macOS 与 Colima 的 1／4／8 carrier 上通过原生及解释执行。原应用的三份报告尚未通过重放确认属于同一根因。 [#81](https://github.com/kimmywork/npl/issues/81)
