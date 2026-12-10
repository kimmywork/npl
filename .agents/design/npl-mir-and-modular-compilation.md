# NPL 中端 IR、模块化编译与全方位优化架构指南（v2，已按实现演进修订）

> 面向 [kimmywork/npl](https://github.com/kimmywork/npl)（v0.1.1+，基于 PR #20/#21/#22/#24 已合入 `master` 及 PR #25 分支 `feat/p1-mangling-mir` 演进基线）的架构设计文档。本文在原始 v2 设计基础上，同步补充了 **P1.1–P1.3 与 P2.1–P2.2 落地实现中的工程修订与精确协议细节**，供后续 P2.3 / P3 开发与审阅对照。

## 1. 当前基线与新阶段目标

### 1.1 已落地基线（PR #20 – PR #24 + PR #25 阶段成果）

* **并发与控制流（PR #20–#24）**：OS 线程（SRFI 18）、per-carrier 虚拟线程队列与 work stealing、STW safepoint、SRFI 226 delimited continuation / continuation marks / parameters 原型（T4-A）及关键字参数（`lambda*` / `define*`）。
* **内存分配与诊断**：每线程弹性 TLAB、`> 2 KiB` 对数分桶空闲链表、紧凑 48 字节 `NplAllocMeta`、自适应 Nursery、保守栈扫描上界修复与全量 sweep 投毒（`NPL_GC_VERIFY`）、`symbol.c` 读路径无锁化、嵌入式 waiter + $O(1)$ fd 表的 `io-poller.c`，以及无特权进程内诊断模块 `runtime/diag.c`（`NPL_STATS=1`、`SIGUSR1`、`NPL_PROFILE` `SIGPROF` 采样）。
* **网络与安全生态**：`(npl net)`、`(npl fs)`、`(npl uri)`、`(npl json)`、`(npl sxml)`、`(npl http)` 与 `(npl tls)`（Mbed TLS 3.6.3 LTS Memory-BIO）。
* **形式化验证**：`formal/` Lean 4 工程已落地，覆盖 `Roundtrip`、`Cps`、`Eval`、`Pipeline`、`Hygiene`、`Qbe` 与 `Kernel/Check`。
* **PR #25 已落地成果（P1.1–P1.3 + P2.1–P2.2）**：
  * **P1.1**：确定性长度前缀 Mangling（`src/compiler/frontend/mangle.scm`）、Shadowing 语义与 `--strict-r7rs`、GC 根切片批量注册 `npl_gc_register_roots_slice`。
  * **P1.2**：共享中端 IR `NPL-MIR`（`src/compiler/mir/{ir,lower,verify,cp0,print,to-core}.scm`）、`--emit=mir`、LIFO 栈式直调桥接。
  * **P1.3**：`.nplm` 模块接口与卫生宏自由标识符闭包序列化（`src/compiler/frontend/nplm.scm`）、`(hidden-exports ...)` 宏私有辅助导出、`package.meta` v2（`src/compiler/frontend/package-meta.scm`）、独立 `.sld`/`.scm` 模块编译（`nplc -c` / `--module` / `-I` / `--emit=nplm`）、选择性 QBE `export` 与幂等 `$npl__init__<Mod>()`（`src/compiler/backend/module.scm`）、多 `.o`/`.a` 链接（`src/compiler/driver-module.scm`）。
  * **P2.1**：精确 MIR 效应位掩码分析（`src/compiler/mir/effects.scm`）、增强 `cp0`（静态不可变全局常量传播、扩展常量折叠与纯原语 DCE）、非捕获 `set!` 局部变量 QBE 栈槽消除（零堆 cell / 零写屏障）、内联快速路径（`string-length`、`bytevector-length`/`bytevector-u8-ref`/`bytevector-u8-set!`、62 位 fixnum `quotient`/`remainder`、`BOX_FLOAT` 双精度算术与 IEEE-754 比较）。
  * **P2.2**：MIR 支配树类型标签传播（`src/compiler/mir/types.scm`）与非逃逸局部循环（`named-let` / 单绑定 `letrec`）顶层提升（`src/compiler/mir/contify.scm`），自动解锁外层函数与循环体的 direct-safe 零分配自循环。

### 1.2 新编译管线全景

```
Source (.sld / .scm) + Optional package.meta (v2)
  │
  ▼ [Shared Frontend: Reader + Hygienic Macro Expander + Module Resolver]
  │  优先读取依赖模块的 .nplm 接口摘要（不再重读/重展开已预编译库源码）
  │  执行确定性符号 Mangling + Shadowing 绑定解析（--strict-r7rs 门禁）
  ▼
Core AST (与 npli 解释器共享；frontend.sld 保留轻量化 stub 以保持 npli 解耦)
  │
  ▼ [Lowering to NPL-MIR (MirModule, Tag 300..315)]
MirModule { id, kind, globals, functions, inits }
  │  函数体内为 ANF + Join Points + Effect Bits
  │
  ├──► Pass 1: cp0 单趟简化 (常量传播/折叠 / 静态不可变全局传播 / 单用 join 内联 / 纯 DCE)
  ├──► Pass 2: Contification / 局部循环提升 (named-let / letrec → 私有直调顶层自循环)
  ├──► Pass 3: 支配树类型标签传播 (构造器与 if 谓词守卫事实 → 折叠冗余检查与死分支)
  ├──► Pass 4: 二次 cp0 清理 + IR Verifier 不变量校验
  └──► Pass 5: 发射 .nplm 模块接口（含 iface-hash 与 hidden-exports）
  │
  ├───────────────────────────────┬───────────────────────────────┐
  ▼                               ▼                               ▼
[轻量原生后端 (当前 QBE 1.3)]     [Wasm 专用后端 (P3)]            [可选 Release 后端 (P3)]
非捕获 set! 栈槽消除 + 数值/BV/   直出 .wasm 模块                 LLVM IR (O2/O3 + VPlan
Float 内联 + 选择性 export +      (return_call / Wasm SIMD /      + ThinLTO + PGO +
幂等 npl__init__<Mod>             Stack Switching + 选择性 CPS)   gc.statepoint)
```

## 2. 按模块分离编译架构（含实现修订）

### 2.1 确定性符号 Mangling 规范

实际落地实现位于 `src/compiler/frontend/mangle.scm`，采用长度前缀 + 字节十六进制转义，保证不同模块名 `(a b_c)` 与 `(a_b c)` 严格单射且全平台汇编/QBE 合法：

| 符号类别 | 实际落地格式 | 示例 |
| ----- | ----- | ----- |
| 库模块名 `(npl http)` | `npl__M<len><seg>...` | `npl__M3_npl4_http` |
| Scheme 标识符 | `[A-Za-z0-9]` 原样保留，其余字节转义为 `_<2位HEX>` | `http-get?` → `http_2dget_3f` |
| 导出函数（CPS / Direct） | `$_npl_fn_<mangled>` / `$_npl_dfn_<mangled>`（仅导出符号加 QBE `export`） | `export function l $_npl_fn_...` |
| 导出全局槽位 | `$gv_<mangled>`（导出符号加 `export data`） | `export data $gv_...` |
| 模块内部私有符号 | 无 `export` 修饰（目标文件局部符号） | `function l $_npl_fn__5fmir_5floop_5f1` |
| 模块幂等初始化入口 | `export function l $npl__init__<ModKey>()` | 使用 `$npl_program_run` 重入执行本模块初始化 |
| 模块初始化守卫 | 静态 `data $npl__inited__<ModKey> = { l 0 }` | 保证菱形依赖全进程仅执行一次 |

### 2.2 同名符号 Shadowing 语义与 `--strict-r7rs`

1. **菱形同源重导入**：若导入同名标识符指向同一规范符号，静默合并。
2. **异源同名导入与本地定义**：默认按导入顺序后导入覆盖先导入，模块体顶层 `define` 允许 shadow 已导入绑定。
3. **R7RS 严格门禁**：`--strict-r7rs` 恢复 R7RS-small 冲突报错，确保标准一致性测试全绿。

### 2.3 `.nplm` 模块接口与卫生宏序列化（实现修订）

落地实现位于 `src/compiler/frontend/nplm.scm`：

* **格式**：规范 S-expression（`(nplm (version 1) (module ...) (iface-hash ...) (deps ...) (exports ...) (hidden-exports ...) (macros ...))`），`iface-hash` 仅覆盖接口摘要而不覆盖私有实现体，确保修改私有实现时下游零重编、仅重链。
* **导出摘要**：记录 `(external-name canonical-symbol kind arity direct-safe?)`，使下游调用跨模块 direct-safe 函数时直接调用 `$_npl_dfn_*`，无需 trampoline。
* **卫生宏与 `(hidden-exports ...)`**：导出 `syntax-rules` 序列化时捕获定义期自由标识符闭包；若宏模板引用了本模块私有辅助函数，自动将其列入 `(hidden-exports ...)` 并在后端对其发射 QBE `export`，确保下游模块在调用方存在同名 shadowing 时依然正确链接到原私有辅助函数。
* **共享前端解耦修订**：`lib/npl/internal/frontend.sld`（供 `npli` 使用）通过轻量级默认 stub（`nplm-try-load-library` / `nplm-reset!`）保持与 `nplm.scm` 解耦。

### 2.4 独立 `.scm` 编译与多对象链接

落地实现位于 `src/compiler/driver-module.scm` 与 `src/compiler/backend/module.scm`：

* `nplc -c foo.sld -o foo.o`（自动启用 `--module` 并伴随输出 `.nplm`，支持 `--nplm-out` / `--emit=nplm` / `-I DIR` / `--iface-path`）。
* `nplc main.o foo.o bar.o -o app` 支持多 `.o`/`.a` 纯链接模式及与主入口混合链接；`npl_gc_register_roots_slice` 负责按模块批量注册静态 `GLOBAL-ROOTS` 数组切片。

## 3. `package.meta` v2 规范设计

落地加载器位于 `src/compiler/frontend/package-meta.scm`（向后兼容 v1，支持 `--package-meta`）：

* 通过 `(schema-version 2)` 声明，支持 `(when (feature? ...))` 条件求值、`prebuilt` 按目标三元组声明预编译静态/动态库、`system-libs`（含 macOS `(framework "...")` 自动翻译为 `-framework`）与 `runtime-files` 分发。
* 纯 NPL 库只需 `.sld`，零 `package.meta` 配置；原生扩展同时驱动 `nplc` 静态/动态链接与 `npli` FFI 加载。

## 4. 共享中端 IR（`NPL-MIR`）详细设计

### 4.1 节点与标签空间（实现对齐）

落地实现位于 `src/compiler/mir/`（标签空间 `300..315`，与 Core AST `100..230` 严格互斥）：

* **模块层**：`300` (`mir-module`)、`314` (`init-global`)、`315` (`init-expr`)。
* **控制流项（Term）**：`301` (`mir-return`)、`302` (`mir-let`)、`303` (`mir-let-join`)、`304` (`mir-jump`)、`305` (`mir-if`)、`306` (`mir-call` 尾调用)、`307` (`mir-letrec`)、`308` (`mir-with-mark`)、`309` (`mir-seq`)。
* **简单表达式（Simple）**：Core Atom、`310` (`mir-prim`)、`311` (`mir-lambda`)、`312` (`mir-set!`)、`313` (`mir-call-val` 非尾调用)。
* **效应位掩码（`mir/effects.scm`）**：`PURE (0)`、`ALLOC (1)`、`READ (2)`、`WRITE (4)`、`RAISES (8)`、`CONT (16)`、`MARKS (32)`。

### 4.2 已落地中端优化 Pass（P1.2 + P2.1 + P2.2）

1. **`mir/effects.scm`**：对 24+ 纯谓词、可抛错算术、堆读/写/分配原语给出精确效应掩码，并计算每个 `mir-fn` 的汇总效应位。
2. **`mir/cp0.scm`**：不可变局部标量常量传播、模块内静态不可变全局（`number?` / `null?`，静态发射于 `.data`）跨函数传播、安全 fixnum 算术/比较/谓词折叠、常量 `if` 死分支消除、零用/单用 `let-join` 内联收缩、纯表达式 DCE。
3. **`mir/contify.scm`**：识别非逃逸、固定参数、无外部自由 `jump` 的单绑定局部循环（覆盖 `named-let` 的 `let-join + letrec` 形态及直接 `letrec` 形态，含嵌套循环递归提升），在确保所有捕获外层局部变量均未被 `set!` 的前提下，将其提升为私有顶层函数 `_mir_loop_N` 并显式传递自由变量；由此消除循环闭包与堆 cell 分配，并使外层函数与循环体同时满足 `direct-calls.scm` 的 direct-safe 条件，后端直接编译为零分配 QBE 回边跳转循环。
4. **`mir/types.scm`**：基于支配关系的流敏感类型标签传播，从字面量、已知构造器（`cons`/`vector`/`make-vector`/`make-bytevector`/`make-string` 等）以及 `if` 的类型谓词守卫（含 `not` 否定守卫）学习不可变局部变量类型，折叠支配域内冗余类型检查并消除静态死分支。

### 4.3 后端优化与非捕获可变变量栈槽消除（P2.1 实现）

* **非捕获 `set!` 栈槽消除**：`environment.scm` 引入三态绑定（`#f` 不可变 SSA 值、`#t` 堆 cell、`2` 栈槽 `alloc8 8`）。对当前函数/闭包内未被任何嵌套 `lambda`（含 CPS 续体）捕获的 `set!` 局部变量，直接在 `@start` 分配 8 字节栈槽（由保守栈扫描自动保活），读写分别降为单条 `loadl`/`storel`，完全免除 `$npl_cons` 堆分配与写屏障。
* **核心内联快速路径（`backend/inline-extra.scm`）**：
  * `string-length`：检查 `BOX_STRING (1)` 且未置 `NPL_FLAG_OUT_OF_LINE (4)` 时直接 `loaduw + shl 2`。
  * `bytevector-length` / `bytevector-u8-ref` / `bytevector-u8-set!`：内联 `BOX_BYTEVECTOR (6)`、只读标志与无符号单指令边界/字节范围（`cultl element, 1024`）校验，使用 `loadub`/`storeb` 零 C 调用。
  * `quotient` / `remainder`：62 位 fixnum 内联 `div`/`rem`，带除零与 `-2^61 / -1` 溢出回退。
  * `BOX_FLOAT (5)` 算术与比较：在 `+`/`-`/`*`/`/` 与 `<`/`<=`/`>`/`>=`/`=` 慢路径上内联双精度 `loadd` + IEEE-754 硬件浮点指令（`add`/`sub`/`mul`/`div` 与 `cltd`/`cled`/`cgtd`/`cged`/`ceqd`）。

### 4.4 进程内 QBE 1.3 库化与只读 Debug Descriptor M1（P2.3 实现）

* **进程内 QBE 1.3 静态库**：
  * 新增 `external/qbe-1.3/qbe_embed.c`（暴露强符号 `npl_qbe_compile_ssa_file`）与 CMake 静态库 `libnpl_qbe.a` / 对象库 `npl_qbe_embed`，仅链接进 `nplc`（普通用户可执行文件通过 `runtime/qbe-stub.c` 的弱符号桩保持精简体积）。
  * `driver-shared.scm` 默认通过原语 `npl_qbe_compile_ssa` 在进程内完成 SSA → 汇编编译（与外部 `qbe` 二进制逐字节一致）；显式传入 `--qbe`、`NPL_QBE` 或 `NPL_QBE_EXTERNAL=1` 时自动回退外部 `qbe` 子进程。
* **只读 Debug Descriptor 与逻辑 Scheme 栈回溯**：
  * 编译器后端 `backend/debug.scm` 结合 `frontend/source.scm` 的 `SOURCE-LOC-HOOK` 为每个顶层编译函数发射 32 字节只读 `NplDebugDesc`（`cps_addr`、`direct_addr`、反修饰后的 `module:proc` 名称及 `file:line:col` 源码位置），并在程序/模块初始化时幂等注册切片（常态执行零开销）。
  * 运行时 `runtime/debug.c` 在 `npl_raise` 触发栈展开前捕获原生直接调用帧指针链（通过 `runtime_code_floor` 过滤运行时 C 帧，避免误匹配）与 `tail_context` CPS 帧，未捕获异常默认输出可读 `Stack trace:`（可通过 `NPL_BACKTRACE=0` 关闭），并暴露 `npl_debug_backtrace` 原语。
  * 验证脚本 `tools/check_p23_debug_and_qbe.sh` 覆盖强符号链接、进程内 vs 外部 QBE 逐字节一致、直调异常栈、`NPL_BACKTRACE=0` 抑制以及跨模块（`.sld` 分离编译）反修饰栈回溯。

### 4.5 运行时、BIBOP 与内联分配快速路径（P2.4 M1–M3 实现）

1. **M1（`NplHandleScope` & 对象 Pinning，`runtime/gc-handles.c`）**：
   * 新增线程局部句柄栈 `NplHandleScope` / `NPL_HANDLE_SCOPE(...)` 与引用计数 Pin 表 `npl_gc_pin` / `npl_gc_unpin`，保障阻塞 FFI、`io-poller` 与虚拟线程挂起期间的堆对象安全。
2. **M2（BIBOP 16B 无头 Pair + 3-bit 低位标签 + Copying Nursery，`runtime/bibop.c` / `runtime/bibop.h`）**：
   * 将 64-bit Tagged Pointer 细分为 `TAG_PAIR = 1`（16B 无头 Pair）、`TAG_BOXED = 5`（含 8B `NplHeader` 堆对象）、`TAG_FIXNUM = 0` 与 `TAG_IMM = 2`（保持 `(v & 3) == 1` 兼容）。
   * Pair 分配迁入 64 KiB 对齐的 BIBOP 页（页头位图管理 `alloc_bits`/`mark_bits`/`pin_bits`/`literal_bits`/`remembered_bits`/`forwarded_bits`），Minor GC 对未 Pin 的年轻 Pair 执行复制搬迁至老年代 BIBOP 页，并通过 `accounted_live` 惰性同步至全局 `g_live_objects`/`g_allocated`。
3. **M3（`$npl_exec_ctx` TLS + 内联 BIBOP/TLAB 分配与写屏障，`backend/inline-alloc.scm`）**：
   * 仿照 `$npl_stack_limit`，在可执行文件与独立模块间通过可执行文件拥有的 TLS 槽位 `export thread data $npl_exec_ctx` 暴露当前 `NplThreadContext*`（并保留 Windows DLL 桥接与 `standalone-slots.c`），将热路径分配字段置于 `NplThreadContext` 偏移 `0..48`（由 C99 静态断言强约束）。
   * `cons`、`make-cell-op` 与变参 `direct-list-op` 直接内联 BIBOP 年轻页指针碰撞分配；`set-car!`/`set-cdr!` 对当前年轻 BIBOP 页内的非字面量 Pair 直接内联写回并跳过写屏障；`BOX_FLOAT` 运算与 `<= 8` 捕获的扁平闭包（`emit-inline-flat-closure`）直接内联 TLAB 碰撞分配与 48B `NplAllocMeta` 初始化；`write-cell-op` 内联校验 `NplBibopPage.is_old` 后再决定是否进入写屏障慢路径。

## 5. 后续阶段演进计划（P2.4 后续 & P3）

### 5.1 P2 收尾状态与延后项（P3 衔接）

* **已完成**：P2.1（MIR 效应/cp0/栈槽消除/内联）、P2.2（支配树类型传播/`named-let` 提升）、P2.3（进程内 QBE 1.3 + `NplDebugDesc` + `file:line:col` 源码位置表）、P2.4（`NplHandleScope`/Pin、BIBOP 16B 无头 Pair + Copying Nursery、`$npl_exec_ctx` TLS + 内联分配/写屏障/`set-car!`/`set-cdr!` + 内联安全点）。
* **延后至独立工具链/P3**：
  * vendored QBE 1.3 上游未实现 `Otail`（`tail call`），跨后端 ABI 改造风险高且 NPL 已有 `contify` + `tail.scm` 自循环消除与 CPS trampoline，留待 P3 统一评估。
  * `formal/` Lean 4（`Mir.lean`、Mangling 单射性与模块初始化 DAG 良基性证明）需在具备 Lean 4 / `lake` 工具链的环境中补充并校验。

### 5.2 P3 — 协作式 DAP、LSP、零 trampoline `call/cc` 与延后项

* **已完成**：
  * **零特权进程内 DAP Server**（`runtime/dap.c`、`runtime/dap-inspect.c`、`runtime/dap-json.c`、`tools/check_p3_dap.sh`）：基于 Safepoint 慢路径与 `NplDebugDesc`，支持 TCP/STDIO 接入、源码/函数/异常断点、单步（`stepIn`/`next`/`stepOut`）、OS 线程与虚拟线程检视、调用栈与运行时/GC 变量查看及 `evaluate`。
  * **NPL LSP Server**（`lib/npl/lsp.sld`、`lib/npl/lsp/transport.sld`、`lib/npl/lsp/analyzer.sld`、`tools/npl-lsp`、`tools/check_p3_lsp.sh`）：支持诊断（`publishDiagnostics`）、文档/工作区符号、跨模块定义跳转、引用查找、悬停提示、补全、重命名与格式化。
  * **原生栈拷贝零 trampoline `call/cc`**（`runtime/fiber.c`、`runtime/fiber_switch.S`、`lib/npl/fiber.sld`、`tools/check_p3_fiber_callcc.sh`）：基于 2 MiB `mmap` 护栏页纤程栈池、`rbp` 链重定位与 GC 栈扫描，实现 direct-safe 下单次与跨纤程多次重入的 `fiber-run` / `fiber-call/cc`。
* **延后/未启用项**：直出 `.wasm` 后端与可选 `nplc --release` LLVM IR 后端暂不实现。

## 6. 验收门禁（每阶段强制）

1. 所有新增/修改 `.c` / `.scm` / `.sld` 文件严格保持 `<= 800` 行。
2. 三代自举固定点：`./tools/check_current_fixed_point.sh --relay-codegen --keep`（`gen2 == gen3` 逐字节一致，同步更新 `bootstrap/current.ssa`）。
3. 完整回归：`./tools/check_full_compiler.sh`、`./tools/check_p13_separate_compilation.sh`、`./tools/check_p21_optimizations.sh`、`./tools/check_p22_mir_passes.sh` 及 `NPL_GC_VERIFY=100` 下 `nplc` vs `npli` 差分一致。
