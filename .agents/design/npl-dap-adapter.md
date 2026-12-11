# NPL DAP adapter 设计提案

## 为什么拆成两个进程

调试目标暂停后，编辑器仍需获取调用栈、检查线程并发送 `continue`。现有 DAP 服务用独立的 C 线程处理协议，并在目标进程内解析 JSON。提议将编辑器一侧的 DAP 放入独立的 `npl-dap` 进程，以 NPL 实现，直接复用 `(npl json)`。adapter 使用自己的堆和 GC；目标运行时保留 safepoint、断点匹配、线程停放与恢复、栈帧和 GC 状态采集。[现有服务](../../runtime/dap.c) · [检查接口](../../runtime/dap-inspect.c) · [JSON 库](../../lib/npl/json.sld)

## 两段通信

| 连接 | 协议与职责 |
| --- | --- |
| 编辑器 ↔ adapter | DAP `Content-Length` 帧，按 UTF-8 字节计长。adapter 管理 `seq`、`request_seq`、命令、响应和事件。把 LSP 已有的字节分帧提取为共享库，分别验证两个协议的长度上限、截断和重复长度头。JSON 编解码直接调用 `(npl json)`。[LSP transport](../../lib/npl/lsp/transport.sld) |
| adapter ↔ 目标 | 提议采用带长度前缀的二进制消息，首包协商版本和能力。消息区分请求、响应和异步事件，携带请求 ID 或暂停代次。明确整数宽度、字节序、最大帧长和 UTF-8 字符串长度。C 端只处理已定义的运行时操作。首版优先验证由 adapter 启动目标并传入本地管道的 `launch`，`attach` 的端点发现与授权在开放该能力前确定。 |

DAP stdio 模式将 adapter 的 stdout 专用于协议，诊断写 stderr，目标的 stdout 与 stderr 分别转发。沿用已有的源码、函数及异常断点，保留 step、stackTrace、threads、scopes、variables 和现有 evaluate 检查项。握手返回的能力决定向编辑器声明的功能。[现有 DAP 验收](../../tools/check_p3_dap.sh)

## 暂停、恢复与断连

- 目标到达 safepoint 后公布暂停代次和稳定的线程、帧、变量引用。IPC 只传值的快照或带代次的 ID。目标恢复后即作废该代引用，后续查询返回过期错误。目标端取快照后释放运行时锁，再发送可能阻塞的消息。
- `continue` 和单步必须先让编辑器收到对应响应，再交付恢复后产生的下一次 `stopped` 事件。测试要包含恢复后立刻再次命中断点的情况。
- 区分 `disconnect` 与显式 `terminate`。adapter 消失或读到半帧后断开时，目标唤醒配置等待及已停放线程，释放会话资源；目标退出时，adapter 通知编辑器并结束未完成请求。文件描述符的关闭由其所有者完成。

## 迁移与验收

1. 先接通单目标的 `initialize`、`launch`、`configurationDone` 和 `continue`。迁移期间保留 `NPL_DAP_PORT`、`NPL_DAP_STDIO`、`NPL_DAP_WAIT` 的现有入口，确认调用方及 `attach` 迁移方案后再移除旧协议层。
2. 将现有 DAP 客户端验收指向 adapter，逐项对照断点位置、OS 线程和虚拟线程、调用栈、单步、异常过滤和退出行为。让目标保持暂停，连续执行多次查询并强制 adapter 自身 GC，再恢复目标。
3. 分别验证 Unicode 命令和路径的协议往返，以及真实非 ASCII 源文件的断点命中。后者还依赖编译器发射正确的 UTF-8 调试描述符。另测连续帧、分段帧、协议版本不匹配、过期帧 ID、两端意外退出及目标标准输出隔离。[描述符发射](../../src/compiler/backend/debug.scm)
4. 新旧入口能力和兼容路径验收后，删除目标运行时内的 DAP JSON 解析与序列化。记录调试关闭时的运行开销，以及调试开启时从暂停到收到栈帧的往返延迟。
