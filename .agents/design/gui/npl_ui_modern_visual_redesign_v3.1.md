# NPL-UI 全栈架构重构、现代视觉设计系统与零歧义施工规范 (v3.1)

> **审查与施工基准**：`kimmywork/npl` PR #23（commit `221c4e2` + `5d6df95`，`lib/npl/ui/` 全量源码 + macOS 真机实测截图）。
> **依赖红线（Single-Dependency Policy）**：**仅引入 `wgpu-native` 这一个第三方依赖**。窗口/事件/IME/剪贴板/光标直连 OS 原生 API（macOS Cocoa / Windows Win32 / Linux X11-Wayland），字体排版与系统回退直连 OS 原生引擎（CoreText / DirectWrite-GDI / FreeType-Fontconfig），Flexbox 布局、Retained Scene、动画引擎与 2D 矢量路径全部自研 C99 实现，不引入 `taffy`、`Yoga`、`HarfBuzz`、`cosmic-text`、`winit`、`AccessKit` 等第三方库。
> **平台范围**：Desktop-First（macOS Metal / Windows DX12-Vulkan / Linux Vulkan；Mobile、Web 与无障碍树系统桥接作为后续扩展预留接口，不纳入本期实现任务）。

---

## 0. 实施决策与审阅修订（2026-12-10）

本节记录施工前与代码逐行核对后的最终决策；后文如与本机实现约定冲突，以本节为准。

### 0.1 已确认的实施决策

1. **C-Owned Scene 采用兼容外壳（推荐方案 A）**：保留 `scene.sld` 的公开 API 与节点语义，C 端逐步接管节点池、Layout、DisplayList、Hit-Test 与动画；Scheme 仍是节点属性与 Signal 的事实来源。现有 `sxml.sld` / `components.sld` / 测试通过同一层 API 平滑迁移，避免一次性重写 L1/L2。若后续基准证明必须进一步下沉，再演进为“Scheme 只持 handle”的方案 B。
2. **CI 不新增 `ui-gpu` job**：现有 CI 保持轻量；新增**不依赖 GPU/native 的 UI 单测**（theme、`(tw ...)`、纯布局/命中/几何逻辑）进入现有 CI；GPU 全量测试、像素断言与截图在 macOS 真机、Linux colima + Xvfb + lavapipe、以及 Windows 二次验证机器上完成。
3. **Linux 本期正式支持 X11**：Wayland 需要 xdg-shell、wl_seat、xkb、IME 等完整栈，留作后续独立阶段；本期不宣称 Wayland 已验证。
4. **文本范围**：本期保证 Latin + CJK；不引入 HarfBuzz，因此 Linux 上 Arabic/Indic 等复杂整形暂不支持，文档与示例不得暗示已支持。
5. **PNG 与像素验证**：自动化测试优先断言 raw RGBA；需要给人看的验收图使用自研的最小 PNG 编码器（stored deflate），不引入第三方图像库。
6. **性能门槛**：macOS 真机按 8.33ms/帧预算验收；colima + lavapipe 只做功能、像素与截图验证，不按 120Hz 硬指标判定。
7. **SDF 图标**：24 个图标使用手写/自绘路径数据；如引用 MIT 许可的路径数据，保留 attribution，但不引入图标库依赖。
8. **WCAG**：只对明确列出的配对（`text-on-surface`、`accent-fg-on-accent`）保证 AA；任意 seed accent 作为正文色时允许自动 clamp 明度。
9. **阶段提交**：按 Prompt 0 → A → B1 → B2 → C → D 推进；每个阶段结束提交、跑 macOS 与 colima 验证并给出截图，再进入下一阶段。

### 0.2 代码核对后的文档修订

1. **路径修正**：不存在 `lib/npl/ui/ui.sld`；交互帧循环在 `lib/npl/ui.sld`（约 132–190 行）。
2. **Hit-Test 现状**：`scene.sld` 已对子节点倒序遍历，并对 `clip` / `scroll-view` 节点做父级裁剪。Prompt 0 真正要补的是：Portal/Overlay 参与命中、命中后向父级查找最近 `focusable`、焦点变化同步 IME rect；不是重写整套 hit-test。
3. **macOS autoreleasepool**：`create_window` / `poll_events` / `wait_events` 已带 `@autoreleasepool`。仍缺主线程断言、`makeFirstResponder:`、`NSAppearance` 同步和 precise wheel 标记。
4. **GC block 边界**：`npl_gc_block_begin/end` 用于阻塞等待期间的 GC 停驻，当前 `ui-window-poll` 的 `wait_events` 已正确使用；不应无差别包裹普通 wgpu 初始化。
5. **文本 measure/shape 的字符串**：`native.sld` 包装层已 `string->utf8`；豆腐块主因是字体回退缺失、未按 HiDPI scale 光栅化、以及 atlas 帧内重置，不是 measure/shape 直接吃宽字符串。直接吃 `NplString` 的是 `ui-window-create` 标题。
6. **保序合批现状**：`ui_gpu_wgpu.c` 的 `push_batch` 已只合并相邻同类 batch，并按 batch 顺序提交；B1 应补测试与管线扩展，不需要推翻重写。
7. **文件规模**：`components.sld` 已 467 行，`ui_gpu_wgpu.c` 已 977 行；按 AGENTS 的 800 行软限制，新增 C Scene / Anim 与 shader 代码必须按职责拆分，不得堆成单文件。
8. **CI 测试跳过粒度**：纯 UI 测试（theme、`(tw ...)`、几何/命中）不需要 native，应继续在无 wgpu 的 CI 运行；只有 `libnpl_ui`/GPU 测试在缺失 native 包时跳过。
9. **文本 API 扩展**：`ui-text-measure` / `ui-text-shape` 增加逻辑缩放（HiDPI scale）与换行/省略模式参数；Scheme 侧通过 `ui-scale-factor` 参数注入，避免每个调用点手工传 scale。

### 0.3 Stage 0 落地记录（2026-12-10）

已完成并验证的止血项：

1. **标题 UTF-8**：`ui_ffi.c` 改用 `npl_c_string_internal`；新增 `ui-window-title` 供回归测试读取原生标题，`"NPL Studio — 中文 Title"` 在 macOS/Linux 均完整往返。
2. **文本排版**：`ui_text.c` 使用真实字体 ascent/descent + half-leading；glyph key/光栅化乘 HiDPI scale；macOS 使用系统 UI 字体 + `CTFontCreateForString` CJK 回退；Linux 增加 CJK fallback face；CoreGraphics 1px padding 按 floor/ceil 公式补偿；atlas 扩到 2048 且只在帧起始安全重置。
3. **输入链路**：命中叶子后向父级查找最近 `focusable`，点击空白清除焦点；Portal 先于主树倒序命中；点击/IME 提交链路由合成事件测试覆盖；macOS 创建窗口后设置 `makeFirstResponder`，Command/Control 快捷键使用字符码而不是硬件 keycode。
4. **滚动与空闲**：virtual-list 把 `scroll_y % row_height` 作为像素偏移；滚轮事件在 C 队列中按帧合并；`ui-run` 改为脏标记驱动，无脏且无动画时阻塞等待，不再 125Hz 空转提交。
5. **性能止血**：新增 C 级 `ui-f32-bits` / `ui-bits-f32`，替换纯 Scheme `log/expt` IEEE-754 编码；`flatten-tree` 改 O(N)；dirty 位运算改为固定三位算术；draw 文本支持单行截断 + 省略号。
6. **构建隔离**：QBE 复制到 `<build-dir>/qbe-src` 后构建，`build` 与 `build-linux` 不再共享 `external/qbe-1.3` 的 `config.h`/object；`build_npli.sh` 接受 `NPL_BUILD_DIR`。
7. **回归测试**：`tests/unit/ui_regression_test.scm` 覆盖焦点/IME、裁剪命中、Portal 顶层命中、UTF-8 标题、亚行滚动、空闲 0 提交、文本垂直居中、CJK 光栅化；macOS 与 Linux（Xvfb + lavapipe）下 `nplc`/`npli` 双绿。

已知留待后续阶段：Mono 字体族、逐字符光标定位（B1）、Linux X11 IME、Wayland、Windows 真机二次验证。

### 0.4 Stage A 落地记录（2026-12-10）

按“兼容外壳 A”完成 C-Owned Scene 的第一阶段：

1. **`ui_scene.c`**：新增按 Scheme node id 索引的 C 节点池，保存 layout spec、rect、scroll、transform、opacity、visual style、UTF-8 文本和四个 Spring 通道；不驻留任何 NPL 堆指针。
2. **增量同步**：`scene.sld` 只在节点 `DIRTY_LAYOUT` 时上传 100 字节 layout spec；文本/样式只在 `DIRTY_PAINT` 时上传 44 字节 style + UTF-8 文本；滚动/裁剪即时同步 meta。文本测量增加 128 项 LRU，回归测试可证明只改一个文本节点时只多测量 1 次。
3. **C 端 Layout / Hit-Test / Paint**：C 端复用 `ui_layout.c` 做完整布局；Hit-Test 在 C 端按倒序、clip、portal 顶层优先返回 node id；Paint 在 C 端直接生成 quad/glyph draw list（保序、clip、transform/opacity），不再由 Scheme 逐节点/逐字形编码。`on-paint` 自定义绘制暂未在 C Paint 中回放，文本光标/选区待 B1/E2.
4. **C 端动画**：新增 `ui-scene-animate-spring` / `ui-scene-tick` 与 tx/ty/scale/opacity 四通道；`ui-run` 每帧步进，有活跃动画时以 8ms 轮询，收敛后回到 500ms 休眠。SXML 的 `initial/animate/exit/while-hover/layout-id/ui-timeline` 留到 Prompt E2。
5. **性能基线**（macOS，`tests/unit/ui_scene_bench_test.scm`，1000 节点 + 20 Spring，tick+layout+paint，不含 GPU submit）：`nplc` 约 0.014ms/帧，`npli` 约 0.048ms/帧；Linux lavapipe 下 `npli` 约 0.13ms/帧。
6. **兼容性**：`scene.sld` 的公开 API、SXML、组件和既有测试保持可用；`ui-scene-bind-window`/live-resize、virtual-list key/lazy、log_viewer 秒开、code_editor 精确光标属于补充单 E1，紧随本阶段。

### 0.5 补充单 E1 落地记录（2026-12-10）

1. **Live Resize**：`ui_platform_*` 增加 live-resize 回调；macOS 设置 `contentsGravity = kCAGravityTopLeft`、`layerContentsPlacement`、`presentsWithTransaction`，`windowDidResize` 同步 `drawableSize` 并调用回调；Windows `WM_SIZE` 与 X11 `ConfigureNotify` 同样调用。`ui_scene.c` 在回调内直接 layout + paint + submit，不重入 Scheme；`ui-window-bind-scene` 在 `ui-run` 中绑定当前 scene root。
2. **virtual-list**：新增 `virtual-list-lazy`；行 key 可由 `key-fn` 指定，筛选后 key 变化会重新挂载行，修复“筛选后行不刷新”；数据源变短自动 clamp `scroll-y`，`reset-sig` 变化时回到顶部；亚行偏移保留。
3. **log_viewer**：删除首帧前 `make-initial-logs 100000`，改为 100k 按需 `make-log-entry`；筛选在 virtual thread 中分块扫描（每 5000 行 yield），结果回到主线程；初始视图 0 分配 100k 条目。
4. **code_editor / text-edit**：新增 `text-x-for-col` / `text-col-for-x` / `text-buffer-line-start`；文本区点击按字体实测宽度定位光标，caret 使用同一测量；on-paint 自定义绘制改由 C scene 缓存并在节点处回放，不再每帧执行 Scheme 回调。Mono 字体族、行号槽、当前行高亮仍归入 B1 文本引擎。
5. **验收**：新增 `tests/unit/ui_live_resize_vlist_test.scm`（10 次 resize 回调 + readback 尺寸、筛选即时更新、lazy 只物化可见行）。macOS/Linux，nplc/npli 双绿；Linux Xvfb 下用 `xdotool windowsize` 实拍确认窗口放大后内容同步重排无拉伸。

### 0.6 Prompt B1 落地记录（2026-12-10）

1. **WGSL 组织**：拆分为 `shaders/common.wgsl`、`quad.wgsl`、`glyph.wgsl`、`icon_sdf.wgsl`；`cmake/embed_shaders.cmake` 在构建期生成 `generated/ui_shaders_embedded.h`。设置 `NPL_UI_SHADER_DIR` 时优先读取磁盘 shader（开发期覆盖），无效文件回退内嵌版本；完整热重载 Pipeline API 留到 B2 动态 Material。
2. **Premultiplied Alpha**：Quad/Glyph/Icon fragment 输出 premultiplied RGB，BlendState 改为 `One / OneMinusSrcAlpha`。阴影、边框、文字边缘在透明底上不再发黑。
3. **SDF 图标（已被 B2 Lucide 替换）**：新增 `CMD_ICON` + `NplUiIconWire`、独立 `icon_sdf.wgsl` 管线与 `draw-icon!`，实现 24 个手绘矢量图标；B2 起 `draw-icon!` 改用 Lucide 路径，SDF 管线删除。
4. **文本 v2**：字体族参数（sans/mono）进入 measure/shape/style/atlas key；macOS 使用系统 fixed-pitch 字体，Windows 用 Consolas，Linux 加载 monospace face；文本区默认 mono；Glyph 增加 gamma 1.45 补偿。HiDPI scale、2048 atlas、帧起始重置沿用 Stage 0。
5. **验收**：新增 `tests/unit/ui_render_v2_test.scm`：遮挡保序、圆角透明、check/chevron/x-close SDF 像素、Mono 等宽测量；macOS/Linux nplc/npli 全绿。
6. **未纳入本阶段**：Quad v2 的 highlight/ring/gradient angle、SDF 图标接入组件库（D）、动态 WGSL Material 与完整热重载（B2）。

### 0.7 Prompt B2–D 落地记录与进度（2026-12-10 ~ 2026-12-12）

1. **2D Path 管线（已完成）**：新增 `ui_path.c`（自适应二次/三次贝塞尔细分、圆弧展开、Earcut 风格耳切填充、1px 外扩羽化边、三带描边与圆形连接/端点），`CMD_PATH` 按 16 字节顶点上传，`path.wgsl` 独立 `TriangleList` 管线，`(npl ui path)` 提供 `make-path`/`path-move-to!`/`path-line-to!`/`path-quad-to!`/`path-cubic-to!`/`path-arc!`/`path-close!`，`draw-path!` 完成命令流→顶点→DrawCmd 编码。
2. **GPU 后端拆分**：`ui_gpu_wgpu.c` 拆出 `ui_gpu_internal.h`、`ui_gpu_pipelines.c`（WGSL 加载与管线）、`ui_gpu_cmds.c`（DrawCmd 解析与缓冲增长），单文件回到 700 行以内。
3. **验收**：新增 `tests/unit/ui_path_test.scm`：五角星填充/外部透明、三次贝塞尔描边、半圆弧、亚像素羽化 alpha、建造器命令与重置；macOS `nplc` 全绿。Linux 与 B2 其余管线随后统一验证。
4. **Kawase LiquidGlass（已完成首版）**：新增 `CMD_GLASS` 与 `draw-glass!`；存在玻璃节点时先把场景渲染到 `scene_tex`，经 scene→1/2→1/4→1/8 三级 Kawase down + 两级 up 得到模糊背景，再 blit 到目标并绘制玻璃四边形。`glass.wgsl` 按圆角 SDF 梯度做边缘折射 UV 偏移、RGB 色散、glass tint、菲涅尔 rim 与 dither。验收 `ui_glass_test.scm` 覆盖模糊混色、rim 亮度与面板外保色。
5. **Lucide 矢量图标（替换手绘 SDF）**：引入 Lucide 1.89.0 的 24 个图标（ISC/MIT，`native/icons/LICENSE.lucide`），`tools/icons/gen_lucide_icons.py` 将 SVG path/circle 转成 24x24 命令表 `ui_lucide_icons.h`；`draw-icon!` 改走 `ui-icon-emit` + Path 管线，圆头圆角描边，默认 stroke 2（图标单位）。删除了 `CMD_ICON`/`icon_sdf.wgsl`/SDF 管线和手绘图形。验收 `ui_icons_test.scm`：24 个图标像素非空、plus/minus 与 chevron 上下方向、未知 id 快速失败。
6. **动态 WGSL Material API（已完成）**：`ui-shader-compile` / `ui-shader-reload!` / `ui-shader-destroy!`；用户只写 `fn npl_material(in: MaterialIn) -> vec4<f32>`，框架自动拼接 `common.wgsl`、顶点着色器、`@group(0)`（Uniforms + 材质存储 + `backdrop_tex`/sampler）、`MaterialIn` 与片元包装器（直通 alpha 自动预乘）。编译在惰性创建的 headless probe device 上用 `wgpuDevicePushErrorScope(Validation)` 验证：成功返回 id，失败返回诊断字符串且不崩溃；每个渲染上下文按 id+generation 懒建管线，reload 失败保留旧管线，未知/销毁 id 回退默认 Quad（输出 `p0.rgb`）。新增 `draw-material!` 与 `CMD_MATERIAL`；材质与玻璃一样走离屏场景+模糊合成，因此 `material_backdrop(uv)` 读到真实的 Kawase 背景。验收 `ui_material_test.scm`：合法编译、像素输出、reload 热更新、错误诊断字符串、失败 reload 保留、backdrop 混色、destroy 回退。
7. **场景级 Glass 与可拖拽示例**：`NplUiNodeStyle` 扩展 glass 字段（48→72 bytes），场景节点可用 `glass #t`、`glass-tint`、`glass-rim`、`glass-strength`、`glass-edge`、`glass-dispersion`；C retained-scene painter 直接发出 `CMD_GLASS`，无需 custom draw。新增 `examples/ui/liquid_glass.scm`：漂移色块/Kawase 背景上叠加可拖拽玻璃卡片与轨道玻璃球，spring 跟随、hover 增强、空闲浮动，支持 `--headless-ppm` 单帧导出；新增 `tests/unit/ui_scene_glass_test.scm` 像素验收。
8. **OKLCH 种子主题（C1）**：`make-theme-from-seed` 在 OKLCH 空间从单一 accent 派生 accent-fg/hover/active/subtle/focus-ring 与 5 级表面色，自动把 accent-fg-on-accent clamp 到 WCAG AA >= 4.5:1；新增 `extend-theme`、`theme-contrast`，`with-theme` 局部生效；`window-size-signal` 随窗口逻辑尺寸更新。
9. **`(tw ...)` 宏（C2）**：`lib/npl/ui/tw.sld` 用 procedural transformer 在展开期把 `'flex-row 'items-center 'gap-2 'px-3 'h-8 'bg-elevated 'border-default 'rounded-md 'shadow-sm` 等 token 编译成 props 列表；主题色/圆角生成 `(lambda () (tw-token '…))` 保持响应式；未知 token 触发 `syntax-error`。支持 margin/padding/gap 的 4px 刻度、flex、尺寸、颜色、边框、阴影、字体、clip/cursor。
10. **`(canvas ...)` Painter（C3）**：`lib/npl/ui/canvas.sld` 提供 quad/circle/line/icon/path/text/shader + clip/transform/opacity/save/restore；绘制命令进入 C retained custom display list，paint 函数在 dry 模式跟踪 signal 依赖并自动标脏；局部坐标 pointer/wheel/key 回调。image 与原生光标协议仍待补。
11. **示例**：`examples/ui/theme_lab.scm`（种子切换/对比度）、`tw_gallery.scm`（宏生成的卡片）、`canvas_paint.scm`（可交互画板）、`vector_playground.scm`（Lucide 图标 + Path 填充/描边动画）、`liquid_glass.scm`（拖拽玻璃）。
12. **Live-resize 动画修复**：原生窗口进入 resize 模态循环时（macOS AppKit / Win32 DefWindowProc），Scheme 主循环被阻塞，只有 C live-resize 回调在画帧，导致动画冻结后跳跃。现在 `npl_ui_scene_live_resize_cb` 先以墙钟 dt 调用 `npl_ui_scene_tick`，并新增 C-owned 正弦振荡通道 `node-oscillate!` / `node-oscillate-stop!`（优先于 spring，随 tick 持续更新）；liquid glass 示例的色块/卡片/球改为振荡通道，无 Scheme 定时器，缩放期间持续运动。Vector Playground 的 canvas 动画使用主循环执行时读取的墙钟时间（`current-jiffy`），排队帧不会回放旧时间；纯 Scheme canvas paint 在模态缩放期间仍无法重跑（C 动画通道不受影响）。`ui-scene-active-anims` 合并 spring 与振荡计数，节点销毁时回收计数。
13. **原生光标协议（完成）**：`ui-window-set-cursor` 支持 default/pointer/text/ew-resize/ns-resize/crosshair；macOS NSCursor、Win32 IDC + WM_SETCURSOR、Linux XCreateFontCursor/XDefineCursor；运行循环在 hover 变化时沿祖先链解析 `'cursor` 属性并只在变化时同步。`pressable` 默认 pointer，文本输入/区域默认 text，canvas 可显式指定 crosshair 等。
14. **首帧黑屏修复**：`ui-tick!` 只有拿到真实逻辑尺寸且 `ui-frame-submit` 成功后才清除 frame dirty；surface 获取失败时 backend 返回 -1 并保留 dirty，下一轮重试；`EVT-FOCUS` / `EVT-WAKE` 也会标脏，窗口首次显示/激活时主动补一帧。这修复了 nplc/npli 启动首屏黑、必须缩放窗口才重绘的问题。
15. **组件库 D 阶段首批**：新增 `ui-icon` 矢量图标组件；Checkbox 勾选、Select 下拉箭头、Tree 展开/收起、DataTable 排序、Dialog 关闭、Toast 语义图标全部替换为 Lucide 图标；按钮补齐 4 变体 × 3 尺寸与 3px 外扩 focus ring；Switch 改为 C spring 滑块；SplitPane 分隔条带 ew-resize 光标；Dialog/Toast portal 使用 `window-size-signal` 而非 1280×800；`ui-icon` 校验 id，`draw-icon!` 错误带 id/坐标尺寸信息。ScrollView 新增可见滚动条（track + 比例 thumb），并在 layout 尺寸变化时强制重建 custom draw 缓存（canvas/滚动条/光标）。
16. **Components Playground**：新增 `examples/ui/components_playground.scm`，顶部实时切换 accent/mode/radius/density，以及 Circular / Continuous（Apple squircle）圆角风格；两个内容列覆盖全部标准组件（按钮矩阵、表单、文本域、Tabs、Tree、DataTable、Menu、SplitPane、Dialog、Toast），并新增 Surfaces 卡片：场景级 Liquid Glass（Kawase 背景 + refraction/rim）与运行时编译的 WGSL material。整页可滚动。
17. **连续圆角（squircle）**：quad/glass SDF 增加 `corner` 通道，场景样式新增 `corner-style`（`continuous` / `circular`，默认继承场景级 `scene-corner-style!`）。`NplUiNodeStyle` 72→76 bytes，`NplUiQuadWire` 64→68 bytes，`draw-quad!` 记录同步为 72 bytes，避免 custom draw 解析错位。新增像素级 `tests/unit/ui_corner_style_test.scm`。
18. **滚动中的 custom draw**：`node-scroll-set!` 在滚动偏移变化时递归把带 `on-paint` 的子树标记为 DIRTY-PAINT，使 canvas/图标/滚动条按新的绝对坐标重建，修复滚动后 checkbox 勾选图标、材质卡片停留在旧位置的问题。`ui-icon` 使用声明的 `size` 绘制，避免动态重挂载在 layout 前以 0×0 绘制。
19. **组件库 D 阶段第二批**：`ui-tabs` 支持 `underline`（默认）/`segmented` 双风格；文本域多行模式增加等宽行号槽、当前行底色，并按行绘制多行选区；Toast 改为常驻 portal + C spring 淡入，新增 `node-transform-set!`（把初始 tx/ty/opacity 写入 C retained scene）；修复 portal 覆盖层从未绘制的问题（portal pass 现在绘制其子树），并在显示时强制重建子树 custom draw。新增 `examples/ui/studio_showcase.scm` 综合 Studio（侧栏树、分段 Tabs、split 编辑器/预览、Inspector、DataTable、状态栏、Dialog/Toast）。
20. **Prompt D 收尾**：`hello_window.scm` / `log_viewer.scm` / `code_editor.scm` 改为无缝面板 + 沉浸式标题栏 + 单行截断；`studio_showcase.scm` 增加 `(tw ...)` 头部/侧栏、实时 `(canvas ...)` 波形、LiquidGlass 浮动词条（C oscillator，resize 中继续漂浮）与 WGSL material 热重载。新增 `tests/unit/ui_e2e_click_test.scm`（真实 hit-test + mouse down/up 驱动文本更新）、`tests/unit/ui_visual_lint_test.scm`（无 ASCII 图标、无 1280/800 硬编码）。新增 `tools/ui_visual_gate.sh` + `tools/ui_visual_gate.py`：`hello_window` / `log_viewer` / `code_editor` 三个示例 2x headless 渲染，校验尺寸、黑屏、空帧、纯黑边框、内容占比与 hello 按钮文字居中（ink box ≤2 逻辑 px）；`studio_showcase` 因 lavapipe/无窗口 glass+material 限制改用 Xvfb 交互截图核对。
21. **组件便捷层与字体覆盖**：新增 `glass-panel` / `surface-panel`（`surface-panel` 随主题 `surface-material` 自动切换 LiquidGlass）与 `(tw 'glass)` / `(tw 'glass-strong)`；新增 `ui-text-missing-glyphs`（macOS CoreText / Linux FreeType / Win32 GDI）与 `tests/unit/ui_font_coverage_test.scm`，把豆腐块检测从人工核对变成可测试能力。
22. **`(canvas ...)` image 纹理支持**：`ui-image-create`（tightly packed 8-bit RGBA bytevector）/ `ui-image-destroy`；`draw-image!` / `painter-image!`；C `CMD_IMAGE` decode；per-context `NplUiImageGpu` cache；`image.wgsl`；ordered `kind=3` batches；UV + tint；`tests/unit/ui_image_test.scm`。不含 PNG/JPEG 解码、mipmap 与纹理动画。

### 0.8 当前实现进度总览（2026-12-12）

**总进度：Prompt 0 / A / E1 / B1 / B2 / C / D 均已完成并提交；`(canvas ...)` packed RGBA8 image 纹理已实现。PNG/JPEG 解码不是 Canvas Painter 的隐式要求。**

> 图例：✅ 已完成并验证；⚠️ 已实现但受环境/平台限制；⏳ 未实现。

| 阶段 / 模块 | 状态 | 主要交付 |
|---|---|---|
| Stage 0 | ✅ 已完成 | 输入编辑、字体居中、标题、首帧黑屏、滚动与崩溃修复 |
| A | ✅ 已完成 | C-owned retained scene、局部脏传播、120Hz spring / oscillator |
| E1 | ✅ 已完成 | WGSL 路径管线、Lucide SDF/Path 图标、Kawase LiquidGlass |
| B1 | ✅ 已完成 | WGSL 源码目录、保序合批、HiDPI 文本、场景画质 v2 |
| B2 | ✅ 已完成 | 2D Path、Kawase glass、动态 Material API、场景 glass |
| C | ✅ 已完成 | OKLCH 种子主题、`(tw ...)`、`(canvas ...)`、image 纹理、原生光标 |
| D | ✅ 已完成 | 组件库重构、4 个示例、端到端截图/点击/字体门槛 |
| `(canvas ...)` image 纹理 | ✅ 已完成 | `ui-image-create` / `ui-image-destroy` + `painter-image!` + `draw-image!`；persistent packed-RGBA8 texture；ordered image batch；`ui_image_registry.c` + `image.wgsl` + `ui_image_test` |
| Windows 真机验证 | ⚠️ 待验证 | macOS/Linux 已过；Windows 由用户真机跑 UI 套件 |
| Studio 2x headless 截图 | ⚠️ 部分 | hello/log/code 自动 2x gate；studio 用 Xvfb 交互截图 |
| 补充单 E1 / E2 / E3 | ✅ / ✅ / ⚠️ | E1 live-resize + vlist；E2 SXML 动效；E3 Studio 部分模块（详见 addendum） |

**Prompt D 验收状态**

| 验收项 | 状态 | 证据 |
|---|---|---|
| 清除 ASCII 假图标 | ✅ | `ui_visual_lint_test` + `ui-icon` |
| 组件全量重构 | ✅ | button / input / text-area / switch / split / tabs / dialog / toast |
| 3 个旧示例重构 | ✅ | `hello_window` / `log_viewer` / `code_editor` |
| Studio 综合 Showcase | ✅ | `studio_showcase.scm`：tw、canvas 波形、glass 工具栏、material 热重载 |
| 合成点击闭环 | ✅ | `ui_e2e_click_test.scm`（hit-test + down/up + 文本断言） |
| 全量单测 | ✅ | macOS/Linux UI 套件 + 新增 portal/corner/e2e/lint/surfaces/font |
| 2x 截图 + 黑边/空帧/居中 | ✅（3 示例） | `tools/ui_visual_gate.sh` / `.py`；studio 交互截图 |
| 120Hz bench | ⚠️ 本地 | macOS Metal 3.12ms；Linux lavapipe 47.8ms（软件光栅参考） |

**当前提交与 CI**

- `4177a75`：视觉 gate 接入字体覆盖检查
- `8ce0e50`：glass/surface 便捷组件 + `ui-text-missing-glyphs`
- `5b881a8`：示例重构、Studio 效果、e2e/截图 gate
- 最近 CI：run `48843461606` ✅

---

## 一、macOS 真机实测截图与源码交叉诊断（根因总表）

结合 3 张 macOS 真机截图（Hello Window、100k Log Viewer、Code & Markdown Editor）与 PR #23 源码逐行核对，所有问题均已定位到精确 `file:line`：

### 1.1 控件字体排版完全没对齐（偏上贴顶 + 同行基线抖动）

1. **缺失 Half-Leading，全部额外行高堆在底部（`lib/npl/ui/native/ui_text.c:371, 401-403, 414-415, 444`）**：
   - 测量返回 `line_h = px * 1.35f`（14px 字即 `18.9px`），Flex 按 `18.9px` 居中；但绘制时硬编码 `ascent = px * 0.82f`（`11.48px`）且直接画在 `cur_y + ascent - bearing_y`，把 `line_h - (ascent + descent) = 0.31 * px`（约 **4.5px**）全部留在底部，未做 `half_leading` 上下均分，导致每个按钮、输入框、Tab 里的字整体向上飘 4–5px。
2. **macOS CoreGraphics 1px Padding 与 `floor`/`ceil` 不对称（`ui_text.c:299-313`）**：
   - 位图分配 `w = ceil(bbox.w) + 2, h = ceil(bbox.h) + 2`，绘制点偏移 `+1.0`，但回写的 `bearing_x`/`bearing_y` 未补偿 `1px` 且 `ceil(a+b) != floor(a)+ceil(b)`，造成同行字母（如 `Clicked 0 times`）上下跳动 1–2px。
3. **Retina 模糊 + 中文豆腐块 `□ □` + 无等宽字体 + 长行换行叠字（`ui_text.c:286-292, 370, 413, 437`）**：
   - 未乘 HiDPI `scale` 光栅化；macOS 硬编码 `HelveticaNeue` 且无 `CTFontCreateForString` 回退；无 Mono 字体；Log Viewer 长 JSON 行强制逐字换行且无单行截断/行裁切，直接叠到下一行。

### 1.2 窗口标题截断为 `"N"` 与白色标题栏

- **宽字符串截断（`lib/npl/ui/native/ui_ffi.c:57-63`）**：`"NPL Studio — Code & Markdown Editor"` 含非 ASCII `—`（U+2014），在 NPL 中为 UTF-32 宽字符串（`NPL_FLAG_WIDE = 2`，见 `runtime/npl-flags.h:9`）。`ui_ffi.c:60` 直接 `memcpy(title_c, title_s->data, title_s->length)`，小端序 `'N'` 为 `4E 00 00 00`，被 `NSString stringWithUTF8String:` 截断为 `"N"`。
  - **精确修复符号**：直接调用 `runtime/npl.h:522` 已导出的 `char *npl_c_string_internal(const NplString *string)`（返回 `malloc` 分配的 NUL 结尾 UTF-8 字符串，调用方 `free`）。
- **白色标题栏（`ui_platform_macos.m:323-328`）**：未同步 `NSWindow.appearance`（`NSAppearanceNameDarkAqua` / `NSAppearanceNameAqua`），也不支持透明沉浸式标题栏。

### 1.3 Text Input / Text Area 完全无法编辑（3 处叠加 Bug）

1. **`lib/npl/ui/scene.sld:433-438`**：`EVT-MOUSE-DOWN` 命中测试仅检查叶子节点 `hit` 是否有 `'focusable`，从未沿 `node-parent` 向上查找 `focusable` 祖先。点击输入框命中内部 `(text ...)`，`focused` 恒为 `#f`，所有键盘和 IME 事件被直接丢弃。
2. **`lib/npl/ui/native/ui_platform_macos.m:352`**：仅调用 `[win->window makeKeyAndOrderFront:nil]`，漏掉 `[win->window makeFirstResponder:win->view]`，焦点停留在 `NSWindow` 而非 `NSTextInputClient`。
3. **快捷键与 IME 路径**：`keyDown:` 中 `Cmd+A/C/V/X/Z` 不可被 `interpretKeyEvents:` 吞掉；普通输入与中文 IME 提交须完整闭环到 `text-edit.sld`，且光标移动时必须实时调用 `ui-window-set-ime-rect` 让系统候选框紧贴光标。

### 1.4 Log Viewer 按行跳动与几十 ms 延迟 + `npli` 极度卡顿/崩溃

| 瓶颈 | 精确位置 | 影响量化 |
| --- | --- | --- |
| **无条件 125Hz 空转提交塞满 Metal FIFO** | `lib/npl/ui/ui.sld:118-140` | 静止时每 8ms 仍全树重绘并 `ui-frame-submit`，Metal 2–3 帧 FIFO 满载导致真实点击排队 **24–40ms**。 |
| **纯 Scheme `log`/`expt` 编解码 IEEE-754 Float** | `lib/npl/ui/native.sld:90-134` | 每次 `bv-set-f32-le!` 都用纯 Scheme `log`/`expt` 计算浮点位表示！Log Viewer 每帧约 **12,000+ 次浮点写入**，直接把 `npli` 拖垮至 >100ms/帧！ |
| **每帧每字符 Scheme 写 12 次 bytevector** | `lib/npl/ui/draw.sld:141-158` | 每帧对所有可见文本跑 Scheme 循环编码字形（~18,000 次写入/帧）。 |
| **递归位运算 & $O(N^2)$ 展平 & 零文本缓存** | `lib/npl/ui/scene.sld:43-59, 195, 259` | 递归逐位 `bit-or`/`bit-and`；`flatten-tree` 用 `append`；每次 Layout 全量重测文本。 |
| **缺失亚行偏移与精准滚轮合并** | `lib/npl/ui/primitives.sld:67-107` + `ui_platform_macos.m:209` | 未设 `-(modulo sy row-height)` 偏移导致整行跳变；未区分 `hasPreciseScrollingDeltas`；未合并帧内滚轮。 |
| **`npli` 建窗崩溃隐患** | `ui_ffi.c:39-88` + `ui_platform_macos.m` | 宽字符串越界/截断、缺少 `@autoreleasepool` 与主线程校验、`wgpu` 初始化未包 `npl_gc_block_begin/end`。 |

---

## 二、全栈五步闭环架构与工程契约（确保 `npli` 稳跑 120Hz）

### 2.1 自绘保留模式五步闭环与 C/Scheme 边界

吸收成熟自绘保留模式框架的五步闭环（**DSL → Retained Tree + Signal → 局部脏标记 Layout + Text Measure → 与 GPU 解耦的 DisplayList + 保序合批 → 休眠事件循环 + 倒序裁切 Hit-Test + 事件冒泡 + 焦点/IME**），并严格划分职责——**声明与状态留在 Scheme，每帧热路径留在 C**：

```
┌─────────────────────────────────────────────────────────────────────────┐
│ L2 现代组件库 & 设计系统 (Scheme: theme.sld, tw.sld, canvas.sld,        │
│    components.sld, primitives.sld)                                      │
│ • 三层 Theme（Seed 种子 -> OKLCH 派生 -> 局部覆盖）+ 编译期 (tw ...) 宏  │
│ • 12+ 现代标准组件（零 ASCII 假图标）+ 一等公民空白自绘原语 (canvas ...)   │
├─────────────────────────────────────────────────────────────────────────┤
│ L1 声明式信号与增量同步层 (Scheme: signal.sld, ui.sld, scene.sld)        │
│ • 复用 (npl control *) / SRFI 226 Signals，多状态修改自动 batch 合并     │
│ • 只做增量节点属性 FFI 同步（每交互 ~5–20 次调用，< 1.5ms @ npli）        │
│ • 禁止在 120Hz 帧循环中遍历全树、禁止逐字形编码、禁止纯 Scheme f32->bits  │
├─────────────────────────────────────────────────────────────────────────┤
│ L0.5 C-Owned Retained Scene & 120Hz 动画核 (C99: ui_scene.c, ui_anim.c) │
│ • 平面节点池（Generation Handle，O(1) 访问，零 NPL 堆指针驻留 C）         │
│ • 局部脏标记沿 parent 向上传播：未脏子树直接复用上次 Layout 与 DisplayList│
│ • 文本度量回调 + LRU 缓存（解决“高度取决于可用宽度”的文本谈判）            │
│ • 倒序遍历 + 严格遵守 Clip Rect 的 Hit-Test + 事件冒泡 + Tab 焦点遍历     │
│ • C 端 120Hz RK4 Spring / Cubic-Bezier / OKLab 动画步进（不唤醒 npli！） │
│ • C 端亚行像素滚动驱动（仅首行索引变化时通知 Scheme 更新 virtual-list）   │
├─────────────────────────────────────────────────────────────────────────┤
│ L0 平台壳 & wgpu-native GPU 渲染核 (C99/ObjC: ui_platform_*,            │
│    ui_gpu_wgpu.c, shaders/*.wgsl, ui_text.c, ui_ffi.c)                  │
│ • 逻辑像素布局 + 物理像素渲染（动态响应显示器 DPI 变化）                   │
│ • 与 GPU 解耦的 DisplayList + 严格保序合批（Ordered Run-Length Batch）   │
│ • Linear Premul + 5 管线（Quad v2 / Glyph / SDF Icon / Path / Glass）   │
│ • 独立 .wgsl 源码 + CMake 自动嵌入 + 开发期热重载 + 动态 Material API    │
└─────────────────────────────────────────────────────────────────────────┘
```

### 2.2 关键图形与交互不变量（从根源消灭常见框架坑）

1. **事件循环休眠 + 多状态合并重绘**：无事件且无活跃动画时阻塞休眠（0% CPU、0 帧提交）；同一次点击若修改多个 Signal，通过 `batch` 合并为帧末唯一一次 Layout + DisplayList + Submit。
2. **局部脏标记向上传播（Skip Clean Subtree）**：节点文本/样式变更时标脏自身并沿 `parent` 向上传播 `DIRTY_LAYOUT` / `DIRTY_PAINT`；未脏子树直接跳过测量与绘制命令重建。
3. **保序合批（Order-Preserving Batching）**：严禁跨 Z-Order 把“矩形、文字、矩形、文字”强行合并成“先画两矩形再画两文字”导致遮挡错乱！`ui_gpu_wgpu.c` 必须按 DisplayList 顺序合并**相邻同类实例**，遇到图元切换、Clip 切换或自定义 Shader 切换时开启新批次。
4. **倒序且遵守裁剪的 Hit-Test + 事件冒泡 + Tab 焦点**：
   - Hit-Test 按绘制顺序**倒序**遍历（Portal/Overlay 浮层优先于主树），若点击坐标落在父容器的 `clip_rect` 之外，直接剪枝不进入该子树（防止滚动视口外被裁掉的列表项误接点击）。
   - 事件从命中的最深节点沿 `parent` **向上冒泡**，依次触发 `on-pointer-*`、`on-wheel`、焦点归属（找到最近 `focusable` 祖先）和系统鼠标指针（找到最近 `cursor` 祖先）。
   - 内置 `Tab` / `Shift+Tab` 顺序切换窗口内 `focusable` 节点焦点，聚焦变更时自动触发 `ui-window-set-ime-rect`。

### 2.3 120Hz 帧预算硬指标（8.33ms 预算）

| 阶段 | 执行位置 | `npli` 目标 | `nplc` 目标 | 关键机制 |
| --- | --- | --- | --- | --- |
| 事件排空 + 移动/滚轮合并 | C | `< 0.05 ms` | `< 0.05 ms` | 同帧多次 `MouseMove`/`Wheel` 合并 |
| Signal 计算 + 增量 FFI | Scheme | `< 1.50 ms` | `< 0.10 ms` | 仅在交互/数据变更帧执行；动画与亚行滚动帧为 `0 ms` |
| C 端动画步进 + 局部 Layout | C | `< 0.15 ms` | `< 0.15 ms` | 脏子树重算 + 文本度量 LRU 缓存命中 |
| C 端 DisplayList 生成 + 上传 | C | `< 0.25 ms` | `< 0.25 ms` | 零 Scheme 字节循环、零 `f32->bits` |
| `wgpu` 保序合批提交 | C | `< 0.35 ms` | `< 0.35 ms` | 持久 BindGroup 复用 |
| **交互/动画总计** | **C + Scheme** | **`< 2.30 ms`** | **`< 0.90 ms`** | **120Hz 留足 3x 余量** |
| **空闲静止帧** | **休眠阻塞** | **`0 ms` (0 提交)** | **`0 ms` (0 提交)** | 阻塞在 `wait_events`，由 `ui-window-wake` 唤醒 |

### 2.4 编译器/运行时调整边界 & 4 处同步注册规范

* **编译器边界（本轮不改 `nplc` 后端，只补 2 个最小运行时原语）**：
  - **本轮必做**：(1) 在 `ui_ffi.c` 提供原生 C 级 `f32`/`u32` 打包原语，替代 `native.sld:90-134` 的纯 Scheme `log`/`expt`；(2) 位运算全部走内置 C 原语；(3) 阻塞等待与 `wgpu` 初始化严格包裹 `npl_gc_block_begin/end`。
  - **留作后续扩展（v4+）**：`nplc` 局部 `unboxed f32/f64` 寄存器分配与 SRA、`(tw ...)` 常量二进制块折叠、`npli` 字节码 VM 化。
* **NPL 原生包 4 处同步注册规范（防 `npli` 断链）**：每新增 C 文件或 `npl_ui_*` FFI 函数，必须同步更新：
  1. `lib/npl/ui/native/ui_ffi.c` + `ui_internal.h`（所有 `NplString` 必须用 `runtime/npl.h:522` 的 `npl_c_string_internal` 转 UTF-8 并 `free`）；
  2. `lib/CMakeLists.txt`（`_npl_ui_sources` 第 208 行起）；
  3. `lib/npl/ui/package.meta`（`(sources ...)` 与 `(bindings ...)`）；
  4. `lib/npl/ui/native.sld`（`(export ...)` + `(cond-expand (npl-native-linked ...))` 静态分支 + `(else (ffi-procedure ...))` 动态分支 + 封装函数）。

---

## 三、NPL Studio Design System：三层可定制 Theme + 编译期 `(tw ...)` 宏

### 3.1 三层 Theme 架构（支持单主色一键换肤 + 局部精细覆写）

1. **Layer 1：Seed 种子参数（`make-theme-from-seed`）**：
   - `mode`：`'dark` | `'light` | `'system`（跟随 OS 自动切换并同步 macOS 标题栏）
   - `accent`：单个主题主色（如 `#x5E6AD2FF` Indigo / `#x10B981FF` Emerald / `#xF97316FF` Orange）
   - `neutral`：中性灰倾向（`'pure` 纯灰 / `'tinted` 自动混入 3%–5% 主色相的氛围灰 / `'slate` / `'stone`）
   - `radius-scale`：圆角风格（`'sharp` 0–2px / `'default` 6–8px / `'rounded` 10–12px）
   - `density`：桌面信息密度（`'compact` 26px / `'comfortable` 32px / `'spacious` 38px）
   - `surface-material`：材质风格（`'solid` / `'elevated` / `'liquid-glass` + `glass-strength 0.0..1.0`）
   - `font-sans` / `font-mono` / `ui-scale`（全局缩放 `0.85..1.5`）
2. **Layer 2：OKLCH 单主色自动派生引擎**：
   - 在感知均匀的 **OKLCH** 空间派生（绝不用 HSL），确保任意主色都天然满足 WCAG AA `>= 4.5:1`：
     - `accent-hover` / `accent-active`：`L ± 0.06`；`accent-subtle` / `focus-ring`：同 `(L, C, H)` 分别配 `16%` / `50%` 透明度；
     - `accent-fg`（主按钮文字）：按 OKLCH 感知明度自动选择纯白 `#FFFFFFFF` 或深炭 `#0C0D10FF`；
     - `bg-canvas` 到 `bg-overlay` 5 级表面：锁定 Dark 明度阶梯 `L = 0.14 → 0.28`（Light `0.96 → 1.0`），`'tinted` 模式下混入极低彩度 `C = 0.008` 的主色相 `H`。
3. **Layer 3：精细覆写与局部子树主题**：
   - `(extend-theme base-theme 'bg-surface #x151821FF 'font-mono "JetBrains Mono")` 覆写任意单个 Token；
   - `(with-theme light-theme ...)` 支持局部子树独立主题（如深色 IDE 中嵌浅色预览区）。

### 3.2 默认内置主题令牌基准（Obsidian Dark / Porcelain Light）

| 类别 | Token | Dark (Obsidian) | Light (Porcelain) | 用途 |
| --- | --- | --- | --- | --- |
| **Surface** | `bg-canvas` / `sidebar` / `surface` / `elevated` / `overlay` | `#0C0D10FF` / `#121318FF` / `#171920FF` / `#1E212BFF` / `#242834FF` | `#F4F5F7FF` / `#ECEEF2FF` / `#FFFFFFFF` / `#FFFFFFFF` / `#FFFFFFFF` | 5 级表面亮度阶梯 |
| **交互态** | `control-bg` / `hover` / `active` | `#FFFFFF0D` / `#FFFFFF16` / `#FFFFFF20` | `#0000000A` / `#00000012` / `#0000001C` | 次级控件默认/悬停/按下 |
| **Hairline** | `border-subtle` / `default` / `strong` / `inset-highlight` | `#FFFFFF10` / `#FFFFFF1C` / `#FFFFFF2E` / `#FFFFFF14` | `#00000012` / `#0000001F` / `#00000033` / `#FFFFFFCC` | 极细分割线与 1px 顶部内高光 |
| **文字** | `text-primary` / `secondary` / `tertiary` | `#F3F4F8FF` / `#9CA3B5FF` / `#646B7DFF` | `#111318FF` / `#525866FF` / `#8A91A0FF` | 主文 / 副标 / 占位符 |
| **品牌聚焦** | `accent` / `hover` / `active` / `subtle` / `focus-ring` | `#5E6AD2FF` / `#6E7AE2FF` / `#4E5AC0FF` / `#5E6AD229` / `#5E6AD280` | `#4F46E5FF` / `#4338CAFF` / `#3730A3FF` / `#4F46E51A` / `#4F46E566` | 主按钮、选中态、3px 外扩 Focus Ring |
| **语义色** | `success` / `warning` / `danger` (+ `-bg`) | `#34D399FF` (`1F`) / `#FBBF24FF` (`1F`) / `#F87171FF` (`1F`) | `#059669FF` (`14`) / `#D97706FF` (`14`) / `#DC2626FF` (`14`) | 永远配 `text-primary`，严禁黄底白字 |

### 3.3 排版标尺、光学居中公式与编译期 `(tw ...)` 宏

* **字体栈**：macOS `CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, ...)`（Sans）+ `SFMono-Regular`/`Menlo`（Mono）+ `CTFontCreateForString` 自动级联 PingFang SC；Windows `Segoe UI` + `Cascadia Mono` + `Microsoft YaHei UI`；Linux Fontconfig `sans-serif` / `monospace` + `Noto Sans CJK SC`。
* **Half-Leading 居中与 macOS CoreGraphics 1px Padding 对齐公式（`ui_text.c` 必遵）**：
  ```c
  float ascent  = (float)CTFontGetAscent(font)  / scale;
  float descent = (float)CTFontGetDescent(font) / scale;
  float line_h  = (requested_line_h > 0.0f) ? requested_line_h : ceilf(font_size * 1.38f);
  float half_leading = (line_h - (ascent + descent)) * 0.5f;
  float baseline_y   = cur_y + half_leading + ascent;

  int bx0 = (int)floorf((float)bbox.origin.x), by0 = (int)floorf((float)bbox.origin.y);
  int bx1 = (int)ceilf((float)(bbox.origin.x + bbox.size.width));
  int by1 = (int)ceilf((float)(bbox.origin.y + bbox.size.height));
  uint32_t w = (uint32_t)(bx1 - bx0) + 2, h = (uint32_t)(by1 - by0) + 2;
  // CGContext 绘制点: (1 - bx0, 1 - by0)
  // bearing_x = (bx0 - 1.0f) / scale; bearing_y = (by1 + 1.0f) / scale;
  // 对齐物理像素网格:
  float gx = roundf((cur_x + bearing_x) * scale) / scale;
  float gy = roundf((baseline_y - bearing_y) * scale) / scale;
  ```
* **编译期零开销 `(tw ...)` 宏（`lib/npl/ui/tw.sld`）**：将 `(tw 'flex-row 'items-center 'gap-2 'px-3 'h-8 'bg-elevated 'border-default 'rounded-md 'shadow-sm)` 在宏展开期编译为静态属性 plist（支持动态 Theme Token 引用、非法 token 报错，零字符串解析开销）。

---

## 四、WGSL 工程组织与高级扩展能力

### 4.1 WGSL 源码组织、CMake 自动嵌入与开发期热重载 ✅ 已实现

* **拆分独立源码目录**：废除手写大字符串 `ui_shaders_wgsl.h`，改为 `lib/npl/ui/native/shaders/`：
  - `common.wgsl`（`Uniforms`、`srgb_to_linear`、`sd_rounded_box`、`erf` 高斯核）
  - `quad.wgsl`、`glyph.wgsl`、`icon_sdf.wgsl`、`path.wgsl`、`kawase_blur.wgsl`、`liquid_glass.wgsl`、`material_template.wgsl`
* **构建期嵌入**：`lib/CMakeLists.txt` 构建时自动将 `shaders/*.wgsl` 生成 `generated/ui_shaders_embedded.h` 编入 `libnpl_ui`（分发零外部文件依赖）。
* **开发期磁盘热重载**：设置环境变量 `NPL_UI_SHADER_DIR` 后优先读磁盘 `.wgsl`，支持按 `Cmd+Shift+R` 或调用 `(ui-shaders-reload-builtin!)` 经 `wgpuDevicePushErrorScope` 安全重建 Pipeline，调优阴影/玻璃折射秒级生效。

### 4.2 空白自绘原语 `(canvas ...)`、动画/变换/LiquidGlass 与动态 WGSL ✅ 已实现（packed RGBA8 image ✅；PNG/JPEG 解码 ⏳）

1. **空白自绘原语 `(canvas ...)`（`canvas.sld`）**：开放局部坐标 `on-pointer-*`/`on-wheel`/`on-key`/`focusable`/`cursor`，提供完整 2D Painter API（`quad`/`circle`/`line`/`icon`/`path` 曲线与 Earcut 填充描边/`text`/`image`/`shader` + `clip`/`transform`/`opacity` 状态栈），写入 C 端 Retained DisplayList，未脏帧直接 GPU 回放。
2. **2D 仿射变换与 C 端 120Hz 动画引擎（`ui_anim.c`）**：节点支持 `translate/scale/rotate/origin` + `opacity`（`mat3x2` 栈）；`ui-node-animate!` 声明式触发 C 端 RK4 Spring / Cubic-Bezier / OKLab 插值，120Hz 步进**零 Scheme 回调、零 GC**，收敛即休眠。
3. **LiquidGlass 多 Pass 管线**：Pass 1 离屏 sRGB 背景 → Pass 2 3–4 级 Kawase Dual Blur 金字塔（`< 0.2ms`）→ Pass 3 按圆角 SDF 梯度计算边缘折射 UV 偏移、轻微色散、`glass-tint` 与菲涅尔高光 `glass-rim`。
4. **动态热重载 WGSL Material API**：框架自动注入标准 Vertex Shader 与 `@group(0)`（`Uniforms`、`backdrop_tex`、4 个自定义 `vec4` 参数），用户只写 `fn npl_material(in: MaterialIn) -> vec4<f32>`；经 `wgpuDevicePushErrorScope(Validation)` 编译，报错绝不崩溃进程并安全回退默认 Quad，支持 `(ui-shader-reload! id src)`。

---

## 五、防回归红线清单（Coding Agent 硬禁令）

以下 **14 条为绝对禁止事项**，自动测试或代码审查检出任意一条即判定不通过：

1. **禁止**引入除 `wgpu-native` 以外的任何第三方 C/C++/Rust 库（不引入 taffy/Yoga/HarfBuzz/winit/AccessKit）。
2. **禁止**在 `ui_ffi.c` 中对 `NplString` 直接 `memcpy(dst, s->data, s->length)`；必须调用 `npl_c_string_internal`。
3. **禁止**在无脏标记且无活跃 C 动画时调用 `ui-frame-submit`（空闲静止期提交帧数严格为 `0`）。
4. **禁止**在 120Hz 帧循环中由 Scheme 遍历全树或逐字形调用 `draw-glyph!` / 纯 Scheme `f32->bits`。
5. **禁止**在 `scene.sld` 中保留递归 `bit-or`/`bit-and` 或 $O(N^2)$ `append` 展平。
6. **禁止**跨 Z-Order 无序合批破坏遮挡关系；必须保持 DisplayList 保序合批。
7. **禁止**Hit-Test 忽略父容器 `clip_rect` 或采用正序遍历（必须倒序遍历 + 遵守裁剪 + 事件冒泡）。
8. **禁止**在 WGSL 中出现 `max(..., 0.5)` 抗锯齿、非预乘 Alpha 混合或 `smoothstep` 假阴影。
9. **禁止**在 `ui_text.c` 中硬编码 `ascent = 0.82 * px` 或忽略 `half_leading` 与 HiDPI `scale`。
10. **禁止**在帧编码中途清空 Glyph Atlas（仅允许帧起始安全重置）。
11. **禁止**在组件库中残留任何 ASCII 假图标（`"v "`、`"> "`、`" ^"`、`"X"`、`8x8` 白块）。
12. **禁止**任何低于 WCAG AA `4.5:1` 的配色（如黄底白字）或在 Dialog/Toast/Portal 中硬编码 `1280x800`。
13. **禁止**新加 FFI 函数时遗漏 `package.meta` 或 `native.sld` 的动态加载 `(else ...)` 分支。
14. **禁止**验收测试绕过真实交互链路（必须经由合成 `EVT-MOUSE-DOWN`/`EVT-KEY-DOWN`/`EVT-IME-COMMIT` 与 Headless PNG 像素断言验证闭环）。

---

## 六、6 阶段零歧义施工 Prompt 清单（自带 AI 自检闭环）

> **执行纪律**：严格按 **Prompt 0 → A → B1 → B2 → C → D** 推进。每阶段均内置 **“合成输入 → 布局矩形校验 → Headless 像素/PNG 自检”** 自动化验收闭环（支持在 `nplc` 与 `npli` 下双跑全绿），不依赖肉眼盲猜。

### Prompt 0 — 紧急止血：修通输入编辑、标题截断、字体居中、平滑滚动与延迟/崩溃 ✅ 已完成

```
在当前 pr23 分支上完成紧急止血修复（只使用现有 wgpu-native 与 OS 原生 API，严禁新增第三方依赖）：

【1. 修复 Text Input / Text Area 完全无法编辑 + Hit-Test 倒序裁切冒泡 + Tab 焦点】
- lib/npl/ui/scene.sld:433-438：
  * Hit-Test 改为按绘制顺序倒序遍历，且点击坐标落在父容器 clip_rect 之外时直接剪枝不进入子树。
  * EVT-MOUSE-DOWN 命中叶子节点 hit 后，沿 node-parent 向上冒泡查找最近 'focusable 祖先并调用 scene-root-focus!（点击空白清除焦点），同步调用 ui-window-set-ime-rect 更新系统候选框位置；支持 Tab / Shift+Tab 顺序切换焦点。
- lib/npl/ui/native/ui_platform_macos.m:352：在 [win->window makeKeyAndOrderFront:nil] 后立即调用 [win->window makeFirstResponder:win->view]。
- 核对 keyDown:/insertText: 与 lib/npl/ui/text-edit.sld，确保 Cmd+A/C/V/X/Z 不被 interpretKeyEvents: 吞掉，中英文输入、Backspace、方向键全链路生效。

【2. 修复窗口标题截断为 "N"、macOS 深色标题栏与 npli 建窗崩溃】
- lib/npl/ui/native/ui_ffi.c:57-63：删除 title_s->data 直接 memcpy，改为调用 runtime/npl.h:522 已导出的 char *npl_c_string_internal(const NplString *string)（用后 free）。
- lib/npl/ui/native/ui_ffi.c:39-88：npl_ui_window_create 调用平台建窗与 wgpu 初始化前后包裹 npl_gc_block_begin()/npl_gc_block_end()（不跨安全点持有裸 NplVal）。
- lib/npl/ui/native/ui_platform_macos.m：窗口创建与 poll/wait_events 外层加 @autoreleasepool 与 [NSThread isMainThread] 检查；新增 ui-window-set-appearance 同步 NSAppearanceNameDarkAqua / Aqua（按 4 处规范同步 ui_ffi.c / package.meta / native.sld 双分支）。

【3. 修复控件字体偏上贴顶、基线抖动与 Log Viewer 长行叠字】
- lib/npl/ui/native/ui_text.c：
  * 从真实字体读取 ascent/descent，引入 half_leading = (line_h - (ascent + descent)) * 0.5f，令 baseline_y = cur_y + half_leading + ascent。
  * 修正 macOS CoreGraphics 1px padding：bx0=floor(orig.x), by0=floor(orig.y), bx1=ceil(orig.x+w), by1=ceil(orig.y+h), w=(bx1-bx0)+2, h=(by1-by0)+2，绘制点 (1-bx0, 1-by0)，回写 bearing_x=(bx0-1), bearing_y=(by1+1)。
  * 增加 wrap='none + overflow='ellipsis，单行控件与 Log Viewer 行默认启用截断，杜绝长 JSON 换行叠字。

【4. 消灭 24-40ms 点击延迟、按行跳动滚动与明显 Scheme 性能坑】
- lib/npl/ui/ui.sld:118-140：改为事件驱动 + batch 合并重绘；无脏标记时阻塞休眠（timeout=500ms，ui-window-wake 立即唤醒），绝不空转提交帧。
- lib/npl/ui/primitives.sld:67-107：为 virtual-list 应用亚行像素偏移 -(modulo sy row-height)；在 ui_platform_macos.m:209 区分 [event hasPreciseScrollingDeltas] 并合并单帧内连续滚轮事件。
- lib/npl/ui/scene.sld：删除递归 bit-or/bit-and，将 flatten-tree 的 O(N^2) append 改为 O(N)。

【机器可执行验收门槛（新增 tests/unit/ui_regression_test.scm，nplc 与 npli 双绿）】
1. 端到端输入聚焦测试：构造 ui-text-input，合成 EVT-MOUSE-DOWN 命中内部 <text> 坐标 -> 合成 EVT-IME-COMMIT "你好" -> 断言 text-buffer-text 变更（禁止绕过 hit-test）。
2. 裁剪与倒序命中测试：滚动容器内被裁掉的子按钮在视口外坐标点击不得触发回调。
3. 宽字符串标题测试：传入 "NPL Studio — 中文" 验证转换后 UTF-8 字节无截断。
4. 亚行滚动与 0 空转测试：注入 scroll_y=0, 5, 10, 15 断言首行绘制 Y 精确偏移 0, -5, -10, -15px；静止 100ms 提交帧数 == 0。
5. 字体居中像素测试：headless 渲染 32px 高按钮内 "H"，扫描非背景像素上下留白差值 <= 1px。
```

### Prompt A — 下沉 C-Owned Retained Scene、局部脏传播与 C 端 120Hz 动画/变换引擎 ✅ 已完成

```
将每帧热路径从 Scheme 下沉至 C99（零新增第三方依赖），新增 lib/npl/ui/native/ui_scene.c 与 lib/npl/ui/native/ui_anim.c，并按 4 处规范同步注册到 lib/CMakeLists.txt、lib/npl/ui/package.meta、ui_ffi.c 与 native.sld（静态与动态双分支）：

【1. C-Owned Retained Scene（ui_scene.c）】
- 在 C 端维护平面节点池（generation-tagged fixnum handle，零 NPL 堆指针驻留 C）。
- 暴露增量 FFI：ui-scene-create/destroy、ui-node-create/destroy、ui-node-set-children!、ui-node-set-style!、ui-node-set-text!、ui-node-set-scroll!、ui-node-set-transform!、ui-scene-tick-and-render!，并提供原生 C 级 f32/u32 打包原语彻底替代 native.sld 的纯 Scheme f32->bits。
- 实现局部脏标记向上传播（DIRTY_STYLE/LAYOUT/PAINT）：未脏子树直接跳过 Layout 与 DisplayList 重建；在 C 端实现文本度量与整形 LRU 缓存（解决“高度取决于可用宽度”的回调性能）。
- C 端执行倒序且遵守 Clip 的 Hit-Test、事件冒泡与亚行滚动重绘（virtual-list 仅在 floor(scroll_y / row_height) 变化时回调 Scheme 更新切片）。

【2. C 端 120Hz 动画与 2D 变换引擎（ui_anim.c）】
- 节点支持 2D 仿射变换（translate/scale/rotate/origin）与 opacity，C 端遍历维护 mat3x2 栈。
- 实现 C 端 Tween（cubic-bezier）与 Spring（RK4 阻尼弹簧）求解器 + OKLab 颜色插值，暴露 ui-node-animate!；动画期间 120Hz 完全在 C 端步进，零 Scheme 回调、零 GC，收敛即返回 has_active_anims=0 恢复休眠。

【机器可执行验收门槛】
1. 布局双宽度回归测试：信息卡片在窗口宽 400px 与 200px 下自动折行并精确断言所有节点矩形 (x, y, w, h)；仅改单个文本节点时验证兄弟子树未触发重算。
2. 新增 bench_npli_120hz.scm：在 npli 解释器模式下构建 1000 节点 + 100k virtual-list + 20 并发 Spring 动画，跑 100 帧 tick-and-render，断言平均单帧 CPU 耗时 < 3.0ms、动画收敛后静止帧提交数 == 0。
```

### Prompt B1 — WGSL 独立源码目录 + 基础画质 v2 + 保序合批 + SDF 图标 + HiDPI 文本 ✅ 已完成

```
重构 WGSL 组织与核心画质（仅依赖 wgpu-native 与 OS 原生字体），将手写字符串 ui_shaders_wgsl.h 拆分为独立 .wgsl 文件并升级渲染质量：

【1. WGSL 源码目录、CMake 自动嵌入与开发期热重载】
- 创建 lib/npl/ui/native/shaders/{common,quad,glyph,icon_sdf}.wgsl。
- 在 lib/CMakeLists.txt 增加构建期嵌入步骤自动生成 generated/ui_shaders_embedded.h（分发零外部文件依赖）。
- 支持环境变量 NPL_UI_SHADER_DIR 与 (ui-shaders-reload-builtin!)，开发期经 wgpuDevicePushErrorScope 安全热重载磁盘 .wgsl。

【2. Linear Premultiplied Alpha、Quad v2 与严格保序合批】
- Surface/Offscreen 优先 sRGB，BlendState 统一 Premultiplied（One / OneMinusSrcAlpha），WGSL 精确 srgb_to_linear。
- 抗锯齿改为 max(fwidth(dist) * 0.5, 0.5 / max(u.scale, 1.0))；Evan Wallace 解析高斯盒阴影（erf 近似）替换 smoothstep；扩展 Quad 支持 highlight_col、ring_col/width、渐变角度、clip_radii 与 mat3x2 变换。
- 持久化 quad_bg / glyph_bg BindGroup；实现严格保序合批（Ordered Run-Length Batching，严禁跨类型重排破坏“矩形-文字-矩形”遮挡顺序）。

【3. SDF 矢量图标管线（CMD_ICON）与文本引擎 v2（ui_text.c）】
- 实现 24 个无损矢量 SDF 图标（chevron-*/chevrons-up-down/check/minus/plus/x-close/search/sliders/folder*/file-*/sun/moon/undo/redo/save/info/alert-*/check-circle）。
- 文本全链路传入 HiDPI scale（phys_px = round(font_size * scale)），动态响应 DPI 变化；macOS 用 SF Pro + SF Mono + CTFontCreateForString 自动回退 PingFang SC，Windows/Linux 区分 Sans/Mono/CJK；Glyph WGSL 加 gamma 1.45 补偿；Atlas 扩至 2048x2048 且仅帧起始安全重置；暴露 ui-text-x-for-col / ui-text-col-for-x（4 处同步注册）。

【机器可执行验收门槛（Headless 像素断言 + 导出验收 PNG）】
1. 遮挡保序测试：“红矩形 -> 白字 -> 蓝矩形”叠放，断言交叠像素为蓝色（验证保序合批未乱序）。
2. 透明底白边测试：边缘无 RGB 发黑；圆角裁切测试：容器四角外侧像素严格等于背景色。
3. 中英文混排 + Mono 等宽测试："你好 NPL" 无豆腐块、Mono 步进一致、ui-text-x-for-col 误差 < 0.5px。
4. SDF 图标测试：check / chevron-right / x-close 渲染非空抗锯齿像素。
```

### Prompt B2 — 2D 矢量 Path + Kawase LiquidGlass 多 Pass + 动态热重载 WGSL Material API ✅ 已完成

```
在 Prompt B1 验收通过基础上，新增 3 条高级 GPU 扩展管线（shaders/{path,kawase_blur,liquid_glass,material_template}.wgsl，零额外第三方依赖）：

1. 2D 矢量 Path 管线（CMD_PATH）：C99 实现路径构建（move_to/line_to/quad_to/cubic_to/arc/close）、自适应贝塞尔细分、Earcut 多边形三角化与抗锯齿描边网格，独立 Path RenderPipeline。
2. LiquidGlass 多 Pass 管线：存在 glass 节点时先渲染离屏 sRGB scene_color_tex -> 3–4 级 Kawase Dual Blur 金字塔 -> LiquidGlass Fragment Shader（按圆角 SDF 梯度计算边缘透镜折射偏移与轻微色散 + glass_tint + 菲涅尔高光 glass_rim + 防色带抖动）。
3. 动态 WGSL Material API：暴露 ui-shader-compile / ui-shader-reload! / ui-shader-destroy!（4 处同步注册），自动拼接 Vertex Shader 与 @group(0)（Uniforms + backdrop_tex + 4x vec4 params），用户只写 fn npl_material(in: MaterialIn) -> vec4<f32>；全程用 wgpuDevicePushErrorScope 捕获编译错误并安全回退默认 Quad。

【机器可执行验收门槛】
1. Path 填充五角星与贝塞尔描边像素覆盖测试。
2. LiquidGlass 棋盘格背景模糊混合 + 边缘折射/高光像素断言。
3. 动态 WGSL 合法编译输出断言 + 故意语法错误不崩溃且返回诊断字符串断言 + reload 热更新像素变化断言。
```

### Prompt C — 三层可定制 Theme（OKLCH 派生）、编译期 `(tw ...)` 宏、空白自绘 `(canvas)` 与光标协议 ✅ 已完成

```
升级 Scheme L1/L2 基础层（lib/npl/ui/theme.sld，新增 tw.sld、canvas.sld，完善原生光标与窗口信号）：

1. 三层可定制 Theme（theme.sld）：
   - 落地 Obsidian Dark & Porcelain Light 默认基准令牌表；切换主题自动同步 ui-window-set-appearance。
   - 实现 (make-theme-from-seed 'mode ... 'accent ... 'neutral ... 'radius-scale ... 'density ... 'surface-material ... 'ui-scale ...)：基于 OKLCH 色彩空间从单个主色自动派生 hover/active/subtle/focus-ring/accent-fg（自动保证 WCAG AA >= 4.5:1）及 5 级表面色。
   - 实现 (extend-theme base-theme ...) 与局部子树主题覆写 (with-theme sub-theme ...)。

2. 编译期零开销 (tw ...) 宏（tw.sld）：
   - 将 (tw 'flex-row 'items-center 'gap-2 'px-3 'h-8 'bg-surface 'rounded-md ...) 在宏展开期编译为静态属性表并支持动态 Theme Token 引用；非法 token 立即报错。

3. 空白自绘原语 (canvas ...)（canvas.sld）：
   - 提供完整 2D Painter API（quad/circle/line/icon/path/text/image/shader + clip/transform/opacity 状态栈）与局部坐标 pointer/wheel/key 回调，绘制命令写入 C 端 Retained DisplayList。

4. 原生光标协议与动态窗口尺寸：
   - 在 ui_platform_{macos.m,win32.c,linux.c} 实现 ui-window-set-cursor（default/pointer/text/ew-resize/ns-resize/crosshair），C 端 Hit-Test 悬停切换时自动同步；暴露 window-size-signal。

【机器可执行验收门槛】
- 新增 tests/unit/ui_theme_tw_canvas_test.scm：验证亮黄/深蓝/翠绿 3 种主色 OKLCH 派生均满足 WCAG AA >= 4.5:1、with-theme 局部覆写、(tw ...) 宏展开与非法 token 报错、(canvas ...) 绘图与局部点击事件，nplc 与 npli 双绿。
```

### Prompt D — 标准组件库全量重构、4 大标杆示例与端到端视觉自检闭环 ✅ 已完成（Studio headless gate 部分）

```
基于新架构、三层 Theme、(tw ...) 与 (canvas ...)，全面重构 lib/npl/ui/components.sld 与示例应用（严守第五节 14 条防回归红线）：

1. 清除全部 ASCII 假图标，全部替换为 SDF 矢量图标（Checkbox、Select、TreeView、DataTable、Dialog、Toast）。 ✅
2. 重构全部核心交互组件： ✅
   - ui-button（4 变体 + 3 尺寸 + 1px 内高光 + 3px 外扩 Focus Ring + C 端 hover/press 动效 + pointer 光标）。
   - ui-text-input / ui-text-area（ui-text-x-for-col/col-for-x 精确光标、点击定位与逐行选区；area 默认 mono + 行号槽 + 当前行高亮）。
   - ui-switch（C 端 160ms spring(380, 28) 滑动 + 滑块阴影）。
   - ui-split-pane（1px 细线 + 6px 透明热区 + ew-resize 光标）。
   - ui-tabs（segmented 胶囊与 underline 文件标签双风格，保活子状态）。
   - ui-dialog & ui-toast（window-size-signal 动态定位；Toast 为 bg-overlay 深色卡 + 左侧 3px 语义色条 + 矢量图标 + text-primary）。
3. 重构 3 个既有示例并新增 1 个综合 Showcase： ✅
   - 更新 hello_window.scm、log_viewer.scm、code_editor.scm：去盒中盒冗余边框，全屏无缝面板 + 沉浸式深色标题栏 + 单行截断 + 亚行 120Hz 平滑滚动。
   - 新增 examples/ui/studio_showcase.scm：演示单主色 OKLCH 实时换肤、(tw ...) 布局、(canvas ...) 实时波形/矢量绘图、LiquidGlass 悬浮工具栏与动态热重载 WGSL Shader。

【机器可执行验收门槛（端到端闭环自检）】 当前状态：1/2/3 ✅，4 ⚠️（3 示例自动 2x，studio 交互截图）
1. 静态扫描 components.sld 确认零 "  v" / "> " / "v " / " ^" / 1280x800 残留。
2. 端到端模拟交互闭环测试：对 hello_window 合成鼠标点击 "Click me" 按钮坐标，断言界面文本变为 "Clicked 1 times" 且重绘像素发生变化。
3. 全量单测（ui_l0/l1/l2/regression/theme_tw_canvas + bench_npli_120hz）在 nplc 与 npli 下 100% 通过。
4. Headless 导出 4 个示例的 2x HiDPI PNG 截图，自动校验无黑边、无豆腐块、按钮文字居中误差 <= 1px。
```