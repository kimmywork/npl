# NPL GPU-Based UI Framework（`npl-ui`）全景架构设计文档 v2.0

> **基准代码状态**：`kimmywork/npl`（含 PR #20 异步 `io-poller` / `(npl sxml)`、PR #21 Lean 4 形式化验证、PR #22 写屏障内联 / 原子 `flags` / 无锁记住集 / $O(1)$ 虚拟线程调度与 Lean 运行时状态机校验）。
> **当前实施范围**：桌面端跨平台 GPU 渲染（macOS Metal / Windows DirectX 12 或 Vulkan / Linux Vulkan）。Mobile（iOS/Android）与 Web（WebGPU `<canvas>` / DOM）**不纳入当前实施任务**，仅在架构抽象边界与文末扩展备注中预留接口。

---

## 1. 设计目标与核心取舍

`npl-ui` 的目标不是把旧式 Web DOM 或重型面向对象 Widget 树搬进 Scheme，而是结合 **NPL 运行时的最新能力（非移动分代 GC、内联写屏障、SRFI 226 `(npl control *)`、虚拟线程 + `io-poller`、Lean 4 状态机验证）**，构建一套面向桌面端 120Hz（8.3ms 帧预算）的现代声明式 GPU UI 框架。

### 1.1 五大新型 GPU UI 框架交叉对比

| 维度 | GPUI (Zed) | Rune | NSH | MyGo / BUI | `npl-ui`（本设计） |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **定位与形态** | Rust 混合式（Retained Entity + Immediate Element） | Rust 声明式 + 自研 2D GPU 管线 | 极简原生 GPU 渲染原语 | Go/Zig 轻量跨平台立即/混合模式 | **分层架构**：C 轻量原生内核 + NPL 细粒度响应式层 + SXML/S-exp 组件层 |
| **状态与更新模型** | 显式 `cx.notify()` 驱动局部重绘（类似局部 VDOM） | 细粒度响应式 + 局部脏标记 | 手动管理状态与提交 | 立即模式每帧重建或轻量差分 | **细粒度 Signals（SolidJS/Vue 3 级别）**，直接复用 `(npl control *)` 实现自动追踪与作用域回收 |
| **组件声明方式** | Rust Builder 链式调用（`div().flex().child(...)`） | 宏/DSL 声明 | 函数式原语组合 | Struct/函数调用 | **SXML 风格 S-exp 声明式语法**（与 `(npl sxml)` 同构）+ `define-component` 宏 |
| **布局引擎** | Taffy（Flexbox + Grid） | Flexbox/自研布局 | 轻量盒模型 | Flexbox/约束布局 | **C/C++ 嵌入 Taffy（via C ABI）或自研精简 Flexbox/Grid 内核**，零 GC 分配热路径 |
| **GPU 抽象层** | 自研 Blade / Metal + Vulkan + DX11/12 | `wgpu` | Metal / Vulkan 薄封装 | `wgpu` / Sokol / SDL_GPU | **薄 C 封装 `wgpu-native`（或 `SDL_GPU`）+ 单一 Uber-Shader 2D 批处理管线** |
| **文本与排版** | CoreText / DirectWrite / Cosmic-Text | Parley / Swash | 系统字形栅格化 | FreeType + HarfBuzz | **HarfBuzz + FreeType（Linux）/ CoreText（macOS）/ DirectWrite（Windows）+ GPU 字形图集（Glyph Atlas）** |
| **为什么能避免“不如 Vue 2”** | 需要手动管理 `Entity` 和 `notify` | 响应式自动追踪 | 无高层响应式框架 | 立即模式易在复杂表单/状态树失控 | **编译期静态提升 + 运行期细粒度 Signal 订阅 + 无全树 VDOM Diff**，精准更新单节点属性/布局/绘制指令 |

### 1.2 核心设计原则

1. **三层硬隔离，C 层绝不碰 NPL 堆指针**：
   - **L0 Native Shell & GPU Kernel（C99 + 平台最小胶水）**：窗口、输入事件、Swapchain、Uber-Shader 批处理、字形图集、布局求解。所有 L0 句柄均通过 **generation-tagged 整数 Handle**（与 PR #20 `net.c` 的 `NplNetSlot` 租约模式一致）暴露给 Scheme，彻底规避 GC 跨界风险。
   - **L1 Reactive & Scene Runtime（纯 NPL + `(npl control *)`）**：细粒度 Signal 图、拓扑重算、Owner 生命周期树、SXML 到 Retained Scene Node 的编译与局部 patch。
   - **L2 Standard Component Library（纯 NPL S-exp 组件库）**：无头原语（Primitives）+ 主题令牌（Design Tokens）+ 标准桌面控件（Button、Input、ScrollView、VirtualList、SplitPane、Menu、Modal、DataTable）。
2. **充分压榨 PR #22 后的 NPL 运行时红利**：
   - 写屏障已内联且静态字面量零锁抖动：SXML 静态子树、样式关键字、组件模板全部落入静态只读字面量，帧更新零记住集开销。
   - `io-poller` 已有统一最小堆定时器与 $O(1)$ 虚拟线程调度：异步数据拉取、动画 Ticker、防抖/节流全部直接复用 `io-poller` + 虚拟线程，不另起调度器。
   - `symbol.c` 的 `!gc_excluded` 守卫提醒我们：**所有 GPU 渲染提交或平台原生回调（若运行在 `gc_excluded` 线程）严禁回调 Scheme 或触发 symbol intern**，事件必须通过无锁环形队列投递到 UI 主线程统一消费。

---

## 2. 总体分层架构

```mermaid
flowchart TB
    subgraph L2["L2: 标准组件库与生态 (lib/npl/ui/components/*)"]
        C1["无头原语 (Focus / Pressable / Scroll / VirtualList)"]
        C2["桌面标准控件 (Button / TextInput / Tree / Table / Menu)"]
        C3["Theme & Design Tokens (基于 SRFI 226 Parameter)"]
    end

    subgraph L1["L1: 响应式与声明式引擎 (lib/npl/ui/*)"]
        R1["(npl ui signal) 细粒度响应式图\n复用 (npl control marks/parameters/prompts)"]
        R2["(npl ui sxml) S-exp 组件宏与编译期静态提升"]
        R3["(npl ui scene) Retained Node Tree & Dirty Flags\n(LAYOUT / PAINT / TRANSFORM)"]
        R4["(npl ui async) 虚拟线程 + Suspense / ErrorBoundary"]
    end

    subgraph L0["L0: 原生 GPU 与窗口内核 (lib/npl/ui/native/*)"]
        N1["Window & Input Loop (AppKit / Win32 / Wayland-X11)\nEvent Ring Buffer -> UI Main Thread"]
        N2["Layout Engine (Flexbox / Grid 求解器, Arena 零 GC)"]
        N3["Text Shaping & Glyph Atlas (HarfBuzz + 系统字体)"]
        N4["2D GPU Renderer (wgpu-native / Metal / Vulkan / DX12)\nInstanced SDF Uber-Shader + Scissor Clip Stack"]
    end

    L2 --> L1
    L1 -->|"扁平命令缓冲区 / Bytevector + Handle"| L0
```

### 2.1 线程模型与 120Hz 帧循环

为保证 8.3ms 帧预算内零卡顿，同时严格遵守 NPL STW GC 与 `symbol.c` 的线程不变量：

- **UI 主线程（NPL Managed Thread）**：运行操作系统消息循环、消费事件队列、执行 Signal 脏传播、运行布局与生成扁平绘制指令数组（`Bytevector`），最后调用 C 原生层提交 GPU 帧。
- **异步工作池（NPL Virtual Threads + `io-poller`）**：网络请求（`(npl http)`）、文件读写（`(npl fs)`）、JSON/SXML 解析全部运行在虚拟线程上，完成后通过无锁队列写入 Signal 并调用 `ui-wake-main-loop!` 唤醒 UI 主线程（复用 `eventfd` / `EVFILT_USER` / `PostMessage`）。
- **GC 友好设计**：
  - 绘制指令（`DrawCmd`）和布局结果写入预分配的复⽤ `Bytevector` / 堆外 Arena，每帧热路径接近 **零堆对象分配**。
  - 在窗口等待下一个 VSync 或空闲阻塞 `poll_events` 前，C 层调用 `npl_gc_block_begin()` / `npl_gc_block_end()`，确保后台虚拟线程触发 Minor GC 时 UI 主线程不会拖慢 STW。

---

## 3. 深度复用 `(npl control *)` 构建细粒度 Signals 系统

NPL 已经完整实现了 SRFI 226 规范（`lib/npl/control/{marks,parameters,fluids,prompts,thread-locals,threads}.sld`）。这让 `npl-ui` 的响应式系统**无需任何全局可变变量 hack**，直接获得词法/动态作用域安全、尾调用安全、跨异步边界传播的工业级底座。

### 3.1 `(npl control *)` 到响应式原语的精确映射

| 响应式机制 | 复用的 NPL 模块与原语 | 实现原理与优势 |
| :--- | :--- | :--- |
| **自动依赖追踪（Observer Stack）** | `(npl control marks)`：`make-continuation-mark-key`、`with-continuation-mark`、`continuation-mark-set-first` | 计算 `computed` 或 `effect` 时，用 `with-continuation-mark` 把当前 Observer 节点压入当前续延帧；任意 `(sig)` 读取时通过 `continuation-mark-set-first` O(1) 获取最近订阅者并建边。**异常 unwind 或尾调用自动清理，绝不会泄漏全局 `current-observer` 指针！** |
| **无追踪读取（`untrack`）** | `(npl control marks)`：`with-continuation-mark observer-key #f ...` | 在当前帧覆盖 `observer-key` 为 `#f`，子树内所有 signal 读取均不建立订阅，退出自动恢复外层订阅者。 |
| **Owner 作用域与自动清理（`on-cleanup`）** | `(npl control marks)`：`owner-mark-key` | 类似 SolidJS 的 `createRoot` / `Owner` 树：组件挂载、条件分支（`ui-show`）、列表项（`ui-for`）创建子 Owner 并挂到 mark 上；内部创建的 `effect` / 订阅 / 定时器自动注册到当前 Owner，分支卸载时一键级联销毁。 |
| **批处理事务（`batch`）** | `(npl control parameters)`：`make-thread-parameter` + `parameterize` | 用 `batch-depth` 参数记录嵌套深度；`(batch (lambda () ...))` 内多次 `signal-set!` 只标脏不立刻重算，最外层 `batch` 退出时按拓扑序（Push-Pull / Glitch-Free）一次性 flush。 |
| **组件树 Context / Theme / FocusScope** | `(npl control parameters)` + `(npl control fluids)`：`make-parameter`、`parameterize`、`current-parameterization`、`call-with-parameterization` | **直接替代 React Context / Vue Provide-Inject**。组件定义 `(define theme (make-parameter default-theme))`，子树内读取自动沿动态链穿透；且在事件回调或异步任务创建时，用 `current-parameterization` 捕获快照，回调触发时用 `call-with-parameterization` 恢复，跨帧/跨虚拟线程上下文不丢失。 |
| **Suspense / ErrorBoundary / 模态中断** | `(npl control prompts)`：`make-continuation-prompt-tag`、`call-with-continuation-prompt`、`abort-current-continuation` | 组件渲染期遇到未就绪的异步资源（Resource）时，直接 `abort-current-continuation` 到最近的 `suspense-prompt-tag` 渲染 fallback，待虚拟线程加载完成写入 Signal 后自动重渲染；渲染期异常同理拦截到 `error-boundary-prompt-tag`，不崩整棵 UI 树。 |
| **每线程调度隔离** | `(npl control thread-locals)`：`make-thread-local`、`tlref`、`tlset!` | 存放每个 UI 线程私有的脏队列与调度器状态，多窗口独立线程互不干扰。 |

### 3.2 Signal 引擎的核心算法（Glitch-Free Push-Pull）

采用与 Vue 3.5 / Preact Signals / Alien-Signals 同代的 **Push-Pull 双向链表图 + 状态机（`CLEAN` / `CHECK` / `DIRTY`）**：

1. **写阶段（Push，纯标脏，零重算）**：
   - `signal-set!` 比较新旧值（默认 `equal?` 或自定义比较器），若未变直接返回。
   - 将直接下游 `computed` 标为 `DIRTY`，间接下游标为 `CHECK`，将受影响的 `effect` 推入当前线程的待执行队列（若不在 `batch` 中则立刻 flush）。
2. **读阶段（Pull，惰性求值，零 Glitch）**：
   - 读取 `computed` 时：若为 `CLEAN` 直接返回缓存值；若为 `CHECK`，先检查上游依赖版本号是否真变了——没变则直接恢复 `CLEAN`（**钻石依赖零冗余计算**）；若为 `DIRTY` 则在 `with-continuation-mark` 下重新求值并递增版本号。
3. **关键 API 示例（`(npl ui signal)`）**：

```scheme
(import (npl ui signal)
        (npl control parameters))

;; 基础状态、派生与副作用
(define count (make-signal 0))
(define doubled (make-computed (lambda () (* (count) 2))))

(define stop-log
  (create-root
    (lambda (dispose)
      (create-effect
        (lambda ()
          (display "doubled = ") (display (doubled)) (newline)))
      dispose)))

;; 批处理：只触发一次 effect
(batch
  (lambda ()
    (signal-set! count 1)
    (signal-set! count 2))) ; 仅输出 doubled = 4
```

---

## 4. SXML / S-exp 声明式组件模型与标准组件库累积机制

### 4.1 为什么 S-exp + SXML 是 NPL 最自然的 UI 语法

PR #20 已经把 `(npl sxml)` 纳入标准库，且 NPL 原生支持 SRFI 88 关键字（`flex:`、`bg:`、`on-click:`）与卫生宏（`syntax-rules`）。用 SXML 风格写 UI 具备三个天然优势：

1. **与 `(npl sxml)` 语法同构**：属性列表可用 SXML 经典 `(@ (key val) ...)` 或更简洁的 SRFI 88 关键字语法，编译期宏统一归一化为静态模板 + 动态绑定槽位。
2. **编译期静态提升（类似 Vue Vapor / SolidJS 编译模型）**：
   - 宏在展开阶段区分**静态属性**（字面量数字、字符串、颜色、固定布局样式）和**动态属性**（包含 Signal 读取或显式 thunk `(lambda () ...)`）。
   - 静态结构只创建一次 Retained Scene Node；动态属性只生成一条极轻量的细粒度 `create-effect` 直接 patch 该节点的单个字段（例如只改背景色 → 只标 `DIRTY_PAINT`，不触发布局重算！）。
3. **组件即普通 Scheme 过程，天然可组合、可积木式累积**：
   - 任何高阶组件、Render Props、Slot（命名插槽）、Scoped Style 都不需要发明特殊模板语法，直接是 Scheme 的函数、列表与 `parameterize`。

### 4.2 组件声明语法示例

```scheme
(import (scheme base)
        (npl ui)
        (npl ui signal)
        (npl ui components))

;; 1. 定义主题上下文（直接复用 SRFI 226 Parameter）
(define current-theme
  (make-parameter
    '((accent . #x3B82F6FF)
      (surface . #x1E1E2EFF)
      (text . #xCDD6F4FF)
      (radius . 8))))

;; 2. 声明式组件（类似 React Function Component，但仅挂载执行一次！）
(define-component (counter-card title: (title "Counter") initial: (init 0))
  (define count (make-signal init))
  (define label (make-computed (lambda () (string-append "Count: " (number->string (count))))))
  (define theme (current-theme))

  ;; SXML/S-exp 视图树：动态闭包由宏自动绑定为单节点细粒度 Effect
  `(box (direction: 'column
         gap: 12
         padding: 16
         radius: ,(cdr (assq 'radius theme))
         bg: ,(cdr (assq 'surface theme)))
     (text (size: 18 weight: 'bold color: ,(cdr (assq 'text theme))) ,title)
     (text (size: 14 color: ,(cdr (assq 'text theme))) ,(lambda () (label)))
     (box (direction: 'row gap: 8)
       (ui-button (label: "-" on-click: (lambda (_) (signal-update! count (lambda (n) (- n 1))))))
       (ui-button (label: "+" on-click: (lambda (_) (signal-update! count (lambda (n) (+ n 1)))))))))

;; 3. 条件与 Keyed 列表（复用 Owner 作用域，精确移动/复用 DOM-less Scene Node）
(define-component (todo-list items-sig)
  `(scroll-view (flex: 1)
     ,(ui-for items-sig
        key: todo-id
        render: (lambda (item-sig)
                  `(box (direction: 'row gap: 8 padding: '(6 12))
                     (ui-checkbox (checked: ,(lambda () (todo-done? (item-sig)))))
                     (text () ,(lambda () (todo-title (item-sig)))))))))
```

### 4.3 标准组件库的 4 层累积体系

为了让组件库像 Radix UI / shadcn / GPUI Components 一样可持续演进而不陷入样式耦合：

1. **Tier 0 — 渲染原语（Primitives）**：`box`、`text`、`image`、`canvas`（自定义 2D 矢量/Shader 绘制）、`scroll-view`、`portal`（浮层/弹窗挂载到窗口顶层）。
2. **Tier 1 — 无头交互原语（Headless Behaviors）**：`pressable`（hover/active/focus-visible 状态机）、`focus-trap`、`roving-tabindex`、`draggable`、`virtual-list`（只挂载视口内 $O(\text{visible})$ 个节点，支持十万行数据 120Hz 滚动）。
3. **Tier 2 — 桌面标准控件（Styled Components）**：`ui-button`、`ui-text-input`（含 IME 输入法组合、选区、剪贴板、撤销栈）、`ui-checkbox`、`ui-switch`、`ui-slider`、`ui-select`、`ui-tabs`、`ui-split-pane`、`ui-tree-view`、`ui-data-table`、`ui-menu`、`ui-dialog`、`ui-toast`。
4. **Tier 3 — 主题与设计令牌（Design Tokens）**：通过 `(npl control parameters)` 注入语义化颜色/间距/圆角/字体阶梯，切换暗色/亮色主题只需更新一个顶层 Theme Signal。

---

## 5. L0 桌面端原生内核与 GPU 渲染管线设计

### 5.1 GPU 后端选型：`wgpu-native`（首选）vs 自研薄封装

| 方案 | 桌面端覆盖 | C FFI 接入复杂度 | 二进制体积与依赖 | 结论 |
| :--- | :--- | :--- | :--- | :--- |
| **`wgpu-native`（C ABI 静态/动态库）** | macOS Metal、Windows DX12/Vulkan、Linux Vulkan | 极低（纯标准 `webgpu.h` C API，单一 WGSL Shader 跨三平台） | ~6–10 MB（可选动态链接） | **强烈推荐（MVP 首选）**：避开三套后端 API + 三套 Shader 编译器（MSL/HLSL/SPIR-V）的维护泥潭 |
| 自研 Metal + Vulkan + DX12 | 同上 | 极高（至少 15k+ LOC C/ObjC/C++ + Shader 交叉编译） | 最小（<1 MB） | 仅在未来有极端包体诉求时作为可替换 L0 后端 |

> **关键解耦点**：L1 Scheme 层只向 L0 传递**后端无关的扁平 `DrawCmd` Bytevector**，因此底层无论使用 `wgpu-native` 还是未来替换为自研 Metal/Vulkan 后端，L1/L2 的全部代码零修改。

### 5.2 单一 2D Instanced SDF Uber-Shader 批处理管线

借鉴 GPUI 与 Rune 的 2D 渲染核心思想，桌面 GUI 95% 的绘制需求可用 **3 条紧凑管线**完成，单帧 Draw Call 压在 **5–20 次**以内：

1. **Quad / SDF 管线（主力，1 次 Instanced Draw 覆盖大部分界面）**：
   - 每个实例（64–80 字节紧凑结构体）编码：`bounds (x,y,w,h)`、`corner_radii (4xf16)`、`fill_color / gradient`、`border_width & border_color`、`shadow_blur & offset`、`clip_rect_id`。
   - 片段着色器用解析式 Rounded-Rect SDF 一次完成抗锯齿圆角矩形、边框、渐变与高斯近似阴影，无几何细分顶点开销。
2. **Text / Glyph Atlas 管线**：
   - 文本由 HarfBuzz 整形（支持 CJK、Emoji、连字、双向文本），光栅化到动态装箱的 R8 / RGBA8（彩色 Emoji）GPU 纹理图集（Glyph Atlas，LRU 淘汰）。
   - 每个字形作为一个 Textured Quad 实例批量提交，与 Quad 管线共享 Scissor/Clip 栈。
3. **Image / Custom Path 管线**：
   - 位图/纹理贴图（RGBA8 纹理槽位）与按需矢量路径（图标/SVG/图表，先三角化或走 Vello/Lyon 风格缓存为纹理）。

### 5.3 增量脏标记与局部重算管线

每个 Retained Scene Node 维护 3 个位标志（对齐 PR #22 的原子/紧凑布局理念）：

- `DIRTY_LAYOUT`：仅当影响几何尺寸的属性（`width`/`height`/`padding`/`gap`/`text` 内容）变更时置位；向上冒泡到最近 `layout-boundary`（定宽定高容器可阻断冒泡），调用布局引擎增量求解。
- `DIRTY_PAINT`：颜色、边框、透明度、阴影变化时置位；**完全跳过布局求解**，直接重新编码该节点的 `DrawCmd`。
- `DIRTY_TRANSFORM`：滚动偏移（`scroll-y`）、平滑动画位移动画时置位；**既跳过布局也跳过节点重建**，仅更新层矩阵/偏移量。

### 5.4 窗口、输入与 IME（中文输入法）

- **窗口与事件抽象（`lib/npl/ui/native/platform_*.c`）**：
  - macOS：Objective-C 薄封装 `NSApplication` / `NSWindow` / `CAMetalLayer` / `NSTextInputClient`（原生中文 IME）。
  - Windows：Win32 `HWND` / `WM_IME_COMPOSITION` / High-DPI Per-Monitor V2。
  - Linux：Wayland（首选，支持 `zwp_text_input_v3`）+ X11 回退（或早期直接复用 `SDL3` / `glfw` 加速首版窗口层，再按需去依赖）。
- **Handle 租约安全**：所有窗口、纹理、字体句柄沿用 PR #20/#22 `net.c` 的 `gen + idx + active_ops` 租约表模式，销毁窗口时安全取消未决动画/事件等待，杜绝悬垂原生指针。

---

## 6. 工程化、测试与 Lean 4 形式化验证闭环

结合 PR #21 / #22 建立的工程底座，`npl-ui` 从第一天起就接入三层质量护城河：

1. **Lean 4 响应式图形式化模型（`formal/NplFormal/Ui/Signal.lean`）**：
   - 对 Signal Push-Pull 状态机建模，证明两条核心全称不变量：
     - **Glitch-Free（无毛刺）**：在 `batch` flush 后，任何 `effect` 绝不会观察到同一钻石依赖图中新旧不一致的中间状态。
     - **Ownership Disposal（无泄漏）**：销毁任意 Owner 节点后，其子树所有 `effect` 与订阅边均从全局依赖图中彻底摘除（零悬垂订阅）。
2. **Headless 软件/离屏测试模式（CI 可运行，无需物理显示器）**：
   - L1（Signal + SXML + Scene Diff + Hit-Testing + Focus 状态机）100% 可在纯无头模式跑单元测试与 `(npl test property)` 随机属性测试。
   - L0 渲染管线支持离屏纹理渲染（wgpu headless adapter / Lavapipe）做像素级 Golden Snapshot 回归。
3. **内置 DevTools Inspector（狗食化）**：
   - 利用 `(npl control marks)` 的 Owner 树和 Signal 依赖图，直接在 `npl-ui` 里用自己的组件写一个轻量悬浮 Inspector：实时查看节点树、布局盒模型、每帧耗时（Layout / Paint / GPU Submit）以及触发重绘的 Signal 源头。

---

## 7. 桌面端分阶段落地路线图（Implementation Roadmap）

> **扩展项备注（不在以下阶段任务内）**：
> - **Mobile（iOS Metal / Android Vulkan）**：未来只需新增 `platform_ios.m` / `platform_android.c` 触摸手势与虚拟键盘桥接，复用全部 L1/L2 与 `wgpu` 渲染管线；不在当前里程碑中实现。
> - **Web（WebGPU `<canvas>` / 可选 DOM 后端）**：未来可通过 WASM 编译 NPL 运行时并复用 `wgpu`（WebGPU）渲染至 `<canvas>`（图形一致性优先），或为 L1 Scene 层新增 DOM Patch 后端（无障碍/SEO 优先）；不在当前里程碑中实现。

### Phase 1 — L0 原生窗口 + GPU 2D 批处理最小闭环（第 1–2 周）
- 搭建 `lib/npl/ui/native/`（CMake 集成 `wgpu-native` + 平台窗口/事件层，支持 macOS Metal / Linux Vulkan / Windows DX12）。
- 实现 generation-tagged 句柄表、无锁事件队列、`npl_gc_block_begin/end` 阻塞集成与 `ui-wake-main-loop!`。
- 完成第一版 **SDF Quad Uber-Shader**（圆角矩形、边框、阴影、Scissor Clip 栈），在 Scheme 中通过扁平 `Bytevector` 提交 10,000 个动态矩形稳定跑满 **120 FPS**。

### Phase 2 — 布局引擎 + 文本整形与 GPU 字形图集（第 3–4 周）
- 接入 Flexbox/Grid 布局内核（C ABI 封装 Taffy 或精简 C Flexbox 求解器），实现 `DIRTY_LAYOUT` 增量边界重算。
- 集成 HarfBuzz + 系统字体后端（CoreText / DirectWrite / FontConfig+FreeType）与动态 GPU Glyph Atlas，完整支持 CJK、Emoji、多行折行、字号/字重与 HiDPI 清晰渲染。
- 实现点击命中测试（Hit-Testing）、鼠标滚轮与基础键盘焦点分发。

### Phase 3 — `(npl ui signal)` 响应式内核与 SXML 组件宏（第 5–6 周）
- 基于 `(npl control marks)`、`parameters`、`fluids`、`prompts` 实现完整 Push-Pull Signals（`make-signal`、`make-computed`、`create-effect`、`batch`、`untrack`、`create-root` / `on-cleanup`、`create-resource` + Suspense/ErrorBoundary）。
- 在 `formal/NplFormal/Ui/Signal.lean` 中完成 Glitch-Free 与 Owner 级联释放定理证明，并补充 `(npl test property)` 随机图属性测试。
- 实现 `(npl ui sxml)` 的 `define-component`、静态提升编译、`ui-show`、`ui-for`（Keyed 列表最小化移动），把细粒度更新接到 Retained Scene Node 的 `DIRTY_LAYOUT / PAINT / TRANSFORM`。

### Phase 4 — 文本编辑、IME 与桌面标准组件库 v1（第 7–10 周）
- 攻克桌面 GUI 最硬骨头：**`ui-text-input` / 多行编辑器内核**（光标、选区、原生中文 IME 组合框定位、剪贴板、撤销/重做栈）。
- 实现 Tier 1 无头原语（`pressable`、`focus-trap`、`scroll-view`、`virtual-list`、`portal`）与 Tier 2 桌面标准控件（Button、Checkbox、Switch、Slider、Select、Tabs、SplitPane、TreeView、DataTable、Menu、Dialog、Toast）。
- 实现基于 SRFI 226 `parameter` 的暗色/亮色 Theme Token 体系。

### Phase 5 — 异步生态打通、性能压测与狗食化应用（第 11–12 周）
- 打通 `(npl thread virtual)` + `(npl http)` + `(npl json)` + `create-resource` 异步数据流与动画 Ticker（基于 `io-poller` 最小堆）。
- 内置 `npl-ui` Inspector（节点树 + 帧耗时 + Signal 依赖高亮）。
- 用 `npl-ui` 构建 2 个真实桌面标杆应用验证架构完整性：**（1）实时日志/JSON 查看器（验证 10 万行 `virtual-list` + 异步流）** 与 **（2）轻量多标签代码/Markdown 编辑器（验证 IME + 布局 + 复杂快捷键与状态树）**。