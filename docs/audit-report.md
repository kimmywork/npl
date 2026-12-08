# NPL 全仓库代码质量与实现诚信度审计报告及修复进度

> 审计范围：`src/compiler/`（Reader、前端、后端、Driver）、`src/evaluator/`、`src/repl/`、`lib/scheme/`、`lib/npl/`、`lib/srfi/`、`runtime/`、`tools/`、`tests/`、`.github/workflows/` 及 `AGENTS.md` / `docs/`。  
> 状态说明：`[x]` 已修复并通过验证；`[ ]` 待修复 / 进行中。

## 总体进度概览

| 阶段 | 说明 | 当前状态 |
|---|---|---|
| **P0 — 立即止血** | 假门禁、锁死 Bug 测试、C 代码注入、GC/STW/线程/内存安全（含二次审计新增 P0） | **100% 已完成** |
| **P1 — 消除假实现与分裂** | 后端 NaN/`*`/静态闭包/CPS 参数校验、`eval` 直接转换、SRFI/标准库硬伤、双 Reader 收敛、宏卫生与状态保护 | **100% 已完成** |
| **P2 — 性能与并发架构** | $O(N^2)$ 算法、CPS 指数膨胀、Minor GC 符号/关键字表扫描、编译器哈希表、分治字符串拼接 | **100% 已完成** |
| **P3 — 长期防线** | `ast-grep` 规则扩面（35 条规则覆盖 `runtime/src/lib/tools`）、CI 补齐 `fixed-point` 任务 | **核心已完成（Windows CI runner 待后续单独推进）** |

---

## 一、敷衍降级 / 反常识 / 绕过意图项

### 1. 测试与 CI 门禁
- [x] `tools/repl-suites.sld:525`：修复 `check-repl-suites` 忽略 `ok` 导致永远 PASS 的假门禁。
- [x] `tools/toolchain.sld:272-279`：修复忽略 `numeric_stress` 退出码。
- [x] `lib/npl/time.sld:308-311` + `src/compiler/tests/srfi-19.npl:264-277`：修复 `normalize-time` 负数纳秒差 1 秒 Bug 及锁死错误预期的测试。
- [x] `src/compiler/tests/srfi-19.npl:204-212`：修复 `string->date -0800` 自比自断言。
- [x] `tests/property/core.npl:34-37`：修复 `(= (bytevector-length bytes) (bytevector-length bytes))` 恒真断言。
- [x] `tools/libraries/coverage.scm` + `coverage-baseline.scm`：`coverage-local-exports` 改用 `export-external-name` 导出外部名，修正 `scheme/char` 等重命名导出误报（`scheme/char` 已达 100% 并移出 baseline）。
- [x] `.github/workflows/ci.yml` + `tools/ci-changes.sld`：新增 `fixed-point` CI 任务并接入 `linux-gate`，扩展 `ci-ast-lint-path?` 覆盖 `tools/`。（注：Windows CI runner 解除 `(npl unix)` 依赖待后续跨平台专项推进。）

### 2. 编译器与求值器
- [x] `src/compiler/frontend/c-structs.npl:24-61`：修复两个负负得正 Bug 导致的 C 代码注入校验绕过。
- [x] `src/compiler/backend/numeric.npl:252-265`：修复 `*` 快路径多余乘 `1` 调用。
- [x] `src/compiler/backend/expression.npl:350-362` + `lib/scheme/integer.scm:42-47`：在后端用 `ceqw order, 1` / `culew order, 1` 根治 `>`/`>=` 对 NaN 的误判并移除标准库临时补丁。
- [x] `src/compiler/backend/{state,data,expression,primitive-values}.npl` + `runtime/value.c`：顶层函数与原语改为静态只读闭包，恢复 R7RS `eq?`/`eqv?` 一致性与零堆分配。
- [x] `lib/npl/internal/frontend.sld` + `lib/scheme/eval.sld`：移除 `eval` 的 `write -> parse-source-text` 桥接，改为直接内存 `frontend-runtime->datum`（带环检测、不杀进程），并补齐 `PHASE-*`/`TOP-*` 等会话状态与 `dynamic-wind` 保护。
- [x] `src/compiler/frontend/source.npl` + `library.npl`：`include-ci` 改走词法器原生 `LEX-FOLD-CASE`，移除解析后 ASCII 替换。
- [x] `src/compiler/frontend/syntax-primitives.npl` + `syntax-eval.npl`：修复平行宏求值器中的 `pair?`、`list?`、`exact?`、`cond =>`。
- [x] `src/compiler/frontend/syntax.npl` + `syntax-eval.npl` + `syntax-validation.npl`：修复 `declarative-syntax-case?` 忽略 subject/body/fender、`let*` 原地覆盖、`TEMPLATE-BUDGET = 2000` 静默跳过校验。
- [x] `src/compiler/frontend/syntax-eval-syntax.npl` + `syntax-primitives.npl`：修复 `syntax-case` 模式头匹配（完整委托 `validate-pattern`/`match-pattern`）与 `free-identifier=?` 卫生边界（不再剥离标记回落定义环境、校验非标识符参数）。
- [x] 双 Reader 收敛（`src/compiler/reader/` + `runtime/read*.c`）：修复 `#T`/`#F`/`#TRUE`/`#FALSE`/`#U8(` 大小写折叠、拒绝前导点 `(. x)` 与 `{ . x }`、拒绝点对向量 `#(1 . 2)` / `#u8(1 . 2)`、拒绝 `#;.`、支持混合竖线符号 `abc|d e|f` 及按段折叠、修正 `f#;x(y)` 注释分隔行为。

### 3. 标准库与 SRFI
- [x] `lib/npl/data/array.sld`：为全部 13 种 SRFI 47 均匀数组原型（`au8`..`ac64`/`at1`）补齐元素类型与位宽范围校验。
- [x] `lib/npl/test/core.scm`：修复 `test-equal`（改用 `equal?`）、`test-group-with-cleanup`（改用 `dynamic-wind`）以及 `test-equal`/`eqv`/`eq`/`inexact` 漏写 `(syntax-rules (lambda))`。
- [x] `lib/npl/test/property.sld`：修复 `symbol-generator` 必崩 Bug 与 `complex-generator` / `number-generator` 敷衍别名。
- [x] `lib/npl/time.sld`：修复 `normalize-time` 与 `iso-week-number` 符号反转。
- [x] `lib/npl/comparator.sld`、`lib/npl/data/map/submapping.scm`、`lib/npl/data/bag.sld`、`lib/npl/data/generator.sld`、`lib/npl/data/bitvector/core.scm`、`lib/npl/vector.sld`、`lib/npl/ffi.sld`、`lib/npl/unix.sld`、`lib/scheme/r5rs.sld`、`lib/scheme/complex.sld`、`lib/scheme/text-io.scm`：完成高危逻辑、越界、Windows LLP64、CRLF 与特征对齐修复。
- [x] `lib/npl/hashtable.scm` + `lib/npl/hashtable.sld` + `lib/npl/hash.sld` + `lib/npl/comparator.sld`：支持 SRFI 128 Comparator（`make-hash-table`、`hash-table`、`hash-table-unfold`、`alist->hash-table`、`hash-table=?`、`hash-table-map`）与 `hash` 可选 `bound` 参数，同时保持绑定同一性且无循环依赖。共享 hash 库位于 `(npl hash)`（layer 2），因为 `(npl internal ...)` 只允许依赖 primitive 层。
- [x] `lib/npl/time.sld`：补齐 `time-tai` 时钟及 `time-monotonic->time-utc` / `time-monotonic->date` 纪元换算。`time-thread` 需要当前线程的 CPU 时钟；原生包尚无该 selector，因此 `current-time` / `time-resolution` 对 `'time-thread` 明确报 unsupported-clock 错误，不再用 `CLOCK_MONOTONIC` 的 uptime 冒充。
- [x] `lib/npl/lambda.sld` + `lib/npl/data/stream/derived.scm` + `lib/npl/data/bitvector/core.scm` + `lib/scheme/rational.scm` + `lib/scheme/load.sld`：修复 `(λ x (+ x 1))`、`stream-unfolds` 急切二次调用、多 bitvector 最短长度边界、非整数/复数 `expt`、`load` 可选环境参数。
- [x] `lib/npl/test/core.scm`：`test-skip` 真正跳过 thunk 执行而非先跑再丢弃。
- [x] `lib/scheme/base.sld` + `tools/libraries/export-origin-exceptions.scm`：`make-parameter`、`make-promise`、`promise?`、`force` 在 `(scheme base)` 中定义并导出为一等过程（同时由 `(scheme lazy)` 重导出）。

---

## 二、严重正确性、内存安全与并发缺陷

### A. C 运行时
- [x] `runtime/coordinator.c` + `runtime/thread.h`：修复 `npl_gc_block_begin()` 弹出栈帧问题与重入计数；`npl_safepoint_poll` 检查 `gc_excluded`。
- [x] `runtime/thread-lifecycle.c`：终止路径在分配异常前恢复活跃 mutator 状态并清理残留 `blocked`。
- [x] `runtime/thread.c`：所有非主线程接入 `npl_stack_init_internal()` 启用栈溢出保护。
- [x] `runtime/virtual-thread.c` + `thread-sched.h` + `dynamic-context.c`：修复 `npl_virtual_thread_shutdown()` 的 `g_all` UAF、`g_next_carrier` 无符号溢出、虚拟线程单调 `owner_id`。
- [x] `runtime/hashtable.c`：修复 resize 后重入 `find_slot` 越界写。
- [x] `runtime/trampoline.c`：修复 `npl_call_cc` `tail_buffers` 与 `npl_trampoline`/`npl_call_sync` 深度回退。
- [x] `runtime/write.c`、`runtime/value.c`、`runtime/ffi-memory.c`、`runtime/io.c`、`runtime/number_read.c`、`runtime/complex.c`、`runtime/lexer.c`、`lib/npl/unix/native/unix.c`：完成全部 P0/P1 安全与数值修复。
- [x] `runtime/value.c:579-597`：`set-car!` / `set-cdr!` 对非 pair 抛错而非静默忽略。
- [x] `runtime/control.c` / `trampoline.c` / `hashtable.c`：在循环 promise / `apply` 列表遍历中补齐 `npl_safepoint_poll()` 与 `capacity_for` 溢出保护，防止 STW GC 死锁。
- [x] `runtime/port.c:306-345`：`get-output-string` / `get-output-bytevector` 加 `NPL_SHARED_GUARD()`。
- [x] `runtime/npl.h` + `runtime/alloc.c`：写屏障 `NplHeader.flags` 读写原子化。
- [x] `runtime/port.c` + `runtime/io.c` + `runtime/os-win32.c`：Windows 下 `fopen`/`access`/`unlink` 切换为 UTF-16 `_wfopen`/`_waccess`/`_wunlink` 宽字符路径 API，修复非 ASCII 路径。
- [x] `runtime/gc.c` + `runtime/alloc.c`：`collect()` 加锁后复检 `npl_gc_minor_due_internal()` 避免 $M$ 次背靠背 STW。

### B. 编译器与前端
- [x] 顶层 CPS 调用参数个数校验（`tail.npl`、`environment.npl`）。
- [x] `base.npl` `sanitize` Unicode >= 256、`c-stubs.npl` 注释注入与转义、`derived-match.npl` `unquote-splicing`、`expand.npl` 向量自求值、`datum.npl` `#0=()`、`platform.npl` `cond-expand`。
- [x] `src/compiler/frontend/expand.npl:318-333`：`body-defined-identifiers` 深入 `(begin (define ...))` 预先收集内部定义绑定。
- [x] `src/compiler/frontend/control.npl`：修复非尾调用 `if` 的 $O(2^N)$ 续延复制膨胀，并为 `call-with-values`/`dynamic-wind`/`with-exception-handler` 包装裸原语头。
- [x] `src/compiler/frontend/expand-values.npl` + `derived.npl`：支持 `let-values`/`let*-values` 点对与 rest 形参。
- [x] `src/compiler/frontend/library.npl:255-272`：核心语法同名导出改为「本地 value/macro 绑定优先，仅 `with-continuation-mark(s)` 两个占位宏回落到 core-syntax，无本地绑定时才导出 core-syntax」。早先的 core-syntax 无条件优先会破坏 `(rename let token)` 这类自定义导出；而一律优先本地宏又会让 `(npl control marks)` 的占位宏被当作真实宏导出、`control-marks` REPL fixture 全线失败。`(npl control fluids)` 的 `set!` 宏按本地绑定正常导出。

---

## 三、性能瓶颈与 `ast-grep` 防线

- [x] `runtime/shared-lock.c`：消除 `g_shared_lock` 100% CPU 忙等自旋（短自旋 + 单个 GC-block 快照下的 1 ms 有界睡眠 + `trylock`/`npl_safepoint_poll()` 重试），使等待线程在持锁线程做阻塞 I/O 时仍能响应 `thread-terminate!`。
- [x] `runtime/number_read.c`：`npl_integer_from_string` 9 位打包 $O(N)$ 解析。
- [x] `lib/scheme/vector.scm`：`make-bytevector` / `bytevector-copy` / `bytevector-copy!` / `bytevector-append` 去除 cons 链表分配。
- [x] `lib/npl/data/bitvector/core.scm`：移除 `make-bitvector/*/generator` 的 `call/cc` 协程。
- [x] `tools/ast-grep/rules/scheme/scheme-no-long-as-i64-in-c-structs.yml`：扩展覆盖 `lib/npl/ffi.sld`。
- [x] `runtime/alloc.c` + `symbol.c`：新增 `g_young_interned` 列表与 `npl_symbol_mark_minor_roots()`，Minor GC 不再全量扫描老年代符号/关键字表。
- [x] `lib/npl/sort.sld`：`vector-find-median!` 改用原地 `vector-select-range!`（期望 $O(N)$）。
- [x] `src/compiler/frontend/primitive-table.npl` + `src/compiler/backend/state.npl` + `data.npl`：`PRIMITIVE-TABLE-INDEX`、`SYMS-TABLE`、`KEYWORDS-TABLE`、`DATUM-OBJS` 改用哈希表（保持确定性发射顺序）。
- [x] `tools/ast-grep/` 覆盖面已扩大：`lint.sh`/`lint.ps1` 扫描 `runtime src lib tools .github`（新增 `bash`/`yaml` 规则，覆盖 PR #13 的 `while read` 丢尾行与 `tee` 掩盖退出码两类「假绿」缺陷）；`c-no-mutable-static-array`、`c-no-raw-tagged-exit-status`、`c-no-unguarded-posix-runtime-call` 扩到 `lib/**/*.c`（据此发现并修复 `lib/npl/demo/crc32/native/crc32.c` 的惰性静态表数据竞争）；`scheme-no-redefine-shared-util` 补近义别名并覆盖 `tools/` 与 `(define name (lambda ...))`；新增 `c-no-unsafe-passwd-group` 等规则。
- [x] 过程表示与应用路径的接受集已记录于 `docs/procedure-representations.md`：`npl_tail_request_closure` / `npl_apply` 在最终 `BOX_CLOSURE` 判断之前已处理 continuation / continuation-segment / promise / parameter，故最终判断正确且**不可**放宽为 `npl_procedure_p`（会类型混淆）；`npl_apply_sync` 因必须同步返回而无法复用 void 的 `npl_parameter_dispatch`，只接受 closure，错误信息改为 `not a closure`。六处 guard（`call-with-values` consumer、`delay` thunk、`with-exception-handler` handler、`dynamic-wind` before/after、`make-parameter` converter）已改为 `npl_is_false(npl_procedure_p(x))`。

---

## 四、PR #15 构建 / Review 修复与验证

- [x] `bootstrap/current.ssa` 重新 relay（`--relay-codegen`，gen2 == gen3，SHA-256 `f915ce435a828091936c19efdc6d51fb590be22b972f4a4cff85ccc58285572a`，320386 行）；此前提交的 seed 与 `src/compiler/**` 源不一致。新增 `.gitattributes` 固定该文件的 LF 行尾。
- [x] 构建问题：共享 hash 库移到 `(npl hash)`（消除 layer violation）、同步 `coverage-baseline.scm` 与 `export-origin-exceptions.scm`、`lib/npl/test/core.scm` 去掉不在默认环境中的 `equal?`、补齐 `standard-io.npl` 受限 import、更新 `check_full_compiler.sh` 的冲突消息与错误 arity 结构断言。
- [x] Review 问题：空类型化原型填充与共享视图类型、`magnitude` 无穷分量、精确大数 `expt` 缩放对数、`time-thread` 假实现、循环向量字面量恒等性、冻结环境 `begin-for-syntax` 影子绑定、frontend 线性 seen 表改 identity memo 与会话状态 staging、`match-quasiquote` 续延参数、`expand-body` begin 展平、`control-segment`、C 桩注释转义、Smith 复数除法下溢、`npl_shared_lock` 取消响应。
- [x] 回归：`array-prototypes` / `exact-expt-scale` 新 fixture；`cyclic-data` / `definition-macros` / `match-extensions` / `time` / `text-io-time` 差分用例；`blocking_io_test` 取消用例、`numeric_stress` 复数除法用例、`control-segment` SSA 结构检查；新增 3 条 `ast-grep` 规则（含正/负用例）。
- [x] 增量 Review（CodeRabbit 7 项 + Gemini 5 项，去重后 7 处）：`frontend-expand-datum` 改为「phase 帧快照 + 失败时撤销」（深拷贝会切断 syntax-closure 对既有 phase 帧的引用，导致成功 `set!` 对闭包不可见），并加 `staging` REPL 回归覆盖失败回滚、成功保留与闭包可见性；`blocking_io_test` 以 `npl_shared_lock_retries()` 有界等待确认真正进入 GC-blocked 重试循环；`numeric_stress` 补镜像除法实部断言；C 桩注释去掉 `?` 规避 `??/` 三字符组；`library-export-binding` 改为「本地 value/macro 优先、仅 continuation-mark 占位宏回落 core syntax」并加 `(rename let token)` 回归；`c-no-unbounded-shared-lock-wait` 规则改为表达式匹配并补正/负用例；同步修正本报告中过时的导出优先级描述。
- [x] 收尾 Review（2 项 Minor）：phase 快照恢复仅写回与快照不同的字段，避免对 `begin-for-syntax` 绑定的冻结字面量对执行 `set-car!` 触发「cannot mutate a literal」；`dynamic-wind` 的 after thunk 统一承担回滚（用 committed 标志区分成功提交），使绕过 `frontend-error?` 的 primitive error 也能恢复 phase 绑定。`staging` REPL 回归增加冻结字面量与闭包可见性用例。
- [x] 验证：`./tools/run_tests.sh` 全部 suite PASS；`./tools/ast-grep/lint.sh` 34/34 PASS；`./tools/check_current_fixed_point.sh` PASS。

---

## 五、二次全仓库深度审计新增发现（基于 `4e156e5`）

> 对比 `docs/audit-report.md` 剩余 9 项未勾选任务，结合 `.agents/prompts/code-integrity-audit.md` 重新对全仓库（含近期合入的 `runtime/parameter*.c`、`prompt.c`、`thread-entry.c`、`lib/npl/control/*`、`src/compiler/frontend/{application,control-handlers,expand-marks}.npl`、`lib/**/native/`、`tools/`）进行二次源码级核查，新增以下发现：

### P0 — 内存安全、GC 完整性、并发与假门禁
- [x] `runtime/prompt.c:525` (`root_abort_start`)：补齐 `npl_gc_write_barrier(abort, argv[0])`。
- [x] `runtime/thread-entry.c:128-174` (`npl_thread_entry`)：`setjmp(thread->terminate_jump)` 前保存并在恢复路径还原 `npl_gc_root_count_internal()` 与 `npl_cleanup_release_to()`。
- [x] `runtime/{read,control,prompt,symbol,keyword}.c`：`bytevector_from_list`、`npl_values_dispatch`、`root_abort_entry`、`intern_*_characters`、`npl_keyword_parse` 中的 `malloc`/`calloc` 缓冲区全部注册 `npl_cleanup_push`。
- [x] `lib/npl/unix/native/unix.c`：为 `globfree`/`closedir`/双 `unix_path()`/`real_path`/`create_temp_file`/`getgroups` 补齐 `npl_cleanup_push`；修复 `getgroups(0, NULL)==0` 零分配崩溃；`user-info`/`group-info` 改用线程安全 `getpwuid_r`/`getpwnam_r`/`getgrgid_r`/`getgrnam_r`；补齐 8 处 `unix_require_fixnum` 校验。
- [x] `lib/npl/demo/crc32/native/crc32.c`：移除可变静态表懒初始化，改为 `static const uint32_t CRC32_NIBBLE[16]` 常量表。
- [x] `tools/toolchain/install.scm` + `tools/toolchain.sld` (`check-driver`/`check-gc`)：全部 17 处 `run-process*` 补齐退出码检查；用 `dynamic-wind` 清理临时目录与恢复环境变量；拍平 `check-install` 嵌套并复用 `(npl test util)` 共享工具。
- [x] `tools/libraries.sld` (`resolve-library`/`form-defs`/`record-defs`)：用 `dynamic-wind` 维护 `LIBRARY-VISITING` 恢复循环依赖检测；修复 `define-values` 漏首元素及点对形参；`record-defs` 补齐字段 mutator 收集。
- [x] `tools/ast-grep/setup.ps1`：为 `git` 与 `clang` 补齐 `$LASTEXITCODE -ne 0` 检查并移除硬编码本机路径。
- [x] `tools/build_npli.sh`：Linux 链接增加 `-Wl,--no-as-needed -lnpl_time -lnpl_unix -Wl,--as-needed`，修复 Ubuntu 默认 `--as-needed` 丢弃核心原生包导致 `npli` 无法找到 `npl_time_now_prim` 的问题。

### P1 — 状态泄漏、静默存根、语义分裂与标准库硬伤
- [x] `lib/npl/internal/frontend.sld` + `src/compiler/common/base.npl` + `src/compiler/frontend/syntax-eval-syntax.npl` + `lib/scheme/internal/evaluator-session.scm`：`with-frontend-errors`、`with-frontend-error-handler`、`SYNTAX-EVAL-*` 全局单元及 `EVAL-EXPANSION-ENVIRONMENT` 全部接入 `dynamic-wind` 与会话状态保存；`make-frontend-session` 独立初始化 `SYNTAX-SOURCE-MARKS` 及阶段环境。
- [x] `lib/scheme/internal/evaluator-session.scm`：冻结 `eval` 环境递归检查 `begin`、补齐 `for-syntax`/`define-c-*`/`define-native-package` 并校验展开后不含顶层 `define`（tag 204）。
- [x] `src/compiler/reader/lexer.npl`：括号/非法字符错误在存在 `FRONTEND-ERROR-HANDLER` 时改走 `fatal`，避免在 `npli`/`eval` 中直接 `(exit 20)` 杀进程。
- [x] `src/compiler/frontend/control.npl` + `application.npl`：一等控制转移过程改为定参 lambda 实现原生参数个数校验；`fluid-definition-rules?` 拒绝空 0 规则 `syntax-rules`。
- [x] `src/compiler/frontend/syntax-eval.npl` + `syntax-primitives.npl`：`syntax-eval-pair` 尊重词法遮蔽、`syntax-eval-lookup` 隔离带标记标识符、`eqv?` 改用 `syntax-eval-atom-eq?`、`syntax-list?` 增加 Floyd 环检测、`bound-identifier=?` 校验标识符参数。
- [x] `lib/scheme/internal/evaluator-compile.scm`：`eval-unredefined-primitive?` 核实顶层单元仍为原生原语后才跳过 `eval-call-boundary`。
- [x] `lib/npl/unix/native/unix.c` + `lib/npl/demo/zlib/native/zlib.c` + `runtime/os-win32.c`：`npl_unix_open_file` 接入 `setvbuf` 生效 `buffering_value`；`zlib` 拦截 `NPL_FLAG_LITERAL` 字节向量写入；`npl_win32_make_temp_dir` 改用 `GetEnvironmentVariableW`；`npl_win32_alarm(0)` 支持事件取消看门狗。
- [x] `lib/npl/control.sld`：`unwind-protect` 补齐 `call-with-continuation-barrier`。（注：`lib/npl/control/parameters.sld` 的 `call-with-parameterization` 由运行时 `npl_wind_transfer` 管理续延重入，属有意设计，已有 `tests/unit/control-parameter-integrity.npl` 验证。）
- [x] `lib/npl/test/core.scm`：3 参数 `test-error` 实际校验 `error-type`（`#t` 或谓词过程）。
- [x] `lib/npl/time.sld`：修复 `alpha-name-match?` 精确全名/3 字符缩写匹配、`~p` 严格校验 `AM`/`PM` 及边界、`julian-day->date`/`time-tai->date`/`time-monotonic->date` 交由目标时刻 `localtime` 计算 DST 偏移、`time-*` 转换补齐 `require-time-type` 校验。
- [x] `lib/npl/data/generator.sld` + `comparator.sld` + `hash.sld` + `sort.sld` + `vector.sld` + `set.sld`/`bag.sld`：修复 `gindex` 非递增索引校验、`circular-generator` 0 参报错、`default-hash` 已注册比较器取模 `bound`、`comparator-max`/`min` 校验、`bounded-hash` 正整数校验、`sort.sld`/`vector.sld` 范围校验、`set-partition`/`bag-partition` 单趟求值谓词。
- [x] `tools/repl-suites.sld` + `tools/link-modes.sld`：补齐 `run-process*` / `otool`/`ldd` 退出码校验并移除 `repl-suites.sld` 死变量 `FAILURES`/`fail`。

### P2 — 性能瓶颈、原子读取与代码债务
- [x] `runtime/alloc.c`：GC 统计 getter 改用 `__atomic_load_n`；`src/compiler/backend/data.npl` `DATUM-OBJS` 改 `eq?` 哈希表、`static-vector-items`/`bytevector-items` 改分治拼接；`src/compiler/frontend/syntax-primitives.npl` `make-string`/`list->string` 去 $O(N^2)$。
- [x] `lib/npl/control/marks.sld`、`lib/npl/time.sld`、`lib/npl/data/array.sld`、`lib/npl/data/stream/derived.scm`：消除 $O(N^2)$ 与热路径多余分配；清理 `lib/npl/internal/frontend.sld` 死函数 `frontend-datum-source` 及 `lib/npl/hashtable.sld` 过时注释。
- [x] `sgconfig.yml` + `tools/ast-grep/{setup,lint}.sh`：补齐 `Linux:aarch64` 支持。
- [x] 验证：`bootstrap/current.ssa` 已重新 relay（`gen2 == gen3`，323372 行，SHA-256 `04104994924c2f7c206b0680f7106453ab6a1b21dad2333f369cf4f37a75009b`）；已合并 PR #16 并新增 8 条 `ast-grep` 规则（共 **69/69** 规则测试 PASS，扫描 `runtime src lib tools .github` 0 error），新规则随即又捕获并顺手修复了 2 处隐藏缺陷（`runtime/trampoline.c` `npl_call_cc` 缺失 `npl_gc_restore_root_count_internal` 与 `lib/npl/data/map/mapping.scm` `mapping-partition` 双次求值谓词）；全部测试套件 PASS。
