# NPL-UI 补充施工规范：实时窗口重绘、SXML 动效语法与标杆示例升级

> **文档定位**：本文件为 `npl-ui-modern-visual-redesign.md` (v3.1) 的配套补充施工单，专项解决 **窗口实时缩放变形/延迟重绘、既有示例的响应式与性能缺陷、SXML 三层动效语法体系、以及全新 120Hz 综合标杆示例 `studio_showcase.scm`**。
> **依赖约束**：延续单一第三方依赖原则（仅 `wgpu-native` + OS 原生 API），所有新增 FFI 须按 4 处同步规范注册（`ui_ffi.c` + `lib/CMakeLists.txt` + `lib/npl/ui/package.meta` + `lib/npl/ui/native.sld` 静态/动态双分支）。

---

## 0. 执行状态（2026-12-12）

> 图例：✅ 已完成并验证；⚠️ 部分完成；⏳ 未实现。

| Prompt | 状态 | 现状 |
| --- | --- | --- |
| **E1** Live Resize + virtual-list + 两大示例 | ✅ 已完成 | macOS/Windows live-resize 回调与 C 端重排提交已落地；`virtual-list` 行内容改为绑定 item signal、长度变化自动 clamp、筛选重置滚动；`log_viewer` / `code_editor` 已重构；`tests/unit/ui_live_resize_vlist_test.scm` 通过 |
| **E2** SXML 三层动效语法 | ✅ 已完成 | `initial` / `animate` / `exit` / `while-hover` / `while-tap` / `transition`、`layout-id` FLIP、`ui-timeline` / `to` / `stagger` / `parallel`、`node-animate-spring-vel!`（C 端可打断 spring + 初速度注入）；新增 `tests/unit/ui_motion_test.scm` |
| **E3** 120Hz 综合标杆 Studio | ⚠️ 部分完成 | 已有：右上角 HUD（帧间隔 + 活跃动画数）、LiquidGlass 浮动工具条、100k `virtual-list-lazy` Stream 页、Inspector 内 Live WGSL 热编辑沙盒；未实现：可拖拽玻璃控制岛、可打断弹簧卡片栈、Blender 风格无限数值拖拽控件 |

**验证**：macOS / Linux UI 套件、ast-grep lint、library coverage 均通过；E2 动效测试覆盖可打断、EXITING 保活、FLIP 与并发 spring。

---

## 一、窗口实时缩放（Live Resize）无变形同步重绘

### 1.1 根因回顾
- **拖拽期间主循环被卡死**：macOS 拖拽边框时 `[NSApp sendEvent:]` 进入模态循环 `NSEventTrackingRunLoopMode`（Windows 进入 `WM_ENTERSIZEMOVE`），Scheme 的 `ui-run` 卡死在 `ui-window-poll`，直到松手才返回重绘。
- **旧帧被拉伸变形**：`lib/npl/ui/native/ui_platform_macos.m:334-338` 创建 `CAMetalLayer` 未设置 `contentsGravity`，默认 `kCAGravityResize` 将旧纹理强行拉扁/拉长铺满新窗口。

### 1.2 工程方案（macOS + Windows 同步落地）

1. **禁止拉伸旧帧（`ui_platform_macos.m`）**：
   - `win->metalLayer.contentsGravity = kCAGravityTopLeft;`
   - `win->view.layerContentsPlacement = NSViewLayerContentsPlacementTopLeft;`
2. **新增 C 端 `on_live_resize` 回调（`ui_internal.h` + `ui_scene.c` + 平台层）**：
   ```c
   typedef void (*NplUiLiveResizeFn)(void *userdata, int phys_w, int phys_h, float scale);
   void npl_ui_platform_set_live_resize_cb(NplUiPlatformWindow *win,
                                           NplUiLiveResizeFn cb, void *userdata);
   ```
   - 依赖 **C-Owned Retained Scene（`ui_scene.c`）**，重排与提交完全在 C 端完成、无需重入 Scheme 解释器。
   - **macOS**：
     - `windowWillStartLiveResize:` 设置 `win->metalLayer.presentsWithTransaction = YES;`（让新尺寸帧与窗口边框在同一个 CoreAnimation 事务中原子提交，彻底消除边缘撕裂与白边）。
     - `windowDidResize:` 立即同步 `win->metalLayer.drawableSize = CGSizeMake(phys_w, phys_h)`，调用 `on_live_resize` 执行 `backend->resize` + `ui_scene_layout_and_submit()`，同时仍推送 `NPL_UI_EVT_RESIZE` 以便松手后同步 Scheme 侧 `window-size-signal`。
     - `windowDidEndLiveResize:` 恢复 `win->metalLayer.presentsWithTransaction = NO;`（保持日常 120Hz 最低延迟）。
   - **Windows**：在 `WM_SIZE`（`wParam != SIZE_MINIMIZED`）中同样同步调用 `on_live_resize` 执行即时重排与提交。

---

## 二、既有示例与底层原语修复（Log Viewer + Code Editor）

### 2.1 修复 `virtual-list` 筛选不立即刷新与空白 Bug（`lib/npl/ui/primitives.sld`）
- **原 Bug（`primitives.sld:89-93`）**：`ui-for` 用行下标 `car`（`0..18`）作 Key，且内部 `(untrack (lambda () (signal-get pair-sig)))` 截断了响应式订阅，导致切换 `ALL/INFO/WARN/ERROR` 后老 Key 行完全不刷新，只有滚动出现新下标才刷新；且筛选结果变短时 `scroll-y-sig` 未 clamp，可能滚出末尾变空白。
- **修复规范**：
  1. `virtual-list` 支持两种数据源接口：
     - **向量/列表模式**：`(virtual-list items-src row-height viewport-height render-row [key-fn])`，行内绑定响应式 `item-sig`（禁止 `untrack` 截断）或支持外部 `key-fn`（如 `seq`）；
     - **按需惰性数据源模式（推荐 100k+ 场景）**：`(virtual-list-lazy count-sig item-at-fn row-height viewport-height render-row)`，仅对当前可见的 ~25 行调用 `(item-at-fn idx)`。
  2. 每当 `total` 变化或筛选条件变更时，自动将 `scroll-y-sig` clamp 到 `[0.0, max(0.0, total * row-height - viewport-height)]`（筛选按钮点击时重置为 `0.0`）。

### 2.2 重构 `examples/ui/log_viewer.scm`（消灭 10 秒白屏 / `npli` 卡死）
- **废除反模式**：严禁在 `log-viewer-app` 首帧前同步执行 `(make-initial-logs 100000)`（原实现同步分配 ~100 万个 Scheme 堆对象，导致 `nplc` 卡十几秒、`npli` 直接无法启动）。
- **真正 Reactive 的实现**：
  - 初始 100,000 条基准日志采用 **按需惰性生成（0ms 秒开）**：根据索引 `idx` 实时计算 `(make-log-entry idx)`，配合 `virtual-list-lazy`，无论 `nplc` 还是 `npli` 首帧都在 **< 20ms** 内点亮。
  - 筛选搜索采用 **后台 Virtual Thread 分块流式索引（`ui-spawn-async`）**：点击 `ERROR` 或输入关键词时，立即清空并显示首批匹配结果，后台每批扫描 5,000 条增量推给 `matched-indices-sig` 并 `ui-window-wake`，全程不阻塞主线程 120Hz 交互。

### 2.3 修复 `examples/ui/code_editor.scm` 光标定位与体验
- 光标与选区完全接入 `ui-text-x-for-col` / `ui-text-col-for-x`（彻底删除 `col * fs * 0.56` 估算）；
- 支持鼠标点击任意字符精确落位光标、双击选词、拖拽选区；
- `ui-text-area` 默认使用 `mono` 字体 + 左侧行号槽（Gutter）+ 当前行高亮 + 状态栏 `Ln/Col` 实时联动。

---

## 三、SXML / Scheme 三层动效与物理交互语法

借鉴 BUI（单 C 引擎 + Motion/Timeline 双范式）与 NSH 的设计，在 SXML 中提供 **零每帧 Scheme 回调** 的三层声明式动效 API（全部由 C 端 `ui_anim.c` 以 120Hz 驱动）：

### 3.1 层 1：节点级微交互声明（Motion 风格 SXML 属性）
```scheme
`(box ,(tw 'px-4 'h-9 'bg-elevated 'rounded-md 'border-default)
   (transition (bg 120 'ease-out)
               (transform 'spring 380 28)
               (opacity 150 'ease-out))
   (initial     (opacity 0.0) (scale 0.96) (translate-y 8.0))
   (animate     (opacity 1.0) (scale 1.0)  (translate-y 0.0))
   (exit        (opacity 0.0) (scale 0.97))
   (while-hover (scale 1.02) (bg ,(tok 'control-hover)))
   (while-tap   (scale 0.97) (bg ,(tok 'control-active)))
   (text "Confirm"))
```
- **可打断（Interruptible）**：动画运行中途状态反转（如鼠标快速移入移出），C 端 RK4 Spring 直接继承当前位置与瞬时速度，平滑折返绝不跳变。
- **退场保活（`exit`）**：节点被移除时，若声明了 `exit`，C 端先将其标记为 `EXITING` 播完退场动画再真正释放节点槽位。

### 3.2 层 2：共享布局自动补间 `layout-id`（FLIP）
- 给需要跨容器/跨位置滑动的元素添加 `(layout-id 'active-tab-pill)`。
- C 端 `ui_scene.c` 维护上一帧 `layout-id -> Rect` 哈希表；新帧 Layout 结束后，若该 `layout-id` 的位置/尺寸发生变化，自动施加初始逆偏移 `(old_x - new_x, old_y - new_y, old_w/new_w, old_h/new_h)` 并用 Spring 插值归零——**一行属性实现 Apple 风格 Segmented Control 胶囊丝滑滑动与卡片展开**。

### 3.3 层 3：S-exp 时间轴编排（`ui-timeline`）与手势速度直连
```scheme
(ui-timeline
  (stagger 35 card-nodes
    (lambda (c) (to c '((opacity 1.0) (translate-y 0.0)) 'spring 340 26)))
  (parallel
    (to toolbar '((translate-y 0.0)) 'spring 400 30)
    (to glass-island '((backdrop-blur 20.0) (glass-refraction 0.35)) 'tween 220 'ease-out)))
```
- **手势速度直连 Spring**：拖拽类组件（卡片、抽屉、SplitPane）在 `on-pointer-up` 时把 C 端采样计算的最近 3 帧平均指针速度 `(vx, vy)` 直接注入 `ui-node-animate-spring-vel!`，实现原生级惯性抛掷与磁吸回弹。

---

## 四、全新 120Hz 综合标杆示例：`examples/ui/studio_showcase.scm`

在一个沉浸式桌面窗口内集成 **5 个高辨识度交互模块** + **右上角常驻 120Hz 性能 HUD**（实时折线图显示 `Frame ms`、`Idle Submit: 0`、当前模式 `npli` / `nplc`、活跃动画数），直观展示框架的渲染上限与物理手感：

| 模块 | 展示的核心能力 | 交互设计 |
| --- | --- | --- |
| **1. 可拖拽 LiquidGlass 悬浮岛** | Kawase Dual Blur + 透镜折射/色散 + 菲涅尔高光 + 动态 WGSL | 底层流动 Mesh Gradient + 高对比文字/图标网格；上方悬浮一块可自由拖动的液态玻璃控制岛，内置实时滑块调节 `blur` / `refraction` / `rim`。 |
| **2. 可打断 Spring 卡片栈 + `layout-id` 胶囊** | C 端 120Hz RK4 弹簧 + 手势初速度 + FLIP 布局动画 | 拖拽卡片松手按初速度弹回或切牌；顶部 Segmented Tabs 胶囊用 `layout-id` 弹簧滑动，狂点切换中途丝滑折返不瞬移。 |
| **3. Blender 风格无限数值拖拽控件** | `canvas` 自绘 + 指针捕获/微调 + 即时物理反馈 | 类似 BUI/Blender 的参数胶囊：按住左右拖动无级微调 `stiffness`、`damping` 与单主色 OKLCH `hue`，全场主题与弹簧手感实时变化。 |
| **4. 100k 按需虚拟列表预览** | 0ms 首屏 + 亚像素 120Hz 滚动 + 瞬时筛选 | 复现按需数据源与平滑滚轮，配合 HUD 验证单帧 `< 2ms` 与静止 0 提交。 |
| **5. Live WGSL 热编辑沙盒** | `ui-text-area` 精确光标 + `(canvas)` + `ui-shader-reload!` | 左侧编辑 WGSL 片段代码，右侧 120Hz 实时生效；写错语法不崩溃，底部显示红色诊断条并安全回退默认 Quad。 |

---

## 五、可直接依次交给 Agent 执行的 3 阶段补充 Prompt

> **前置依赖**：请确保主规范 v3.1 的 **Prompt 0 → A → B1 → B2 → C** 已验收通过后，再按 **E1 → E2 → E3** 顺序执行本补充单（其中 E1 可在 Prompt A 完成后立即执行）。

### Prompt E1 — 窗口实时缩放同步重绘（Live Resize）+ 修复 `virtual-list` 与两大既有示例 ✅ 已完成

```
基于当前已完成的 C-Owned Retained Scene（ui_scene.c），完成窗口实时缩放同步重绘与既有示例修复（严禁引入任何新第三方依赖）：

【1. macOS / Windows 实时缩放无变形同步重绘】
- lib/npl/ui/native/ui_platform_macos.m：
  * 创建 CAMetalLayer 后立即设置 metalLayer.contentsGravity = kCAGravityTopLeft 与 view.layerContentsPlacement = NSViewLayerContentsPlacementTopLeft。
  * 新增 npl_ui_platform_set_live_resize_cb(win, cb, userdata)；在 windowWillStartLiveResize: 设置 metalLayer.presentsWithTransaction = YES，在 windowDidEndLiveResize: 恢复 NO；在 windowDidResize: 更新 metalLayer.drawableSize 并同步调用 cb(userdata, phys_w, phys_h, scale)。
- lib/npl/ui/native/ui_platform_win32.c：在 WM_SIZE（非最小化）中同步调用同一 on_live_resize 回调。
- lib/npl/ui/native/ui_ffi.c + ui_scene.c：在创建窗口并绑定 scene 后注册 on_live_resize，回调内直接 resize swapchain 并同步执行 C 端 ui_scene_layout_and_submit()（无需重入 Scheme）。

【2. 修复 virtual-list 筛选不立即更新与越界空白】
- lib/npl/ui/primitives.sld：
  * 修复 virtual-list 中 ui-for 使用下标作 Key 且 untrack 截断 pair-sig 订阅的 Bug，确保数据源变更时当前视口行立即响应重绘。
  * 新增按需惰性接口 virtual-list-lazy(count-sig, item-at-fn, row-height, viewport-height, render-row)，仅对可见行求值。
  * 数据源长度变化时自动将 scroll-y clamp 到合法范围，切换筛选时重置 scroll-y 为 0.0。

【3. 重构 log_viewer.scm 与 code_editor.scm】
- examples/ui/log_viewer.scm：删除首帧前同步执行 (make-initial-logs 100000) 的反模式，改为按需惰性 100k 数据源 + ui-spawn-async 分块流式筛选（首帧 < 20ms 点亮，npli 也可秒开）；点击 ALL/INFO/WARN/ERROR 立即刷新列表并重置滚动位置。
- examples/ui/code_editor.scm：接入 ui-text-x-for-col / ui-text-col-for-x 实现精确光标、鼠标点击定位与选区高亮，启用 mono 字体与行号槽。

【机器可执行验收门槛】
1. 新增 tests/unit/ui_live_resize_vlist_test.scm：
   - 模拟连续 10 次 resize 回调，断言每次均同步触发 resize+render 且输出尺寸严格匹配新宽高。
   - 测试 virtual-list 切换筛选条件（未发生任何滚动），断言第 0..5 行文本立即更新为筛选后的新内容。
   - 在 npli 下启动 log_viewer 初始化 100k 视图，断言首帧就绪耗时 < 100ms。
2. nplc 与 npli 全量单测 100% 通过。
```

### Prompt E2 — SXML 三层动效语法（`initial/animate/exit/while-hover/layout-id/ui-timeline`） ✅ 已完成

```
在 lib/npl/ui/native/ui_anim.c、ui_scene.c 与 Scheme 层（lib/npl/ui/anim.sld、sxml.sld）上实现完整的 SXML 三层声明式与编排式动效体系（全部由 C 端 120Hz 驱动，Scheme 零每帧回调）：

1. 节点级微交互声明（SXML 属性）：
   - 支持 (transition ...)、(initial ...)、(animate ...)、(exit ...)、(while-hover ...)、(while-tap ...)。
   - C 端实现可打断弹簧（Interruptible RK4 Spring）：中途目标变更时继承当前位置与速度平滑折返。
   - 实现退场保活（EXITING 状态）：带 exit 属性的节点被移除时先播完退场动画再回收节点槽位。

2. 共享布局 FLIP 动画（layout-id）：
   - C 端 ui_scene.c 维护上一帧 layout_id -> Rect 映射；新帧 Layout 后若同一 layout_id 的位置或尺寸变化，自动生成逆偏移并用 Spring 平滑过渡到新矩形。

3. S-exp 时间轴编排与手势初速度直连：
   - 在 lib/npl/ui/anim.sld 提供 (ui-timeline (stagger ...) (parallel ...) (to ...))。
   - 暴露 ui-node-animate-spring-vel!（4 处 FFI 同步注册），允许拖拽松手时把 C 端采样的指针瞬时速度 (vx, vy) 直接注入弹簧求解器。

【机器可执行验收门槛】
- 新增 tests/unit/ui_motion_test.scm：
  1. 可打断测试：动画行至 50% 时反转目标，断言下一帧位置连续无瞬跳且最终收敛至新目标。
  2. exit 保活测试：移除带 exit 动画的节点，断言动画未结束前节点仍参与绘制，收敛后自动销毁。
  3. layout-id FLIP 测试：同一 layout-id 从 x=0 切到 x=200，断言首帧渲染坐标从接近 0 平滑递增至 200。
  4. npli 下 20 并发弹簧动画跑 60 帧，断言平均单帧耗时 < 3ms 且 Scheme 回调触发次数 == 0。
```

### Prompt E3 — 构建 120Hz 综合标杆示例 `examples/ui/studio_showcase.scm` ⚠️ 部分完成

```
基于全新设计系统、三层 Theme（OKLCH 单主色派生）、(tw ...)、(canvas ...)、LiquidGlass、动态 WGSL 与三层动效语法，创建 examples/ui/studio_showcase.scm：

【必须包含的 5 个可交互模块 + 实时性能 HUD】
1. 右上角常驻 120Hz 性能 HUD（canvas 绘制实时帧耗折线图 + 显示 Frame ms / Idle Submit / npli or nplc / Active Anims）。
2. 可拖拽 LiquidGlass 悬浮控制岛：底层为动态 WGSL 流动 Mesh Gradient + 高对比网格文本；上方玻璃卡片可自由拖动并实时调节 backdrop-blur / glass-refraction / glass-rim。
3. 可打断弹簧卡片栈 + layout-id Segmented Tabs 胶囊滑块：支持拖拽卡片松手带初速度回弹、连续快速切换 Tab 丝滑折返。
4. Blender 风格无限数值拖拽控件：按住左右拖动实时调节弹簧 stiffness / damping 以及 OKLCH 主题主色相 Hue（实时换肤）。
5. Live WGSL 热编辑沙盒：左侧 ui-text-area 编辑 WGSL 片段代码，右侧 canvas 实时热重载渲染，语法错误时底部显示红色诊断条且不崩溃。

【机器可执行验收门槛】
1. 支持 --headless-png <out> 导出 2x HiDPI 截图，自动校验非全黑、无豆腐块、无崩溃。
2. 在 nplc 与 npli 两种模式下均可正常启动并完成 60 帧 headless 动画/热重载冒烟测试（平均帧耗 < 3ms）。
```
