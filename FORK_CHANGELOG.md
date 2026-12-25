# Fork Changelog (`cnxysoft/dsh-Go`)

本文件记录 `cnxysoft/dsh-Go`（默认分支 `fork`）相对上游 [`ccch1mneyyy/dsh-Go`](https://github.com/ccch1mneyyy/dsh-Go) 新增与修改的全部内容。`main` 分支保持与上游纯净同步；上游不包含本文件，以保持后续同步上游时的零合并冲突。

- **当前上游基线**：`v2.3.3`（`da15c4d81`，2026-12-25 合入）
- **分支约定**：`main` 纯净跟踪上游 `upstream/main`；`fork` 为唯一长期维护的 Fork 默认分支
- **并行测试包名**：`io.github.ccch1mneyyy.dsh_app.test`（桌面显示名 **`DSH Go+`**，可与官方 `DSH Go` 并存且覆盖升级零数据丢失）
- **Fork 构建入口**：GitHub Actions → `Android fork APK`（`workflow_dispatch` 手动触发或推送 `apk-*` tag）

---

## 核心特性总览

### 1. Android Shell 直连 Root、审批策略、请求关联与锁屏续跑
- 新增显式连接的 **Android Root Shell** 后端（无需依赖 PRoot 内绕路，支持冷启动自动重连与独立的重连卡片）。
- **4 档审批策略**：支持「每次确认 / 限时有效 / 重启前有效 / 放行」及对应过期收尾。
- **本机输入请求关联（`android-phone-prompt-correlation.diff` + `LocalPromptReceipts.kt`）**：将本机 App 输入框发送的用户消息 `rpcId` 透传到引擎 `phoneCaller.promptRequestId`，与原生回执核对关联，确认调用是否对应本机当轮输入。
- **可配置执行限额**：支持调整单次命令字节上限（2–64 KB）、超时上限（60 秒–10 分钟）、输出上限（64–512 KB，Shizuku 侧维持 Binder 256 KB 硬顶），同步放宽 `ShellWire.MAX_FRAME` 至 2 MB 与 `PhoneCore` 动态调用预算。
- **息屏 / 锁屏保活与执行开关**：息屏时保留仅含 Android Shell 的任务会话，新增「锁屏时允许执行 Android Shell」开关（UI 操控仍受锁屏限制）。
- **纯 `android_shell` 记账收窄与中断现场核对**：纯 `android_shell` 调用拿到明确退出码（或启动前拒绝）并排空后立即清理中断记录（超时/断连/取消保守保留到轮次结束），消除「命令已跑完、AI 写回答时进程被杀」的长期假阳性锁；`PhoneTaskJournal` 隔离 sidecar 仅记录脱敏后的时间/会话/工具/命令名，主聊天页顶部与 `AndroidShellPage` / `PhoneControlScreen` 同步展示详情，下次调用撞上残留记录时直接弹原生确认卡一键核销并继续执行。

### 2. 实验性原生 Root `chroot` 引擎后端与多目录挂载
- 新增实验性 **原生 Root `chroot` 后端**，并自动清理过期宿主挂载点。
- 允许 Root `chroot` 引擎活跃时 `uid 0` 访问本机 HTTP 桥；优化 `chroot` 清理速度并改用 `toybox find -user 0` 修复文件属主。
- 支持 **多目录宿主工作区挂载**，方便同时向引擎暴露多个手机目录。
- 新增 **托管 `AGENTS.md` 开关**，可按需控制是否自动写入/接管 `$DSH_HOME/AGENTS.md`（全局运行环境说明；不碰工作区 `AGENTS.md`）。

### 3. 手机操控提速（已于 `2026-12-05` 退役并全面采用上游快车道）
- 原 Fork 的设备侧 `query` 筛选、`tap`/`open` 连点链（`then`）与 `wait_for` 轮询（`PhoneFastActions.kt`、`SafetyGate.filterScreenResult`）已由上游原生 **快车道（Fast Lane）+ 类型化本地 `run` 计划 + `expect` + `task` + 参数化技能脚本** 全面取代，同步上游 `63d05e34f` 时已正式下线，大幅降低 `PhoneCore.kt` / `PhoneToolCatalog.kt` / `SafetyGate.kt` 长期维护冲突面。

### 4. Android DSH 运行时兼容、模型请求图片压缩与长会话提速
仅作用于 Android 运行时的补丁（不改动鸿蒙运行时）：
- **`0.2.2-rc.3` 历史会话事件向下兼容（`android-session-team-mode.diff`）**：在内置 DSH `0.2.2-rc.1` 的会话恢复白名单中识别 `0.2.2-rc.3` 写入的 `team/mode`（智能体团队开关）只读日志事件，使从 `rc.3` 迁移的历史会话可以正常加载恢复（不启用团队模式功能，也不允许写入新事件）。
- **模型请求图片压缩规格收紧（`android-request-preview.diff`）**：将 Android 发给大模型的请求图片长边上限从 `4096px` 压至 `1600px`、单图体积上限压至 `<= 1 MB`，并去掉小图直传分支统一走编码压缩阶梯（`request-image-android-p1`），降低传图体积与失败率。
- **长会话历史转换缓存与首字加速（`android-long-session-history-cache.diff`）**：对深度冻结的历史消息在 `dsh-llm`（`forAdapter` 跨 adapter 剥离 `replayState` 的 `WeakMap` 复用、`__dshDeepFreezeOnce` 避免每轮重复全树遍历深冻结与 `adapterStream` 冻结态文件/文本模型图片投影缓存）、`dsh-llm-pi-ai`（含 `toPiContextWithImages` 无图快路径）、`@earendil-works/pi-ai`（`sanitize-unicode` `isWellFormed()` 快路径、`transform-messages`、`openai-responses-shared`）与 `dsh-llm-deepseek`（冻结无图快路径、深冻结 `assistant`/`tool_use.input`/`tool_result`/文本输入块缓存、相邻合并 copy-on-write、零分配单趟 `tool_use`/`tool_result` 校验与 `hasToolChanges` 标记消除 `betas` 二次扫描）中引入 `WeakMap`/`WeakSet` 缓存，保持线缆字节完全一致并降低长会话 TTFT 与 GC 抖动。
- **活跃请求图片内存 LRU 与 Base64 复用（`android-request-image-lru.diff`）**：在 `LocalAttachmentStore.requestVersion` 中新增有界内存 LRU 缓存（上限 `32 MiB` / `128` 张，校验 `AbortSignal` 与 `ref` 内在元数据并保留调用方展示字段），同时在 `dsh-llm-pi-ai` 与 `dsh-llm-deepseek` 中对 `version.data` 引入零拷贝 `WeakMap` Base64 复用，消除长会话活跃图片每轮重复读盘、SHA-256、多次 Sharp 探测与重复 Base64 编码的 CPU 与堆分配开销。
- **OpenAI Responses 与 DeepSeek 原生 Messages 发送前可选弱钩子（`android-responses-before-stringify.diff`、`android-messages-before-stringify.diff`）**：分别在 `@earendil-works/pi-ai` 的 `openai-responses.js`（`Symbol.for("bili.responses.beforeStringify")`）与 `@deepseek-ai/dsh-llm-deepseek` 的 `prepareRequestExtensions` 序列化前（`Symbol.for("bili.messages.beforeStringify")`）按单次尝试调用可选、fail-open 弱钩子（跳过 `auxiliary`/`purpose` 请求，未注册零开销、浅冻结顶层与消息数组、异常/thenable/非法或不可序列化返回值自动回落完整原包），为插件侧（如 `billion-context` 增量传输）预留零全量序列化协同口子。

### 5. 界面、交互与用量统计优化
- **工具缩略行优先显示 AI 意图**：默认恢复原版 `dsh web` 体验，在 `bash` / `pwsh` / `run_code` 等折叠工具行优先展示 AI 填写的 `description` 调用意图（正文比例字体），并在「设置 → 外观 → 工具摘要显示意图」提供实时开关切换回原始命令（同步覆盖对话流、轨迹、回放、步骤详情与伙伴小屋日志）。
- **右侧信息侧栏滑出/收回防掉帧与离屏休眠**：通过 `ValueNotifier` 消除拖出首帧触发的 `HomeShell` 全壳重建；在当前会话已有活跃 `chatProvider` 时静默预热 `ConversationPanel`；落位前延迟 PR / 进度 / 后台任务 / 预设 / 定时 / 插件子树加载，滑关或轻碰时锁存内容并在闭合落地帧后延后拆卸 `.autoDispose` 子树避免收回掉帧；闭合离屏态通过 `ConversationPanelActivity.active` 暂停 `_Title` / `_Figures` / `_Subagents` 订阅，消除长会话流式输出时的后台空转；用轻量 `sessionChangedFileCount` 取代完整 diff 计算；`SlidingGlass` 弹簧回弹期间保持纯色不闪烁模糊。
- **轨迹弹层 ↔ 步骤详情过渡顺滑优化**：`_AppSheetRoute` 暴露覆盖路由 `nextAnimation` 并在 `_SheetGlass` 中联动禁用 `BackdropFilter`，消除 `TrajectorySheet` 推入/返回 `StepDetailPage` 时整屏高斯模糊重采样导致的 120→44 fps 掉帧与功耗尖峰；新增 `ScopedTools` 与反向 `findTurnTrace`，让 `TrajectorySheet` 与 `StepDetailPage` 仅订阅当轮/当步关联工具与回复而非整段历史 `s.items`。
- **闲置暗屏防误暗**：屏幕按下（`ACTION_DOWN`）即暂停暗屏倒计时、滑动期间零定时开销、抬手重计，并处理非暂停窗口抢焦与杂散触摸重武装；暗屏前通过零权限陀螺仪/加速度计短采 1.5 秒区分持续手持微动与平放静置（过滤单次轻碰）。
- **全端 `DSH Go+` 品牌统一**：`AppStrings` 对原生字符串模板先做 `DSH Go` → `DSH Go+` 替换再执行格式化，覆盖任务完成通知（`DSH Go+ · 任务完成`）等全部原生文案，同时保护动态参数（如并行安装时提示打开原版 `DSH Go`）不被误改。
- 修复十亿级 token 计数显示溢出：`1M–9.99M` 保留 2 位小数、`10M–99.9M` 保留 1 位小数、`100M–999M` 取整、`>= 1000M` 格式化为 `B`（如 `3.47B`）。
- 用量统计数值外包 `FittedBox(BoxFit.scaleDown)`，防止超长数值与相邻列重叠。

### 6. 自检与后台屏稳定性
- 关闭自检启动闪屏预览，稳定后台虚拟屏探测时序。
- 修复并行测试包自检与自检锁泄漏、收尾清理问题。
- 手机后台屏停车语义已转入上游：Fork 早期限制同会话第二次停车的 `!hasParkedScreen(task)` 守卫退役，采用上游 `v1.8.2` 按物理 `taskId` 独立停车的 `eligible()`；同一会话的并发 run 各自占槽、随会话续期（详见下方 2026-12-11 变更日志）。

### 7. Fork 独立打包与 CI 工作流
- 独立 `.github/workflows/android-fork-apk.yml`：同步构建 runtime 与 arm64 APK，支持可选 Fork 签名密钥与固定 NDK 版本。
- 改为 `workflow_dispatch` 手动触发（加 `apk-*` tag 回退），避免公开 Fork 频繁自动触发构建被平台限流。

### 8. 凭据丢失可见化与模型路由
- **API Key 不再静默消失**：关闭 Android 侧 `flutter_secure_storage` 的 `resetOnError` 自动清库，解密失败保留原数据并明确提示「已保存但无法读取」，提供清除重填入口；用持久标记区分「首次未填」与「丢失」；仅当本地引擎凭据文件里仍有有效值时自动回填（引擎 → App 单向，App 从不覆盖引擎）。
- **「适配这个模型」不再只认官方 Key**：改为与伙伴门廊相同的模型路由——有可用 Host 会话时用其辅助模型通道（任何 adapter 带 `prepareCall` 的第三方 provider 都可用），否则回落到手机直连官方端点。
- **适配失败不再一律说「看不懂」**：Host 辅助通道回报 `max_tokens`（高思考模型把 3000 token 预算用在推理上、JSON 被截断）时明确提示「回答被截断」，空回答与拒答也各有提示；截断的答案不会写进 `adapter.json`。
- **通知所有权标记**：改用非空白零宽格式字符 `U+2060 U+2063`，不显示、不可被应用文本伪造，仅用于拒绝 AI 操作本应用通知。

---

## 变更日志

### 未发布

- **交代 · 到点提醒**：新建或改期到已过时间时直接提示重选，不创建失败项，也不覆盖原提醒。列表和详情到点刷新，按本次提醒的通知记录区分已提交、已显示、已打开、被拦截或结果未确认；到点后不再显示「改提醒」「不用提醒了」。
- **Android 提醒通知**：不再覆盖小屋常驻会话通知。新增独立的「交代提醒」通知渠道，默认启用提示音和振动；保留原渠道已关闭或静音的设置。提醒遵守系统通知设置及勿扰模式，不是持续响铃的系统闹钟。

- **Android 本机 · 自定义指令**：在「设置 → 个性化」编辑全局和工作区根目录的 `AGENTS.md`，使用引擎预览合并后的草稿、来源、截断和省略。全局与个人偏好共用文件，工作区保存检测外部修改。托管环境说明不再指定回答风格。
- **伙伴小屋 · 完整模式**：兼容「我们的故事」里的门廊拜访记忆，避免小屋准备对话资料时整次被拒；区分记忆绑定、上下文准备和历史同步错误。
- **交代 · 提醒**：支持同一角色会话内对原始委托的简短确认，保留原文依据；校验失败给出具体纠正提示，不把请求被拒误报为已创建。
- **朗读**：手机语音服务被回收后尝试重建一次，区分服务暂不可用与引擎缺少中文语音。
- **多角色昵称**：小屋切换列表和移除确认框显示对应角色保存的昵称，不再只有当前角色显示昵称。

### 2026-12-25
- **Android 原生 chroot**：清理子进程改由 `DshProcess` 统一启动，沿用固定系统 shell、原有超时和退出码处理。
- 合并上游正式版 **v2.3.3**（`da15c4d81`），纳入 Skydive 实时控屏、蜂巢与伙伴小屋协作、启动检查等上游更新；保留 Fork 的 DSH `0.3.0-rc.2` 运行时兼容，以及 OpenAI Responses / DeepSeek Messages 发送前两个弱钩子。

### 2026-12-21
- **`fff1f2522`** — **合并上游 `v2.2.0`（`c6b58d342`）**：
  - 完整合入跨网自建加密盲中继与 WebRTC P2P 直连（`services/gateway-relay`）、桌面端内置 DSH Remote 与 SSH 蜂巢、NA v1.5 原生插件全接缝插槽/发送前钩子/KV/离线画布/主题包、多后端手机与插件 MCP 共享、上游 `root/` 插件门控通用 Root 基建，以及 `runtime/build-runtime.sh` Termux `libtalloc 2.6.0`。
  - **Android Root Shell 与上游底座融合**：底盘对齐上游 `ShellRootBackend` / `ShellLink` / `ShellJobCore` / `AndroidShellProcess`（保留常驻 `uid=0` 长连接复用、`generation` 并发防护、`cwd` 与完成任务快照保留），同时无损保留 Fork 全部独有能力——免插件直连 Root（`RootCommands.findSu()` 兼容 KernelSU/Magisk/APatch 非 `PATH` 路径、`cd /` 与 `AndroidShellMain` UID-0 守卫、`inFlight` 取消防挂起泄漏）、4 档审批策略与按 `backend:uid` 隔离、可调命令/超时（10 分钟）/输出（512 KB）限额、锁屏执行开关、冷启重连、纯 `android_shell` 中断核销与本机 `rpcId` 关联、原生 Root `chroot` 后端及六语 Direct Root 文案。
  - **125 个 Android 运行时补丁与依赖锁零改动保留**（DeepSeek Messages + OpenAI Responses 长会话缓存与 `beforeStringify` 钩子全数完好），通过 `flutter analyze`（0 issues）、六语与文档门禁、Flutter/Dart/Node/WSL 回归与独立对抗审计复审 `VERDICT: PASS`。
- **`7e00d28d0`** — **修复混合模型长会话 `dsh-llm` 跨 adapter 重建与双遍全树 `deepFreeze`（合入既有 Android 补丁，零新增补丁文件）**：
  - [android-long-session-history-cache.diff](runtime/patches/android/android-long-session-history-cache.diff) 新增 `node_modules/@deepseek-ai/dsh-llm/lib/index.js` 优化（同时惠及 DeepSeek Messages 与 OpenAI Responses 等全部走 `LlmRuntime.adapterStream` 的协议）：
    - `LlmRuntime.forAdapter` 对深冻结的跨 adapter 历史 `assistant` 消息（含 `replayState`）通过 `WeakMap` 复用剥离 `replayState` 后的深冻结对象，消除每轮重建导致下游缓存全 miss 与 BC 增量指针在 `messages[1]` 失配的根因；改 copy-on-write 与可信数组快速冻结。
    - 新增 `__dshDeepFreezeOnce` / `__dshDeepFreezeTrustedClone` / `__dshIsDeepFrozen`（跳过已验证深冻结子树，使用 `node:util` `types.isProxy` + `Reflect.ownKeys` 严格防护 Proxy、数组子类、不可枚举/Symbol 属性、非 plain 对象及 accessor，不改变公开 `projectFilesToText`/`projectImagesForTextModel` 未冻结契约），消除 `adapterStream` 与 `forAdapter` 每轮两遍全树 `deepFreeze` 开销，并在 `adapterStream` 冻结态复用文件/纯文本图片投影引用。
    - 55,501 条混合会话 `adapterStream` PC Node `v22.20.0` 合成基准暖态耗时从 `715–953 ms` 降至 `41–78 ms`，`messages[1]` 指针复用率 `0/3 → 3/3`。
  - 同步更新 [pins.json](runtime/patches/pins.json)（仅 `targetSets.android`）、[companion-task-source-pins.json](runtime/tests/fixtures/companion-task-source-pins.json)、[companion-receipts-engine-pins.json](runtime/tests/fixtures/companion-receipts-engine-pins.json) 与 [android-long-session-history-cache.test.mjs](runtime/tests/android-long-session-history-cache.test.mjs) 回归测试。
- **`0c7591062`** — **DeepSeek 原生 Messages 长会话单侧减扫描 + 发送前可选 `beforeStringify` 弱钩子（Android 运行时专属，零触碰鸿蒙/iOS 与 `pi-ai`）**：
  - [android-long-session-history-cache.diff](runtime/patches/android/android-long-session-history-cache.diff)：
    - `dsh-llm-deepseek` 新增冻结无图消息 `WeakSet` 快路径（覆盖 `prepareImages` 4 趟、`inlineImages` 与 `prepareFileIds` 消除 55k 次 `imageRefs` 生成器分配）；`serialize()` 补齐 frozen `tool` 结果缓存、对缓存出的 `assistant`/`tool_use.input`/文本块递归深冻结防缓存污染、相邻同 role 合并 copy-on-write 省去每轮 55k 次 `.slice()`、第二趟 `tool_use`/`tool_result` 校验改为零分配单趟扫描与按需重排，并借 `WeakSet` 传递 `hasToolChanges` 消除 `betas` 二次全量扫描。
    - `dsh-llm-pi-ai` 同步为 `toPiContextWithImages` 增加冻结无图 `WeakSet` 快路径（同时惠及 Responses / 通用 Anthropic / OpenAI Chat）。
    - 在 55,501 消息 / 77.43 MiB PC Node `v22.20.0` 合成基准下，不装 BC 时裸暖态宿主前置从 `533.2 ms` 降至 `305.9 ms`（非 `JSON.stringify` 降幅 `-81.4%`），线缆 `bodySha256` 100% 逐字节一致。
  - 新增独立单点补丁 [android-messages-before-stringify.diff](runtime/patches/android/android-messages-before-stringify.diff)（仅 2 个小 hunk，位于 Android 补丁链末尾以最小化上游合并冲突）：在 `dsh-llm-deepseek` `prepareRequestExtensions` 调 `JSON.stringify` 前暴露可选 fail-open 钩子 `Symbol.for("bili.messages.beforeStringify")`（仅普通聊天且非空 `sessionId` 触发，浅冻结 `params` 与 `params.messages`，严格校验非空 `model` 与 plain object，消费 rejected Promise、替代体不可序列化时回落 `mergedBody` 且不误触发 `onExtensionsOmitted`；配合 `billion-context` 联合基准在 55.5k 消息下把入站全链路从 `5,612 ms` 压至 `221 ms`、宿主峰值 RSS 降 `267 MiB`，9/9 等价性通过）。
  - 同步更新 [series](runtime/patches/series)、[pins.json](runtime/patches/pins.json)（仅 `targetSets.android`）、[companion-task-source-pins.json](runtime/tests/fixtures/companion-task-source-pins.json)、[test_patch_dsh.py](runtime/tests/test_patch_dsh.py)、[.github/workflows/android-fork-apk.yml](.github/workflows/android-fork-apk.yml) 并补齐 [android-long-session-history-cache.test.mjs](runtime/tests/android-long-session-history-cache.test.mjs) 与 [android-messages-before-stringify.test.mjs](runtime/tests/android-messages-before-stringify.test.mjs) 回归单测。

### 2026-12-20

- **桌面主机切换**：本机连接探测结束时，按当前主机与所选引擎决定是否启动 DSH，修复切换到远端主机后误启动本机 `dsh web` 的问题。
- **合并上游 `v2.1.2`（`f5fd6e51f`）**：双端支持按主机设置默认启动 Agent 并按需拉起 DSH；蜂巢补齐房间与成员管理及自定义昵称；Windows 新增安装器、四步首启向导和应用内更新。

### 2026-12-19

- **合并上游 `v2.0.0` → `v2.1.1`（`5815d9110`）**：引入多 Agent 后端、蜂巢协作、Windows 桌面端、自定义模型渠道和本地协议转换网关，跟进上游主机、远程连接及后台虚拟屏恢复修复。
- **Android 引擎**：迁移到 DSH `0.3.0-rc.2`，重新校验请求预览、手机请求关联、长会话缓存、图片 LRU 与 Responses 序列化前处理五个 Android 专属补丁。保留 Root Shell、原生 chroot 和异常退出后的辅助进程锁恢复。
- **通知与保活**：合入上游通知队列和多后端任务状态，保留任务提示音与前台保亮策略；服务唤醒同时考虑未选中的本机任务。
- **伙伴小屋**：轻量模式可用「她的模型」里的第三方 Messages 或 Chat Completions 模型直接适配；完整模式用角色绑定的会话，支持 OpenCode Responses。首次手动适配会先确认是否建会话，会话不可用时不将适配资料改发给手机模型。切换模型后刷新辅助调用能力。
- **多语言**：为 Fork 独有功能补齐日语、俄语、西班牙语和韩语文案。

### 2026-12-15

- **伙伴小屋**：用 OpenCode 的 Responses 模型适配角色时，补齐缺失的会话路由头，区分服务商返回的错误，不再把请求失败一律归为缺少官方 Key。
- **Android 引擎**：安全模式或配置恢复进程异常退出后，可接管其遗留的 `package.json` 符号链接锁；仍在运行的进程不会因持锁超过一分钟而被接管。
- **合并上游 `v1.9.2`（`a043d6df6`）**：在 `v1.9.1` 基础上新增 App 内 MCP 服务器编辑与连接器账号管理，修复切网后的远程重连、引擎升级后的残留锁接管及安全模式恢复时的锁识别。同步 `dsh-atomic-write` 补丁与测试哈希，保留 Fork 的 Android 专属补丁。

### 2026-12-12
- **合并上游 `main`（`4fa388a58`，自 `v1.8.2` 起 38 个提交 / 333 个文件变更）**：
  - 仅 1 个冲突文件 [NotifyPlugin.kt](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/notify/NotifyPlugin.kt)：保留 Fork 的任务提示音通道 `chime`（`NotifyChimePlayer` 生命周期照旧），同时采纳上游新增的直播卡片倒计时 `scheduleTimer` / `cancelTimer`（`TimerAlarm`），两组 `when` 分支并列且 `else -> result.notImplemented()` 不变；文档注释同步合并。语义核对：`TimerAlarm$Receiver` 经 `ChatNotifier.sessionIntent(sessionId, host, kind, eventId, requestCode)` 发通知、`PhoneNotificationMarker.label(...)` 取零宽标记，均与合并后 Kotlin 签名一致。
  - 运行时补丁链无需改动：上游未改 DSH 引擎版本（仍 `0.2.2-rc.1`），`runtime/patches/` 未被合并触碰（296 个补丁 / series 301 行含 5 行注释 / `pins.json` 原样），WSL 下 `test_patch_dsh.py` 33 项全过（含「补丁文件表 = `pins.json` 声明」「android / ohos `targetSets` 与 `select_dsh_patches` 一致」的结构校验）；上游仅把 PRoot 钉到 Termux `5.1.107.105`（`.104` 已下架）。
  - 主要带入：可视化回复第四批（按需加载技能、五种新图表、长按存图分享、计时器后台提醒）与七处边角修复；交互卡（能当场重算的计算器、函数图、小测验与表单）；「卡片边写边出、全屏放大、计时器与清单、HTML 小应用」；对话查看器与分享页一批加固（折叠轮次按需构建、代码围栏与行尾、emoji 预览、命令与标题定位、暂停优先于自动播放、gzip 上限）；伙伴门廊 15 处修复（完整信箱读取、卡片编辑与草稿、接待与访客上限、结契码恢复顺序、跨手机对聊与串门记忆的推理模型与号码脱敏等，#3496 / #3456 / #3526 在内）；鲸屿与海洋脉搏「失败说清哪一步失败」；iOS 复用已挂载开发者镜像；「来过的日子」新增过去一年对话热力图。
  - 生成物与门禁：l10n（92 个 parts / 10035 键）、`docs/guide`（40 个文件）、`sdk/plugin-kit/skill` 用生成器核对通过（`--check` 均 OK，无内容差异）；`tooling/check_docs_hygiene.py`、`make_replay_viewer.py --check` 通过。
  - 验证：`node --test runtime/tests/*.test.mjs` 与合并前基线逐项一致（728 pass / 329 fail / 491 skipped / 16 cancelled，失败文件集合零差异）——失败全部为环境性（需预置补丁运行时 `DSH_TEST_PREFIX`、Windows `fsync` EPERM 等），无合并引入回归；Flutter 分析因本机未安装 SDK 未运行，真机未跑。
- **API Key 不再静默消失（凭据丢失可见化）**：`flutter_secure_storage` 在 Android 上默认 `resetOnError: true`，解密失败会**永久删除**已存密钥；现改为保留数据、按「已保存但无法读取」提示（API Key 页 / 账号页 / 设置页），提供清除重填，并用 `deepseek_api_key_saved` 标记区分「首次未填」与「丢失」；本地引擎 `$DSH_HOME/.credentials.yaml` 仍有有效值时在连接后回填 App（只 引擎 → App），主动清库恢复后按首次引导处理。
- **「适配这个模型」走她自己的模型路由**：原先固定走手机直连官方端点、必须有官方 Key；现与门廊共用路由，Host 会话的 provider 只要 adapter 带 `prepareCall`（含第三方/自定义渠道）即可用辅助调用，否则回落手机直连；失败文案改为「先在设置里填上 API Key，或打开一个可用的会话」。
- **通知所有权标记改用非空白零宽字符**：前缀由 `U+200B U+2060` 改为 `U+2060 U+2063`（均 `Cf`、零宽、非空白、非 BOM、无组合/断字语义），避免 `U+200B` 被文本栈或空白折叠吞掉后保护失效；`ScreenFormat` 的不可见字符过滤同步，测试断言前缀不含空白类字符。
- **托管 `AGENTS.md` 措辞与默认工作目录**：说明首行明确只接管 `$DSH_HOME/AGENTS.md`（不碰工作区 `AGENTS.md`）；默认工作目录改为「以系统提示里的 working directory 为准，不要假设固定路径」（中英文同步，移除 `/root/workspace` 硬编码替换）。

### 2026-12-11
- **合并上游 `v1.8.2`（`2a5a8514c`，自 `v1.7.0` 起 230 个提交 / 2440 个文件变更）并重算运行时补丁链**：
  - 完整合入 1.8.0 / 1.8.1 / 1.8.2：伙伴「门廊」邻里串门与跨手机真实对聊（加密盲信箱 + 串门记忆）、精简模式、纸面鲸屿卡片与 3D 盒庭精修、双源插件市场与双列创意工坊/主题包实时预览、对话轨迹直跳轮次与消息时间、官方下载渠道与防投毒提示页；1.8.1 修复仅配第三方模型时门廊/酒馆不可用；1.8.0 带来长会话（200+ 轮 / 600+ 工具调用）、冷启动与 120 Hz 动效的性能与视觉打磨，手机操控提示词收窄为仅外发/支付/删除需确认。
  - 36 个冲突文件按「功能互补取并集、同一处取更优实现」解决：Kotlin 侧保留 Fork 的 Android Shell 审批策略、本机输入关联、调用预算、锁屏执行与托管 `AGENTS.md`、`chroot` 兜底，同时采纳上游的 `HandoffTakeover`、懒就绪任务结构、出口分类与异常收尾；Flutter 侧采纳上游玻璃表面「覆盖路由采样抑制」、`app_sheet` 重写、伙伴/设置/工坊新界面，同时保留 Fork 的边缘监听、`_oneLine`、`toolSummaryIntent`、`setChrootEngine`、`cueFilter` 等；l10n、用户指南与插件技能产物全部重新生成。
  - 运行时补丁链合并为 296 个补丁（上游新增 16 个「3 个 `companion-*` + 13 个 `piai-*`」+ Fork 6 个 `android-*`，另叠加 OHOS 专用补丁 31 个；series 共 301 行含 5 行注释），在干净 `npm ci` 前缀上以 `rtbuild.py patch-dsh` 重放，按钉校验全部落地（`target android` 259 条、`ohos` 290 条，0 失败），冲突的补丁体已按「取上游完整改动」解决，未再手工改写 hunk；重钉 5 个 `android-*` 补丁（`android-long-session-history-cache`、`android-phone-prompt-correlation`、`android-request-image-lru`、`android-request-preview`、`android-responses-before-stringify`）在上游新链上的前后 SHA-256，并把 [companion-task-source-pins.json](runtime/tests/fixtures/companion-task-source-pins.json) 中 Android 的 `dsh-agent-loop` 与 `dsh-llm-deepseek` 源文件哈希重钉为合并链实测值，使 `prepare-companion-task-source.py` 校验通过。
  - 上游文档大重构（`docs/design` 由 128 篇精简到 29 篇）：Fork 专属设计文档 [`android-chroot-feasibility.md`](docs/design/android-chroot-feasibility.md) 保留并登记进 [`docs/architecture.md`](docs/architecture.md) §5.3。
  - 修复合并引入的静态错误：[artifact_files.dart](app/lib/state/artifact_files.dart) 在 `_materializeViaClient` 补齐 `prefetchedStat` 参数并透传，[glass.dart](app/lib/ui/theme/glass.dart) 补 `package:flutter/foundation.dart` 导入。
  - 手机停车守卫退役（行为变更）：Fork 的 `!hasParkedScreen(task)` 守卫在合并中让位给上游 `v1.8.2` 的 per-`taskId` `eligible()`——同会话多个并发 run 各自停车并在续期时恢复；JVM 设备测试 A/B 已确认（把守卫加回会使 `PhoneBackgroundCapacityTest.independentlyOwnedScreensSurviveBothEndOrdersAndRenewWithTheirSession` 失败）。
- **`9b299a0d6`** — 修复流式 TTS 把数字区间波浪线切开的问题：`companionSpeakable` 在选择流式断句点时跳过两侧均为数字的 `~` / `～`（如 `30～45°` 不再被切成「30～」），并补回归测试。
- **Android Shell 息屏豁免修复**：开启「息屏 / 锁屏时允许执行」后，同一轮已跑过 GUI 工具的任务被熄屏停止时，Android Shell（含 Root）不再被连坐拒绝——GUI 工具按「被系统中断」提示，Shell 继续执行；用户主动停止仍结束全部工具（`PhoneTaskSessions.kt` / `PhoneTasks.kt`）。
- **通知所有权标记不可见**：`[DSH]` 可见前缀改为零宽格式字符序列（最终采用 `U+2060 U+2063`；`U+200B` 属空白类、可能被文本栈吞掉已弃用），通知标题与按钮不再出现可见标记；标记只用于拒绝点击/滚动本应用通知，从不授予权限（`PhoneNotificationMarker.kt`，`ScreenFormat` 过滤同步）。
- **文档同步**：用户指南补充 Android Shell 执行上限与确认方式可调，并按「息屏 / 锁屏时允许执行」开关区分熄屏时屏幕操作与 Shell 的行为。

### 2026-12-07
- **`a98a6f894`** — **消除轨迹/步骤详情切换掉帧与右侧栏收回/离屏开销**：
  - [app_sheet.dart](app/lib/ui/common/app_sheet.dart) 在 `_AppSheetRoute` 中暴露覆盖路由的 `nextAnimation`（含 `didPopNext` 退场完成自动清理）并在 `_SheetGlass` 中综合判断 `secondaryAnimation`、`nextAnimation` 与 `!isCurrent`，修复 `ModalBottomSheetRoute` 上推入 `MaterialPageRoute` 时 `BackdropFilter` 全程保持模糊重采样导致 120→44–92 fps 掉帧与功耗尖峰的问题。
  - [run_info.dart](app/lib/ui/chat/run_info.dart)、[step_detail_page.dart](app/lib/ui/chat/step_detail_page.dart) 与 [trajectory_sheet.dart](app/lib/ui/chat/trajectory_sheet.dart) 新增按需反向提取且按实例相等判定的 `ScopedTools` 与 `findTurnTrace`，避免在数千轮长会话活跃流式输出时每来一个 token 增量就全量扫描 `s.items` 并重建 `toolsById`（流式未落盘 `seq < 0` 同步短路跳过扫描）。
  - [quick_panel.dart](app/lib/ui/shell/quick_panel.dart) 与 [conversation_overview.dart](app/lib/ui/session/conversation_overview.dart) 新增 `ConversationPanelActivity.active` 并在闭合落地帧后通过 `addPostFrameCallback` 延后拆卸 `.autoDispose` 子树，消除右侧栏收回尾帧卡顿与闭合离屏态在活跃输出期间的 `_Title`/`_Figures`/`_Subagents` 空转计算。
  - 补充 [run_info_test.dart](app/test/chat/run_info_test.dart) 与 [quick_panel_test.dart](app/test/shell/quick_panel_test.dart) 回归单测，并同步将 `run_info_test.dart`、`trajectory_header_geometry_test.dart`、`quick_panel_test.dart` 及相关分析路径纳入 [.github/workflows/android-fork-apk.yml](.github/workflows/android-fork-apk.yml) Fork CI 门禁。
- **`5b5d2965c`** — **闲置暗屏独立审计修复（触摸/失焦重武装与加速度计单次轻碰防双计）**：
  - [MainActivity.kt](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/MainActivity.kt) 修复两处生命周期边界：非 `DOWN`/`UP`/`CANCEL` 的杂散触摸事件在未按屏时若取消了手持探针或唤醒了暗屏，立即重新武装 `scheduleDimTimer()`；新增 `onWindowFocusChanged` 覆写，在通知栏/输入法/分屏等非暂停窗口抢焦且未送达 `ACTION_CANCEL` 时清零 `touchActive` 并重武装暗屏倒计时。
  - [RuntimeWakePolicy.kt](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/runtime/RuntimeWakePolicy.kt) 将 `HandheldMotionDetector` 加速度计回退模式改为相对 1.5 秒探针初始重力基线比对（替代相邻帧差分），避免单次桌面轻碰在上升与回落两帧各计 1 次而误判为持续手持；同步补充 [RuntimeWakePolicyTest.kt](app/android/app/src/test/kotlin/io/github/ccch1mneyyy/dsh_app/runtime/RuntimeWakePolicyTest.kt) 小/大单次轻碰与 `NaN`/`Infinity` 单测。
- **`8bdc03ce1`** — **闲置暗屏防误暗：按屏暂停计时 + 零权限手持微动探测**：
  - [MainActivity.kt](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/MainActivity.kt) 改为在手指按下（`ACTION_DOWN`）时直接暂停暗屏计时器、滑动期间（`ACTION_MOVE`）零定时开销、抬手（`ACTION_UP`/`ACTION_CANCEL`）后重新起计，并补齐滚轮/按键活动重置；倒计时（维持系统息屏时长 3/4、15–45 秒上限防烧屏）到期前通过零权限 `SensorManager`（优先陀螺仪、回退加速度计）短采 1.5 秒，仅在检测到持续手持微动（≥2 个采样点超阈值）时顺延不暗屏，平放静置照常压暗。
  - [RuntimeWakePolicy.kt](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/runtime/RuntimeWakePolicy.kt) 与 [RuntimeWakePolicyTest.kt](app/android/app/src/test/kotlin/io/github/ccch1mneyyy/dsh_app/runtime/RuntimeWakePolicyTest.kt) 新增纯 Kotlin `HandheldMotionDetector` 及静止/单次误碰/手持微动单测。
- **`ed65b97ef`** — **合并上游 `v1.7.0`（`2afdebaf5`，21 个提交）并重算运行时补丁链**：
  - 完整合入上游 `v1.7.0` 正式版：对话消息原地切换版本（`#2100`）、手机操控 Batch 3/5/6/7（后台任务停靠屏 `parkScreen` / 接管 `handoffToMain` / `PhoneCallWork.holdUntilReply`）、独立内测通道 `DSH Run`（`.run`，与我们 `--side` 的 `DSH Go+` `.test` 完全隔离）、`chimneys.ai` 域名迁移与伙伴看屏记忆修复。
  - 将 Fork 的 [android-phone-prompt-correlation.diff](runtime/patches/android/android-phone-prompt-correlation.diff) 变基到上游新增的 `companion-screen-line-checkpoint.diff` 之上，在 [pins.json](runtime/patches/pins.json) 与 [series](runtime/patches/series) 中精确重算并验证了全部 243 个 Android 补丁与 274 个 OHOS 补丁的 SHA-256 链。
  - 合并审计并修复 1 个 P0 + 2 个 P1：[PhoneTaskSessions.kt](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/phone/PhoneTaskSessions.kt) 在 `stopAll` 启用 `preserveShell` 时同步清零被停任务的 `parkEpoch`（改绑 `screenStopEpoch`）并递增每任务 `stopEpoch`，防止息屏后误停靠虚拟屏卡死 `BackgroundControl.interruptRequested`；[chat_screen.dart](app/lib/ui/chat/chat_screen.dart) 与 [chat_state.dart](app/lib/state/chat_state.dart) 在 `_sendVersionPrompt` 中区分普通输入（`sendFromComposer`）与「重新回答」（`send`），防止为历史/远端消息伪造本机输入回执；[PhoneControl.kt](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/phone/PhoneControl.kt) 将 `localPromptReceipts.matches(...)` 改为准入后延迟求值；[DshService.kt](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/runtime/DshService.kt) 保留全部 `PhoneNotificationMarker.label(...)` 标记；[build.gradle.kts](app/android/app/build.gradle.kts) 与 [LauncherManifestTest.kt](app/android/app/src/test/kotlin/io/github/ccch1mneyyy/dsh_app/icons/LauncherManifestTest.kt) 同步兼容 `DSH Run` 与 `DSH Go+`；[README.md](README.md) / [README.en.md](README.en.md) 基线更新至 `v1.7.0`。
- **`7de59f325`** — **纯 `android_shell` 中断记账收窄 + 上下文卡片 + 现场确认放行（A + B + C1 Plus）**：
  - **C1 Plus**：[PhoneTaskSessions.kt](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/phone/PhoneTaskSessions.kt) 在纯 `android_shell` 调用拿到明确退出码（或启动前被拒）并物理排空后立即清理 journal，消除「命令已结束但 AI 仍在输出期间进程被杀」导致的长时假阳性锁；对 `timedOut` / `cancelled` / `transportLost` / `cleanupFailed` 等不确定终态保守留到轮次结束再清理。
  - **B**：[PhoneTaskJournal.kt](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/phone/PhoneTaskJournal.kt) 保持核心 `records` 5 字段 schema 100% 兼容上游，另以故障隔离 sidecar 持久化脱敏摘要（`safeSummary`：`type` 恒不落盘、`open(url)` 仅留 `scheme://host`、`android_shell` 仅留去路径/环境变量后的命令名，从不喂给模型）；新增 [phone_interruption_banner.dart](app/lib/ui/phone/phone_interruption_banner.dart) 在主聊天页顶部（与 `BackgroundNetHost` 自动错层）、[phone_control_screen.dart](app/lib/ui/phone/phone_control_screen.dart) 与 [android_shell_page.dart](app/lib/ui/phone/android_shell_page.dart) 统一展示时间/会话/工具/脱敏命令并支持跳转原对话与一键核销。
  - **A**：[PhonePrompts.kt](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/phone/PhonePrompts.kt) 与 [PhoneControl.kt](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/phone/PhoneControl.kt) 在后续手机工具/`android_shell` 调用撞上残留中断记录时直接弹原生确认卡（绑定 `task.tasks` 生命周期与剩余期限），点「允许一次」即当场核销并继续执行本次调用；补充 [PhoneTaskJournalTest.kt](app/android/app/src/test/kotlin/io/github/ccch1mneyyy/dsh_app/phone/PhoneTaskJournalTest.kt)、[PhoneTaskSessionsTest.kt](app/android/app/src/test/kotlin/io/github/ccch1mneyyy/dsh_app/phone/PhoneTaskSessionsTest.kt) 与 [phone_task_interruption_test.dart](app/test/phone/phone_task_interruption_test.dart) 单测并纳入 Fork CI。

### 2026-12-05
- **`54d55d8d5`** — **独立审计修复（右侧栏生命周期、意图开关缓存与 `AppStrings` 格式化顺序）**：
  - [quick_panel.dart](app/lib/ui/shell/quick_panel.dart) 引入 `_ConversationPanelHost`：闭合态仅在 `chatProvider(sessionId)` 已活跃时预热（修复占位 `chatBuilder` 测试如 `alert_host_test` 被私自拉起 `ChatController`/WebSocket 的回归），并锁存已落位的 `_settled` 状态直到面板完全关至 `0` 或切换会话，消除滑关/轻碰时的闪白与 5 个 `.autoDispose` provider 销毁重拉；与 [glass.dart](app/lib/ui/theme/glass.dart) 同步放行 `AlwaysStoppedAnimation(1)` 落位判定。
  - [home_shell.dart](app/lib/ui/shell/home_shell.dart) 在禁用右侧栏或宽屏侧边栏模式下传 `sessionId: null`，避免后台白跑预热。
  - [AppStrings.kt](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/i18n/AppStrings.kt) 改为先替换资源模板再 `String.format`，避免动态参数中的兄弟应用名 `"DSH Go"` 被误改为 `"DSH Go+"`，并补充 [LauncherManifestTest.kt](app/android/app/src/test/kotlin/io/github/ccch1mneyyy/dsh_app/icons/LauncherManifestTest.kt) 单测。
  - [companion_log.dart](app/lib/ui/companion/companion_log.dart) 与 [companion_page.dart](app/lib/ui/companion/companion_page.dart) 将 `toolSummaryPreferIntent` 纳入 `Expando` 缓存键并实时监听开关；[tool_view.dart](app/lib/ui/chat/tool_view.dart) 修正纯空白命令回退意图时的等宽字体判断；[test_defaults.dart](app/test/support/test_defaults.dart) 重置全局默认开关并清理未引用的 `hubSettingsToolIntentHint` 文案键。
- **`10cfc4186`** — **原生通知与提示文案统一 `DSH Go+` 品牌**：在 [AppStrings.kt](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/i18n/AppStrings.kt) 中引入幂等 `brand()` 统一覆盖 `phone_prompt_result_title`（「DSH Go+ · 任务完成」）等全部 Android XML 字符串，简化 [PhonePromptUi.kt](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/phone/PhonePromptUi.kt) 并补充 [LauncherManifestTest.kt](app/android/app/src/test/kotlin/io/github/ccch1mneyyy/dsh_app/icons/LauncherManifestTest.kt) 单测。
- **`14363e152`** — **消除右侧栏滑出掉帧**：在 [home_shell.dart](app/lib/ui/shell/home_shell.dart) 用 `ValueNotifier<bool>` + `ListenableBuilder` 替代 `setState`，避免拖动首帧重建整壳；在 [quick_panel.dart](app/lib/ui/shell/quick_panel.dart)、[conversation_overview.dart](app/lib/ui/session/conversation_overview.dart) 与 [conversation_panel.dart](app/lib/ui/session/conversation_panel.dart) 保持 `ConversationPanel` 复合并通过 `ConversationPanelActivity` 将 PR、进度、后台任务、预设、定时与插件延后至落位后加载；在 [turn_summary.dart](app/lib/ui/chat/turn_summary.dart) 新增轻量缓存 `sessionChangedFileCount` 跳过完整 diff/patch 解析；在 [glass.dart](app/lib/ui/theme/glass.dart) 要求 `AnimationStatus.completed` 才启用 `BackdropFilter`，消除弹簧过冲期间模糊闪烁。
- **`caa8a77e6`** — **工具缩略行优先显示 AI 意图 + 设置开关**：在 [settings_state.dart](app/lib/state/settings_state.dart) 新增默认开启的 `toolSummaryPreferIntent`（「设置 → 外观 → 工具摘要显示意图」，含中英双语 l10n、设置搜索词条与诊断导出），在 [tool_view.dart](app/lib/ui/chat/tool_view.dart) 及 `ChatList` / `ToolRow` / `ToolGroup` / `ReplayList` / `runActivityProvider` / `TrajectorySheet` / `StepDetailPage` / `SessionDetailPage` 全链路接入实时响应式切换，折叠行命中 AI `description` 时以正文比例字体显示意图，无意图或关闭开关时回退等宽命令/代码。
- **`506b8fd42`** — **合并上游 `upstream/main`（`63d05e34f`，356 个提交）并退役 `PhoneFastActions`**：完整合入上游手机操控快车道（`run`/`task`、`expect`、参数化技能脚本）、Android 17 后台虚拟屏修复 `#2897`、语音通话后台与锁屏保活 `#2766`、伙伴小屋重构 `#2765`、对话流读图微缩图条 `#2589`、富文件预览 `#2466`、PRoot `5.1.107.104` 等更新；正式下线已被上游快车道全面取代的 `PhoneFastActions.kt` 与 `SafetyGate.filterScreenResult`，收窄长期合并冲突面。

### 2026-12-02
- **`cbabf7b96`** — **统一任务提示音与上游 1.6.1 声音/触感开关，并修复试听无声**：
  - 根因：原 [NotifyChimePlayer](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/notify/NotifyChimePlayer.kt) 使用 `AudioTrack(MODE_STATIC)` 播放极短极轻的合成正弦波，AudioFlinger 路由起音 50ms 期间能量已大幅衰减导致试听听不见；且 `v1.6.1` 合入的上游 `Feel` 声音系统把前台完成/确认/提问/出错音与发送/开关操作音混在同一开关下，与 Fork 的「应用内提示音」彼此独立、互相打架。
  - 修复：
    - [NotifyChimePlayer.kt](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/notify/NotifyChimePlayer.kt) 改为 `SoundPool` 直接复用上游内置 WAV 音色（`assets/sounds/{done,approval,question,error,settle}.wav`，白名单校验，低/中/高对应 `0.35 / 0.70 / 1.00` 增益），彻底解决试听无声与音色割裂。
    - [feel.dart](app/lib/feel/feel.dart) 增加可选 `Feel.cueFilter`，Android 上由 [notify_state.dart](app/lib/state/notify_state.dart) 接管全部任务提醒音（`done / settle / approval / question / error`），使其严格受「设置 → 通知 → 应用内提示音」（新增 **始终** 档，共 `关闭 / 仅保亮期间 / 未看屏时 / 始终` 4 档 + 音量 + 夜间静音，且不依赖系统通知横幅总开关）统一管控，不与上游重复发声；发送/开关/长按/模式切换等操作音与震动仍由上游「声音与触感」独立管理，并在 [notification_settings.dart](app/lib/ui/settings/notification_settings.dart) 增加一键直达「声音与触感」入口。
    - 更新 [NotifyChimePolicyTest.kt](app/android/app/src/test/kotlin/io/github/ccch1mneyyy/dsh_app/notify/NotifyChimePolicyTest.kt)、[feel_test.dart](app/test/feel/feel_test.dart) 与 [test/notify/support.dart](app/test/notify/support.dart)，并纳入 Fork CI 校验。
- **`56707533b` / `e4a918dcf`** — **合并上游 `v1.6.1`（`f990e0694`，含 `v1.6.0` 满月纪念版 + `v1.6.1` 启动自动进首页修复）**：
  - 完整合入上游 **声音与触感**（`FeelPlugin` / 线性马达与界面音效）、**小鲸鱼启动动画**（自动复用 `AppInfo.name` 展示 `DSH Go+`，并包含 `v1.6.1` 播完自动进入首页与壁纸静音修复）、**视频壁纸与带声音启动视频**、**满月纪念卡片**、**侧栏 PR 行识别优化**与鸿蒙图像编解码库配方修复。
  - 解决两处轻量合并冲突：在 [AndroidManifest.xml](app/android/app/src/main/AndroidManifest.xml) 同时保留 `SCHEDULE_EXACT_ALARM` 与 `VIBRATE` 权限，在 [android_features_test.dart](app/test/state/android_features_test.dart) 同时保留 `chroot-engine`、`managed-agents-md` 与 `feel-sounds`、`feel-launch-sound` 校验；同步更新中英文 `README` 基线至 `v1.6.1` 并将 `android_features_test`、`feel_test`、`whale_motion_test`、`launch_cold_test` 纳入 Fork CI 门禁。

### 2026-12-01
- **`052dcc60d`** — **插件 WebUI 设置页通用自动适配（`SchemaConfigAdapter` 回退网页岛）+ 网页岛打开提速**：
  - 根因：当插件通过 `/dsh-go/v1/plugin-config` 返回不可原生配置（如 schema 含 `z.any()` 报 `unsupported-schema`）或只读锁定（如 `cordis.patch.yml` 覆盖报 `overridden`）时，`SeatInventory.from` 仅查了 `settings/describe` 的 volatile 字段，仍被 `SchemaConfigAdapter` 抢占跳进 `PluginConfigPage`，导致出现「全灰无法点击」或死胡同「暂不支持在这里设置」，无法直达插件自带 WebUI。
  - 修复：
    - [seat_inventory.dart](app/lib/plugins/seams/seat_inventory.dart) 与 [seat_state.dart](app/lib/plugins/seams/seat_state.dart) 接入 `pluginConfigProvider` 条目状态：对 `!configurable` 或「本机/SSH 可达 Web 且 `readOnly`」的插件命名空间自动让出原生表单，使 `SeatPlanner` 自动回退到插件自带 WebUI 网页岛（无需手动配置 `ui.json`；Relay 离线无法开 Web 时保留只读原生页）。
    - [plugin_config_page.dart](app/lib/ui/plugins/config/plugin_config_page.dart) 在 `_unavailable`（「暂不支持在这里设置」）页对带 WebUI 占位的插件提供「在网页版设置」直达按钮，避免死胡同。
    - 提速网页岛与设置跳转：[dsh_web_open.js](app/assets/web/dsh_web_open.js) 与 [island.js](app/assets/islands/island.js) `waitFor` 轮询步进从 `120ms` 降至 `40ms`、`settleMs` 默认从 `150ms` 降至 `60ms`，[island_budget.dart](app/lib/ui/plugins/islands/island_budget.dart) 前台离屏保活 `hiddenGrace` 从 `30s` 延至 `120s`（后台清理与内存压力淘汰策略不变），显著缩短首次与重复进入延迟；补充 [seat_inventory_test.dart](app/test/plugins/seams/seat_inventory_test.dart) 与 [plugin_config_page_test.dart](app/test/plugin_config/plugin_config_page_test.dart) 单测并纳入 Fork CI。
- **`db540b564`** — **修复手机窄屏（`< 768px`）插件 WebUI 设置页（`settings.section` 网页岛）与设置深链打不开**：
  - 根因：DSH `0.2.2-rc.1` 在 `< 768px` 启用内置移动侧栏抽屉并将折叠态 `sidebarCol` 标记为 `inert`，而 `@deepseek-ai/dsh-client-ui-primitives` 的 `Menu` 在锚点位于 `[inert], [hidden]` 内时会首帧立即自闭；导致 `dsh_web_open.js` 的 `openSettings` 点击账号菜单后菜单瞬间关闭，所有 `settings.section` 网页岛 15 秒超时回退「在网页版打开」。
  - 修复：[dsh_web_open.js](app/assets/web/dsh_web_open.js) 在设置入口位于 `[inert]` / `[hidden]` 内时先点官方抽屉按钮（`button[data-sidebar-opener]`）展开侧栏，等解除 `inert` 后再点账号菜单打开设置；补充 [settings_page_harness.mjs](app/test/web/support/settings_page_harness.mjs) 与 [web_open_settings_test.dart](app/test/web/web_open_settings_test.dart) 单测。
- **`db540b564`** — **修复 Android 17 `toybox mount` 传播隔离兼容（Root `chroot` 启动）**：
  - 根因：Android 17 `toybox 0.8.13-android` 对单参数 `mount --make-rslave /` 与 `mount -o rslave /` 会报 `bad /etc/fstab` 失败，导致开启挂载传播隔离检查后 `chroot` 退出并回退 `tawcroot`。
  - 修复：[ChrootLaunch.kt](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/runtime/ChrootLaunch.kt) 优先使用不依赖 `/etc/fstab` 的 `mount -t none -o rslave none /`（并保留 `rprivate` 与 util-linux `--make-rslave/--make-rprivate` 回退）解除挂载传播，并更新 [ChrootLaunchTest.kt](app/android/app/src/test/kotlin/io/github/ccch1mneyyy/dsh_app/runtime/ChrootLaunchTest.kt)。
- **`17ef77b82`** — **修复本机产物读取订阅 `localRuntimeProvider` 的耦合**：在 [connection_state.dart](app/lib/state/connection_state.dart) 与 [artifact_files.dart](app/lib/state/artifact_files.dart) 将 `chrootEngineActive` 直接携带在 `HostConnection` 上，替代在产物读取路径直接监听 `localRuntimeProvider`，避免无本机运行时的测试与远端会话触发多余依赖。
- **`d1eae3b47`** — **全量安全审计加固（1 P0 + 13 P1 + 12 P2）+ TTS 三类符号归并升级**：
  - **Root `chroot` 与宿主安全**：用 App 私有 `SharedPreferences`（`chrootDirty` / `chrootRootfsTouched`）替代 Guest 可写 PID 文件作为 `su` 清理触发源；在 `ChrootLaunch.prepare()`、`cleanupScript()` 与 `HostMounts` 逐级校验 `[ ! -L ... ]` 拒绝符号链接劫持；移除挂载传播解耦 `|| true` 并逐条校验 `/proc/self/mountinfo` 中 `/` 及 `$ROOTFS` 全部前缀挂载点不再含 `shared:`；移除 `awk` 依赖、`reset` 启用 `fullRootfs = true`（含顶层隐藏目录）并校验清理返回值；`stopAndCleanup()` 输出重定向 `/dev/null` 防管道写满死锁；回退 PRoot 时立即撤销 `PhoneBridge` / `SiwcStoreBridge` 的 `allowRootPeer`；[GuestFiles.resolve()](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/files/GuestFiles.kt) 移除 `hostMounts`/`phoneRoot` 符号链接早退绕过，统一重映射后走段校验与 `NOFOLLOW_LINKS`。
  - **唤醒策略与宿主生命周期**：修复 `DshService` `ACTION_INSTALL` 过早调用 `evaluateWakePolicy` 导致安装期未持 WakeLock；全链路改用 `SystemClock.elapsedRealtime()` 单调时钟与 `inFlightProbes` 计数；`ACTION_STOP` 与冷启失败同步清持久化闹钟并屏蔽过期探针回调；桥接失败不再重挂过期时间戳；`MainActivity.onStop()` 核对当前实例防旧实例覆盖；`NotifyChimePlayer` 补齐 `close()` 与并发节流。
  - **手机操控、Root Shell 与连点链**：`PhoneFastActions` 停止解析 OCR 区、`BackgroundTree.cap()` 合并空白、`runTapChain()` 校验 `driver.target().label` 防 UI 文本伪造 ID 劫持连点；`filterScreenText()` 保留底部安全提示，`SafetyGate.filterScreenResult` 区分整屏拒读与仅删图脱敏并向 `postOpenFastActions` 透传；`waitForText()` 被停止抛 `InterruptedException`、锁屏显式返回 `locked`；`runTapChain()` 保留第 2+ 步拒绝对话决策、检查暂停与锁屏；`PhoneTaskSessions` 仅在息屏时保活纯 Shell 任务、引入单调 `screenStopEpoch`、锁屏 Shell 放行不解除会话级 `SCREEN_OFF` 围栏；关闭开关/切后端重置 `allowWhenLocked`；`LocalPromptReceipts` 为未绑定回执增加 5 分钟单调 TTL；修复 `BackgroundControl` 吞中断与 `PhoneSelfCheck` 异常主线程释放。
  - **Flutter / TTS / 产物回退 / OHOS**：将伙伴语音规整移至调用侧（修复 `companion_voice_source_test` 与空微任务乱序）；对齐三类符号批处理与中文间斜杠规则，修复 `\n` 段落保留、`左 ~ 右`、`好吧……。`、流式 `30～` / `30 ～ 45°` 分句与括号斜杠/`30°C/分钟` 幂等性；本机 Android 产物 HTTP 回退严格限定仅 `chrootEngineActive` 生效且仅映射 `not-found` 为 `missing`；将 `managedAgentsMd` 开关设为 Android 专属并同步更新中英文 `README` 至 `v1.5.0`。
  - **Runtime 补丁、Bridge 与 Fork CI**：`android-responses-before-stringify.diff` 限定非空 `sessionId`、传浅冻结 `hookParams` 并校验 `model`/`input`；`android-long-session-history-cache.diff` 对空工具名跳过写入 `__dshPiAssistantCache`、冻结 `__dshResponsesAsstCache` 条目并将 `allowedToolCallProviders` 纳入缓存键；`schedule-wake.js` 修复 `running` 判活与同步异常 503 兜底；[android-fork-apk.yml](.github/workflows/android-fork-apk.yml) 补齐遗漏单测与 `key.properties` ASCII 转义。
- **`d8032f9f1`** — **Android 运行时活跃请求图片内存 LRU + OpenAI Responses `beforeStringify` 可选钩子（`android-request-image-lru.diff` + `android-responses-before-stringify.diff`）**：在 [android-request-image-lru.diff](runtime/patches/android/android-request-image-lru.diff) 中为 `LocalAttachmentStore.requestVersion` 新增有界内存 LRU（`32 MiB` / `128` 张，保留调用方 `ref` 展示字段、严格核对 `mediaType`/`width`/`height`/`bytes` 防止损坏引用误命中、命中路径仍遵守 `AbortSignal`），并在 `dsh-llm-pi-ai` 与 `dsh-llm-deepseek` 通过 `WeakMap` + `Buffer.from(data.buffer, data.byteOffset, data.byteLength)` 复用 Base64 字符串（随 LRU 淘汰自动回收，零泄漏）；同时在 [android-responses-before-stringify.diff](runtime/patches/android/android-responses-before-stringify.diff) 中于 `openai-responses.js` 进 `client.responses.create` 前预埋 fail-open 可选钩子 `Symbol.for("bili.responses.beforeStringify")`（按每次尝试传原 `params`、拦截 thenable/非纯对象，支持 `billion-context` Phase B 增量序列化并兼容重试）；同步登记至 [pins.json](runtime/patches/pins.json)（仅 `targetSets.android`，不动鸿蒙）、[series](runtime/patches/series)、[test_patch_dsh.py](runtime/tests/test_patch_dsh.py) 与 [android-fork-apk.yml](.github/workflows/android-fork-apk.yml) CI 门禁，补齐 [android-request-image-lru.test.mjs](runtime/tests/android-request-image-lru.test.mjs) 与 [android-responses-before-stringify.test.mjs](runtime/tests/android-responses-before-stringify.test.mjs) 单元测试。

### 2026-11-30
- **`050ecb85c`** — **全端统一 `DSH Go+` 显示名 + 全后端 TTS 文本规整**：在 [build.gradle.kts](app/android/app/build.gradle.kts) 同步导出 `BuildConfig.APP_NAME` 供 [AppStrings](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/i18n/AppStrings.kt)、[PhonePromptUi](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/phone/PhonePromptUi.kt) 与 [PictureShortcutPlugin](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/icons/PictureShortcutPlugin.kt) 复用，并在 [app_info.dart](app/lib/state/app_info.dart) 与 [build-apk.sh](tooling/build-apk.sh) 为 `--side` 构建注入 `DSH_APP_NAME=DSH Go+`，使桌面图标、最近任务卡片、通知标题、前台服务、实时活动、开屏页与关于页全端统一为 `DSH Go+`（不改动常规构建与上游单测）；同时在 [speech_out.dart](app/lib/speech/speech_out.dart) 新增幂等 `normalizeSpeechText()` 并接入 `speakable()`、`SpeechChunker.take()` 与 [CompanionSpeaker.speak()](app/lib/companion/companion_voice.dart)，覆盖消息朗读、语音通话流式出口、伙伴语音及全部 TTS 后端（DeepSeek / 小爱 / 系统 / 预设 / OpenAI / 自定义 API / OHOS），规整数字/百分比范围（保护日期与标识符）、负数温度、比较符与算术符号、温标/角度与常用多字母单位（不动单字母单位与 `/`）、14 组常见比例白名单（如 `16:9` → `16比9`）、时刻（`20:47` → `20点47分`）、箭头、中圆点、全角括号/引号/书名号及 Emoji/装饰符，并修复 `SpeechChunker` 在 `20:47` / `30～45°` 处误切句，补齐 [speech_out_test.dart](app/test/speech/speech_out_test.dart) 与 [companion_voice_test.dart](app/test/companion/companion_voice_test.dart) 单测并纳入 Fork CI 门禁。
- **`206fcd1d8`** — **修复纯 Android Shell 任务点通知卡片/悬浮条返回应用被静默暂停，以及暂停超时 10 分钟错报为「用户停止」**：在 [DshService](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/runtime/DshService.kt)（`ACTION_PHONE_BACK`）与 [ControlOverlay](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/phone/a11y/ControlOverlay.kt)（`backToApp`）对纯 `android_shell` 任务（`taskShellOnly`）与后台虚拟屏一致保持放行，点击通知实时卡片或悬浮条切回应用不再自动暂停任务（手动点暂停/停止仍照常生效）；同时修复 [PhoneTaskSessions](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/phone/PhoneTaskSessions.kt) 在 `awaitResume(10m)` 超时后误走 `stopped()` 错报成「你停止了本轮手机操作」的缺陷，改为返回 [PhoneCore.PAUSED_TIMEOUT_MESSAGE](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/phone/PhoneCore.kt) 并写入 `paused` 操作日志，补充对应单元测试（[PhoneTaskSessionsTest](app/android/app/src/test/kotlin/io/github/ccch1mneyyy/dsh_app/phone/PhoneTaskSessionsTest.kt)）。
- **`87ec9c474` / `e71713519`** — **合并上游 `v1.5.0`（`25a869721`）、桌面更名为 `DSH Go+` 并柔化应用内提示音**：零冲突同步上游 `v1.5.0` 及后续本地插件归档导入（含侧栏信息卡与 PR/CI 状态、小屋聊天记录、选区玻璃手柄、图片解码与内存优化、插件市场风险提示等）；将并行包（`io.github.ccch1mneyyy.dsh_app.test`）的桌面显示名从 `DSH Go 测试` 改为 **`DSH Go+`**（保留上游 4 套图标与开屏联动，覆盖升级零数据丢失）；同步更新 [NotifyChimePolicy](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/notify/NotifyChimePolicy.kt) 音色为柔和的 `C5 → G5` 双音余弦包络提示音（0.38 秒），消除单频高频「嘀」的突兀感。
- **`8344ecbf9` / `b9a7218ae`** — **暗屏任务完成后保持暗屏至系统锁屏 + 新增「应用内任务提示音」**：优化 [MainActivity](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/MainActivity.kt) 闲置调暗收尾：保亮任务在暗屏期间结束后不再突然闪亮，直接维持暗屏直到系统自动息屏锁屏（触屏、切出或关闭暗屏开关仍瞬间恢复原亮度）；同时新增 [NotifyChimePolicy](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/notify/NotifyChimePolicy.kt) 与 [NotifyChimePlayer](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/notify/NotifyChimePlayer.kt)（含 `8344ecbf9` 补齐 `AudioTrack.STATE_UNINITIALIZED` 写入前检查），在「设置 → 通知」提供 Android 应用内短提示音（`关闭 / 仅保亮期间 / 未看屏时` 三档、`低 / 中 / 高` 独立音量、`22:00–07:00` 夜间静音与试听），以通知音频流实时合成柔和短提示音，严格尊重静音/振动/勿扰模式与通话/语音状态，并抽象 `ChimeSource` 便于后续扩展自定义提示音。
- **`7a8e853d8`** — **修复本机产物回退读取的 `DshException` 错误映射**：在 [artifact_files.dart](app/lib/state/artifact_files.dart) 将本机引擎 HTTP 回退读取抛出的 `DshException` 映射为缺失提示，避免透传底层异常栈。

### 2026-11-29
- **`2a4b9cb91`** — **新增「闲置时调暗屏幕」子开关与 `chroot` 产物本机引擎回退读取**：在「设置 → 后台保活 → 后台唤醒策略 → 前台保持亮屏」新增默认关闭的「闲置时调暗屏幕」子开关：保亮期间无触摸达到系统息屏时长的 3/4（15–45 秒）后仅将 [MainActivity](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/MainActivity.kt) 窗口压至最低暗光（`0.01f`，不改系统亮度、无需额外权限），任意触摸/切出应用/停止保亮瞬间恢复原亮度；在 [artifact_files.dart](app/lib/state/artifact_files.dart) 为本机直读 `resolveGuest` 失败时增加自动回退至本机引擎 HTTP `statFile`/`readFile` 读取路径，根治 `chroot` 写出的 `root:root`（无 SELinux MLS 分类）交付物在运行期间分享/打开/看图提示「找不到文件」的问题；同时在 [ChrootLaunch.kt](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/runtime/ChrootLaunch.kt) 将常规停机清理超时放宽至 15 秒并纳入 `/home` 归还，保障切回 PRoot 时同样完整可读。
- **`99db7d6c5`** — **新增「前台保持亮屏」（关闭 / 仅充电时 / 始终 + 仅在任务执行时有效）、息屏终止后台屏回执与截图文案澄清**：在「设置 → 后台保活 → 后台唤醒策略」新增默认关闭的「前台保持亮屏」三档（`关闭 / 仅充电时 / 始终`）及默认开启的「仅在任务执行时有效」子开关：直接作用在 [MainActivity](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/MainActivity.kt) 窗口的 `FLAG_KEEP_SCREEN_ON`（零悬浮窗、零额外权限，切出应用或按电源键立即失效），复用现有 `turnRunning / engineBusy / phoneTaskActive` 状态（无额外引擎探针）在长程混合任务期间防止误息屏锁屏；同时在 [BackgroundDisplay](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/phone/background/BackgroundDisplay.kt) 增加息屏/锁屏终止后台屏后的明确回执（`backgroundStopped: screenOff`），并将敏感页扣留坐标凭据的提示改为明确区分「截图已获取」与「坐标凭据未下发」。
- **`047707f2a`** — **修复后台唤醒模式切换组件传参**：修正 [background_guide_page.dart](app/lib/ui/settings/background_guide_page.dart) 中 `PillSegment` 的位置参数调用。
- **`a35d7f592`** — **修复后台屏 helper 进程退出后「自动重连」模式不自动重生**：在 [BackgroundControl.driverForTask](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/phone/background/BackgroundControl.kt) 中，当已开启自动重连（`keep.enabled`）且当前通道已失活时，主动触发带内置退避保护的 `restoreKeptChannel()`（最长等待 10 秒）拉起 `:vdisplay` helper，避免被杀或崩溃后一直卡在「不打扰模式的特权通道未就绪」。
- **`ad44ddda2`** — **修复 `chroot` 退出未同步 SELinux 标签导致切回 `chroot` 触发 `AccessDeniedException` 回退 `tawcroot`**：将 [ChrootLaunch.cleanupScript](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/runtime/ChrootLaunch.kt) 常规收尾路径（`includeEnginePaths = false`）也统一升级为 `chown -Rh` + `chcon -Rh`（对齐宿主 `rootfs` 的完整 MLS 分类标签，消除 `find -exec` 的 `E2BIG` 隐患）；并在 [DshProcess.start](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/runtime/DshProcess.kt) 执行 `untangleTawcroot()` 前先修复残留属主与 SELinux 上下文，避免应用 UID 扫描 `root/.dsh/.../.bin/cordis` 时因缺少 MLS 分类被拒而误判 `chroot` 启动失败。
- **`734c30c7a`** — **修复 Android 17（API 37）后台屏（不打扰模式）`ApplicationSharedMemory` 未初始化崩溃**：在独立特权 helper 进程入口（[PrivilegedDisplayMain](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/phone/background/PrivilegedDisplayEntry.kt) 与 [PrivilegedDisplayHost](app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/phone/background/PrivilegedDisplayHost.kt)，同时覆盖 Root / 自连 ADB / Shizuku / Sui）初始化只读 `ApplicationSharedMemory` 映射（动画倍率为 `1.0f`，只读全 0 nonce 避免污染 `PropertyInvalidatedCache`），修复 Android 17 `WindowManagerGlobal.getWindowManagerService()` 抛出 `IllegalStateException: ApplicationSharedMemory not initialized` 导致 `open(background:true)` 失败的问题；同时在 `DshPrivDisplay` 日志与 `ERROR_DETAIL` 中附带异常消息与调用栈首帧。
- **`684a1cd48`** — **后台唤醒策略（智能休眠与定时唤醒 / 持续唤醒）**：修复 `DshService` 永久持有无超时 `PARTIAL_WAKE_LOCK` 阻止系统 Doze 的问题：新增 `RuntimeWakePolicy`（10 分钟安全超时 + 90 秒续期 + 60 秒空闲宽限 + 45 秒闹钟唤醒窗口）、`ScheduleAlarmCoordinator` 与 `ScheduleWakeReceiver`（覆盖 `BOOT_COMPLETED` / `MY_PACKAGE_REPLACED` / `TIME_SET` / `TIMEZONE_CHANGED` / `SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED` 与无权限降级 `setAndAllowWhileIdle`），在 `dsh-go-bridge` 新增本机回环 `/dsh-go/v1/schedule/wake` 路由对接 `dsh-schedule` 墙钟重算（错过周期至多补一次）与活跃轮次探测；在「后台运行」设置页提供 **智能休眠** / **持续唤醒** 切换及精确闹钟权限直达入口（中英文同步）。
- **`44ae4b9fe`** — **Node 老生代上限放宽至 4 GB & `chroot` 升级属主/SELinux 全量加固**：将 `PerformanceRules.oldSpaceMiB` 硬顶从 `2048 MB` 放宽至 `4096 MB`（保留 `物理内存 / 4`，16 GB 手机可拿满 4 GB 避免大中文会话冷启动 OOM）；同时将 `ChrootLaunch` 升级前属主修复改为 `chown -Rh` + 同步 SELinux 上下文，彻底免疫 toybox `E2BIG` 与跨 App 搬运文件导致的非本应用 UID 权限锁死。
- **`d305f5e0b`** — **Root `chroot` 原地升级属主修复**：在 `RuntimeController.install()` 与 `reset()` 进入引擎安装/恢复前调用 `ChrootLaunch.stopAndCleanup(..., includeEnginePaths = true)`，补齐 `opt/`、`usr/local/` 与 `engine.upgrade` / `engine.done` 的 `uid 0` 属主修复，并在 `EngineUpgrade.move()` 报错里输出具体相对路径，修复 `chroot` 模式下原地引擎升级触发 `could not move engine upgrade entry` 的问题。
- **`671a1d83a`** — **`android-long-session-history-cache.diff`**：为 `dsh-llm-pi-ai`、`@earendil-works/pi-ai`（`sanitize-unicode`、`transform-messages`、`openai-responses-shared`）与 `dsh-llm-deepseek` 增加冻结长会话历史 `WeakMap`/`WeakSet` 缓存与 `isWellFormed()` 快路径，补齐 `android-long-session-history-cache.test.mjs` 单测，提升长会话首字输出速度。

### 2026-11-28
- **`079f7e771` / `c1eaaa1c5`** — 新增 `FORK_CHANGELOG.md` 与中英文 `README` 顶部 Fork 说明，并明确 `fork` 默认分支及 Android 专属运行时补丁边界。
- **`ed3c275c7`** — `open` 结合 `then` / `wait_for` / `query` 时，若最终前台包名等于目标包名则将第 1 步回执精简为 `已打开「…」`，被弹窗或系统拦住时保留上游未确认提示；补充单元与端到端测试。
- **`8c3ae9877`** — 为 `open` 接入 `then` / `wait_for` / `query`，为 `screen` / `tap` 接入 `wait_for`（5 秒智能轮询）；`then` 每步轮询提升至 2.4 秒；中途停止或超时原样返回未过滤当前屏并附带防重跑提示。
- **`13e387f02`** — 新增 `PhoneFastActions.kt`，为 `screen` / `tap` 增加设备侧 `query` 筛选与 `tap(then)` 多步连点（含 `#N/#-1` 消歧与逐条执行回执）。
- **`fd9b8ae57`** — 修复用量面板十亿级 token 显示（`B` 单位格式化 + `FittedBox` 防重叠）。
- **`4836e5325`** — 将 `Android fork APK` 工作流切换为手动 `workflow_dispatch` 与 `apk-*` tag 触发，并修正 hosted runner `sdkmanager` 路径。
- **`62cc3f17f`** — 零冲突合并上游 **`v1.4.1`**（`3b9fbbbb5`，含 `tokens/sec`、远程后台保护、DS Bot 中继、更新检查修复等 35 项上游更新），同步重新生成 l10n。
- **`becb0ac6d` / `a31423696`** — 新增 `android_shell` 可配置限额（命令大小 / 超时 / 输出上限）与锁屏执行开关，并同步在 `PhoneCore.prepare` 中透传校验。
- **`ff19862ac` / `dbf634e55` / `d19cee233`** — 新增实验性原生 Root `chroot` 引擎后端、过期挂载点清理、`uid 0` 桥接放行，以及基于 `toybox find -user 0` 的清理/属主修复加速。

### 2026-11-27
- **`176256d30`** — 支持 Android 宿主多目录工作区挂载。
- **`acc4cad2a`** — 关闭自检闪屏预览并稳定虚拟屏探测时序。
- **`d2c9e3e42`** — 新增托管 `AGENTS.md` 开关，修复自检锁泄漏与收尾清理。
- **`98129f53b`** — 息屏时保持 Android Shell 存活，并修复并行测试包自检。
- **`87d87b92c`** — 新增 Android Shell 4 档审批策略（含定时与重启前自动失效）。
- **`af95fc644` / `bfba88628`** — 支持 Android Shell 冷启动自动重连、修复重连竞态、拆分重连卡片，新增 `android-phone-prompt-correlation.diff` + `LocalPromptReceipts` 本机输入关联，并支持可选 Fork 签名。

### 2026-11-26
- **`4d1597263` / `7dfba1cdb`** — 新增 `android-session-team-mode.diff`（在 DSH `0.2.2-rc.1` 恢复 `0.2.2-rc.3` 含 `team/mode` 事件的历史会话）与 `android-request-preview.diff`（Android 请求图片压至 `1600px / <=1MB`），并配置独立测试包构建。
- **`44a184da8` / `cf456795c` / `fdb7f1b34` / `1d240a75e` / `319f9ccbc` / `23ea5efed`** — 初始引入显式连接的 Android Root Shell 后端与 Fork 独立 APK CI 构建链路。

---

## 合并上游提示

为降低后续同步上游时的合并成本，本 Fork 尽量将核心增量代码收口在独立文件与最小接线点：
- **独立文件（零冲突）**：`FORK_CHANGELOG.md`、`.github/workflows/android-fork-apk.yml`、`RootBackend.kt`、`runtime/patches/android-*.diff` 等。
- **高频交汇接线点（合上游时重点留意）**：`PhoneCore.kt`、`PhoneToolCatalog.kt`、`PhonePlugin.kt`、`usage_sheet.dart`、`runtime/patches/pins.json`、`app/lib/l10n/parts/*.arb`（合并后需重跑 `python3 app/tool/l10n_merge.py`）。
