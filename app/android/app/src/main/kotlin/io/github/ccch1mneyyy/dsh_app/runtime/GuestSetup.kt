// SPDX-FileCopyrightText: 2026 Fei2411 and the DS Bot contributors
// SPDX-License-Identifier: Apache-2.0
// See THIRD_PARTY_NOTICES.md.
// Modified: the `show_view` description and prompt rule (`ds-bot/src/host/tools.js`, `prompt.js`)
// rewritten as Chinese instructions for a ```dsh-ui fenced block in a phone chat.
package io.github.ccch1mneyyy.dsh_app.runtime

import android.content.Context
import android.net.ConnectivityManager
import android.system.ErrnoException
import android.system.Os
import io.github.ccch1mneyyy.dsh_app.files.GuestFiles
import io.github.ccch1mneyyy.dsh_app.phone.PhoneGuest
import java.io.File
import java.io.IOException
import java.net.Inet4Address
import java.net.InetAddress
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.Path

/** Small files inside the rootfs that must reflect the device before each start. */
object GuestSetup {
    private val FALLBACK_DNS = listOf("223.5.5.5", "119.29.29.29", "8.8.8.8")

    private const val AGENTS_MARKER = "<!-- dsh-app:managed"
    private const val MAX_LINKS = 40

    // l10n:keep agent prompt
    private val AGENTS_MD = """
        |<!-- dsh-app:managed — 删除这一行后，DSH App 不再覆盖本文件 -->
        |# 运行环境（DSH 手机版）
        |
        |- Android 上的 Ubuntu 24.04。{LAUNCH}
        |- 最新运行时上下文的 `Current working directory` 字段记录当前工作目录。客体内的用户目录是 `/root`，DSH 数据目录是 `/root/.dsh`。
        |- 预装 bash、git、node、npm、pnpm、python3 和 pip。npm 和 pnpm 的预设镜像是 `registry.npmmirror.com`。apt 从软件源下载软件包需要联网。
        |- 没有可用的 bubblewrap 或 Landlock 后端时，`workspace-write` 命令沙箱不可用。
        |- {STORAGE_LINE}
        |
        |## 界面与技能
        |
        |- 本应用的聊天界面由 Flutter 渲染，不是 Harness Web Client。`dsh-go-ui` 介绍界面配置文件 `${'$'}DSH_HOME/dsh-go/ui.json`。
        |- `dsh-go-plugin` 介绍原生插件。原生插件的开发目录是 `${'$'}DSH_HOME/dsh-go/plugins/`，安装方式与 Harness Web 的 Cordis bundle 不同。
        |""".trimMargin()

    private val AGENTS_MD_EN = """
        |<!-- dsh-app:managed — DSH App stops updating this file if this line is removed -->
        |# Runtime environment (DSH mobile app)
        |
        |- Ubuntu 24.04 on Android. {LAUNCH}
        |- The latest runtime context reports the current working directory in `Current working directory`. The guest home is `/root` and the guest DSH data directory is `/root/.dsh`.
        |- Preinstalled tools include bash, git, node, npm, pnpm, python3 and pip. The preset npm and pnpm registry is `registry.npmmirror.com`. Downloading packages from apt repositories requires network access.
        |- The `workspace-write` command sandbox is unavailable without a working bubblewrap or Landlock backend.
        |- {STORAGE_LINE}
        |
        |## Interface and skills
        |
        |- Flutter renders the app's chat interface, not Harness Web Client. `dsh-go-ui` documents the interface configuration file `${'$'}DSH_HOME/dsh-go/ui.json`.
        |- `dsh-go-plugin` covers native plugins. The development directory is `${'$'}DSH_HOME/dsh-go/plugins/`. Installation differs from that of Cordis bundles for Harness Web.
        |""".trimMargin()

    /**
     * Appended while 「可视化回复」 is on (default): only what every reply needs to write a
     * ```dsh-ui card. The rest (live cards, every chart kind, ```dsh-app) is the
     * dsh-go-visual skill (app/assets/skills/dsh-go-visual/), which the last line points
     * to. EngineChannel.swift and RuntimeController.ets carry the same Chinese text
     * (app/test/chat/dsh_ui/dsh_ui_skill_examples_test.dart compares them).
     */
    // l10n:keep agent prompt
    private val DSH_UI_SECTION = ("""
        |
        |## 可视化回复（dsh-ui）
        |
        |- 这个 App 能把 ```dsh-ui 围栏里的 JSON 画成原生卡片。只在比文字更清楚时用：比较数值、看趋势或占比、几个关键数字、方案对比、步骤进度、要用户点选；闲聊、单个数字、普通列表都不用。
        |- 写法：第一行单独写 ```dsh-ui，下一行起是 JSON，最后一行单独写 ```。直接写在正文里的 JSON 画不出来。
        |- 先用一两句话给结论，再放卡片；一条回复最多两张，同一份数据不要文字、表格、图表各写一遍。
        |- 围栏里只放一个 JSON 对象，不写注释和尾逗号，不超过 4 KB（交互卡 8 KB）。数据必须真实，估算或示例在 caption 里说明。
        |- 根节点用 stack，先写 type、title（交互卡还有 v、data、calc），最后写 children：卡片边写边出。
        |- 常用组件：stack / row {children}；text {text}；metric {label, value, tone?: good|warn|bad, caption?}；chart {kind: bar|hbar|line|area|donut, categories, series: [{name?, values}], unit?, caption?}（values 与 categories 等长）；compare {items: [{title, badge?, rows: [[名称, 值]]}]}（2–4 项）；steps {items: [{label, status: done|current|todo|failed}]}；callout {text, tone?: info|good|warn|bad}；options {id, options: [{label, description?}], multi?, freetext?}（≤8 项）；confirm {id, confirmLabel?, cancelLabel?}。
""" +
        // l10n:keep agent prompt
        """        |- 例：
        |```dsh-ui
        |{"type":"stack","title":"近 4 个月支出","children":[{"type":"metric","label":"月均","value":"¥4,180"},{"type":"chart","kind":"bar","categories":["5月","6月","7月","8月"],"series":[{"values":[3800,4100,4520,4300]}],"unit":"元"}]}
        |```
        |- 含 options 或 confirm 的卡片放在回复最后，然后结束这一轮；用户的选择会以 "[dsh-ui reply]" 开头的消息发回来。只问一个简单问题时用 ask_user_question。不要用卡片收集密码、密钥或验证码。
        |- 要写交互卡（"v":2，滑块、输入、公式）、题目或表单、函数图 plot、计时器 / 倒计时 / 清单、bar/hbar/line/area/donut 以外的图表，或 ```dsh-app 单文件 HTML 小应用（游戏、动画模拟这类 dsh-ui 做不到的）时，先加载 `dsh-go-visual` 技能，照它写。
        |""").trimMargin()

    private val DSH_UI_SECTION_EN = """
        |
        |## Visual replies (dsh-ui)
        |
        |- This App draws the JSON in a ```dsh-ui fence as a native card. Use one only when it is clearer than text: comparing values, trends or shares, a few key numbers, comparing options, steps and progress, or when the user needs to pick; not for casual conversation, a single number or an ordinary list.
        |- Format: put ```dsh-ui alone on the first line, the JSON from the next line, and ``` alone on the last line. JSON written straight into the reply does not render.
        |- Give the conclusion in one or two sentences first, then the card; at most two cards per reply, and do not repeat the same data in prose, a table and a chart.
        |- Put exactly one JSON object in the fence, with no comments or trailing commas, within 4 KB (8 KB for a live card). The data must be real; say in caption what is estimated or an example.
        |- Use a stack as the root and write type and title first (and v, data, calc for a live card), children last: the card appears as you write it.
        |- Common components: stack / row {children}; text {text}; metric {label, value, tone?: good|warn|bad, caption?}; chart {kind: bar|hbar|line|area|donut, categories, series: [{name?, values}], unit?, caption?} (values as long as categories); compare {items: [{title, badge?, rows: [[name, value]]}]} (2–4 items); steps {items: [{label, status: done|current|todo|failed}]}; callout {text, tone?: info|good|warn|bad}; options {id, options: [{label, description?}], multi?, freetext?} (at most 8); confirm {id, confirmLabel?, cancelLabel?}.
        |- Example:
        |```dsh-ui
        |{"type":"stack","title":"Spending over the last 4 months","children":[{"type":"metric","label":"Monthly average","value":"¥4,180"},{"type":"chart","kind":"bar","categories":["May","June","July","August"],"series":[{"values":[3800,4100,4520,4300]}],"unit":"yuan"}]}
        |```
        |- Put a card with options or confirm at the end of the reply, then end this turn; the user's choice comes back as a message starting with "[dsh-ui reply]". Use ask_user_question for a single simple question. Never use a card to collect passwords, secret keys or verification codes.
        |- Before writing a live card ("v":2: sliders, inputs, formulas), a quiz or form, a plot, a timer / countdown / checklist, a chart kind other than bar/hbar/line/area/donut, or a ```dsh-app single-file HTML mini app (games, animated simulations and other things dsh-ui cannot do), load the `dsh-go-visual` skill and follow it.
        |""".trimMargin()

    // l10n:keep agent prompt
    private val DIAGNOSTICS_SECTION = """
        |
        |## 本机诊断
        |
        |- 自动快照路径：`{PATH}`。同目录的 `diagnostics-manual.md` 保存用户最近一次手动发布的报告，可能包含用户同意采集的输入法证据。后续自动快照不会覆盖它，清除 App 内存证据不会撤回已发布文件。
        |- `mcp__phone__diagnostics` 可用时支持刷新和分段读取自动报告（summary、evidence、appErrors、voice、engine、failure），不依赖手机操控开关，不采集系统输入法证据，也不外发报告。
        |- `dsh-go-support` 介绍本机诊断。日志数量和大小有限，脱敏后的报告仍可能包含凭据、路径和设备信息。
        |""".trimMargin()

    private val DIAGNOSTICS_SECTION_EN = """
        |
        |## Local diagnostics
        |
        |- Automatic snapshot: `{PATH}`. The adjacent `diagnostics-manual.md` holds the most recent report published manually by the user, which may include input-method evidence collected with consent. Automatic snapshots do not overwrite it. Clearing in-memory evidence does not retract published files.
        |- When available, `mcp__phone__diagnostics` can refresh the automatic report and read it by section (summary, evidence, appErrors, voice, engine, failure). It works independently of the phone control switch and neither collects system input-method evidence nor sends reports externally.
        |- `dsh-go-support` covers local diagnostics. Log count and size are limited. Redacted reports may still contain credentials, paths and device information.
        |""".trimMargin()

    /** Where the engine's agent finds that snapshot, inside the guest. */
    private const val DIAGNOSTICS_FILE = "root/.dsh/dsh-app/diagnostics.md"

    /** Atomically replaces one fixed report and returns its actual host file. */
    fun writeDiagnostics(rootfs: File, markdown: String, safe: Boolean = false, manual: Boolean = false): File {
        val path = if (safe) "${SafeMode.HOME.removePrefix("/")}/dsh-app/diagnostics.md" else DIAGNOSTICS_FILE
        val main = File(rootfs, path)
        val dir = main.parentFile ?: throw IOException("no diagnostics directory")
        if (!dir.isDirectory && !dir.mkdirs()) throw IOException("cannot create ${dir.path}")
        val file = if (manual) File(dir, "diagnostics-manual.md") else main
        val temp = File(dir, ".${file.name}.dsh-tmp")
        try {
            temp.writeText(markdown)
            if (!temp.renameTo(file)) throw IOException("cannot replace ${file.path}")
        } finally {
            temp.delete()
        }
        return file
    }

    /** Global DSH instructions ($DSH_HOME/AGENTS.md); left alone once the user removes the marker. */
    fun writeAgentsMd(
        rootfs: File,
        phoneStorage: Boolean,
        phoneControl: Boolean = false,
        visualReplies: Boolean = true,
        directEngine: Boolean = false,
        nativeLocale: String = "zh-CN",
        managedAgentsMd: Boolean = true,
        hostMounts: List<HostMounts.Entry> = emptyList(),
        chrootEngine: Boolean = false,
    ) {
        try {
            val file = File(rootfs, "root/.dsh/AGENTS.md")
            val source = file.takeIf { it.isFile } ?: GuestFiles.resolve(
                rootfs, "/root/.dsh/AGENTS.md", phoneRoot = PhoneStorage.GUEST_PATH,
            )
            val existing = source?.readText()
            if (!managedAgentsMd) {
                if (existing?.startsWith(AGENTS_MARKER) == true) {
                    Files.deleteIfExists(file.toPath())
                }
                return
            }
            if (Files.exists(file.toPath(), LinkOption.NOFOLLOW_LINKS) &&
                existing?.startsWith(AGENTS_MARKER) != true) return
            val english = nativeLocale == "en"
            // PRoot and tawcroot share the same guest paths and launch flags here.
            val launch = when {
                chrootEngine -> if (english) "Native Root chroot." else "原生 Root chroot。" // l10n:keep agent prompt
                directEngine -> if (english) {
                    "The engine starts directly; bash, git, python and apt run through PRoot. " +
                        "File tools, session directories, @ references, AGENTS and skills use full paths also visible in the shell. " +
                        "File tools also accept legacy `/root` paths. Shell output is not rewritten."
                } else {
                    // l10n:keep agent prompt
                    "引擎直接启动，bash、git、python 和 apt 经 PRoot 运行。文件工具、会话目录、@ 引用、AGENTS 和技能使用的完整绝对路径在 shell 中也同名可见。文件工具也兼容旧的 `/root` 路径。shell 输出不改写。"
                }
                else -> if (english) "Rootless guest (PRoot or tawcroot)." else "免 Root 环境（PRoot 或 tawcroot）。" // l10n:keep agent prompt
            }
            val storage = if (phoneStorage) {
                if (english) {
                    "Shared phone storage is mounted at `/sdcard` (shortcut: `/root/手机存储`). " + // l10n:keep guest path
                        "Camera files: `/sdcard/DCIM`. Downloads: `/sdcard/Download`. The app saves downloads in `/sdcard/Download/DSH-Go/`."
                } else {
                    // l10n:keep agent prompt
                    "手机共享存储挂载在 `/sdcard`（快捷方式：`/root/手机存储`）。相机目录：`/sdcard/DCIM`。下载目录：`/sdcard/Download`。App 的下载保存目录是 `/sdcard/Download/DSH-Go/`。"
                }
            } else {
                if (english) "The phone's shared storage root is not mounted." else "未挂载手机共享存储根目录。" // l10n:keep agent prompt
            }
            val mountsNote = if (hostMounts.isEmpty()) "" else {
                val list = hostMounts.joinToString(", ") { "`${it.guestPath}` → `${it.hostPath}`" }
                if (english) "\n- Host mounts (guest → Android): $list."
                else "\n- 宿主机目录挂载（客体 → Android）：$list。" // l10n:keep agent prompt
            }
            val environment = (if (english) AGENTS_MD_EN else AGENTS_MD)
                .replace("{LAUNCH}", launch)
                .replace("{STORAGE_LINE}", storage + mountsNote)
            val text = environment + (if (visualReplies) {
                if (english) DSH_UI_SECTION_EN else DSH_UI_SECTION
            } else "") + (if (phoneControl) {
                if (english) PhoneGuest.AGENTS_SECTION_EN else PhoneGuest.AGENTS_SECTION
            } else "") + (if (english) DIAGNOSTICS_SECTION_EN else DIAGNOSTICS_SECTION).replace(
                "{PATH}",
                if (directEngine) "${rootfs.canonicalPath}/root/.dsh/dsh-app/diagnostics.md"
                else "\$DSH_HOME/dsh-app/diagnostics.md",
            )
            file.parentFile?.mkdirs()
            // Read shared contents, but publish changes at their guest name.
            if (existing != text) SafeMode.writeAtomic(agentsWriteTarget(rootfs, file), text)
        } catch (_: Exception) {
        }
    }

    private fun agentsWriteTarget(rootfs: File, file: File): File {
        val pool = File(rootfs, "root/.l2s")
        if (!Files.isDirectory(pool.toPath(), LinkOption.NOFOLLOW_LINKS)) return file.canonicalFile
        val directory = pool.canonicalFile.toPath()
        fun entry(path: Path): Path =
            path.parent?.toFile()?.canonicalFile?.toPath()?.resolve(path.fileName) ?: path
        fun target(path: Path, value: Path): Path = entry(path.resolveSibling(value))
        fun completePool(first: Path): Boolean {
            var current = first
            repeat(MAX_LINKS) {
                if (current.parent != directory) return false
                if (Files.isRegularFile(current, LinkOption.NOFOLLOW_LINKS)) return true
                if (!Files.isSymbolicLink(current)) return false
                current = target(current, Files.readSymbolicLink(current))
            }
            return false
        }
        var current = entry(file.toPath().toAbsolutePath())
        repeat(MAX_LINKS) {
            if (current.startsWith(directory)) throw IOException("Cannot replace a shared PRoot object")
            if (!Files.isSymbolicLink(current)) return file.canonicalFile
            val value = Files.readSymbolicLink(current)
            if (value.toString().startsWith(TawcrootLinks.PREFIX)) return file.canonicalFile
            val next = target(current, value)
            if (next.parent == directory) {
                if (!completePool(next)) throw IOException("Incomplete PRoot instructions link")
                return current.toFile()
            }
            current = next
        }
        throw IOException("Too many instructions links")
    }

    /** glibc in the guest reads /etc/resolv.conf; Android has none, so mirror the active network's DNS. */
    fun writeResolvConf(context: Context, rootfs: File): DnsConfigReport =
        writeResolvConfFromNetwork(rootfs, {
            val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            cm.getLinkProperties(cm.activeNetwork)?.dnsServers.orEmpty()
        }, Os::rename)

    internal fun writeResolvConfFromNetwork(
        rootfs: File,
        readNetwork: () -> List<InetAddress>,
        replace: (String, String) -> Unit,
    ): DnsConfigReport {
        var networkRead = DnsNetworkRead.READ
        val addresses = try {
            readNetwork().also { if (it.isEmpty()) networkRead = DnsNetworkRead.EMPTY }
        } catch (_: Exception) {
            networkRead = DnsNetworkRead.FAILED
            emptyList()
        }
        return writeResolvConf(rootfs, pickDns(addresses), replace).copy(networkRead = networkRead)
    }

    /** Up to two of the network's servers, IPv4 first, then the public fallbacks: three in all. */
    fun pickDns(addrs: List<InetAddress>): List<String> {
        val network = addrs.filterNot { it.isLinkLocalAddress }
            .sortedBy { if (it is Inet4Address) 0 else 1 }
            .mapNotNull { it.hostAddress?.substringBefore('%') }.distinct().take(2)
        return (network + FALLBACK_DNS).distinct().take(3)
    }

    fun writeResolvConf(rootfs: File, servers: List<String>): DnsConfigReport =
        writeResolvConf(rootfs, servers, Os::rename)

    internal fun writeResolvConf(
        rootfs: File,
        servers: List<String>,
        replace: (String, String) -> Unit,
    ): DnsConfigReport {
        val requested = servers.take(3).toList()
        val text = buildString {
            appendLine("# written by dsh-app from the device's active network")
            servers.forEach { appendLine("nameserver $it") }
            appendLine("options ${DnsConfigReport.OPTIONS}")
        }
        var stage = DnsConfigStage.PREPARE
        try {
            val etc = File(rootfs, "etc")
            if (!etc.isDirectory && !etc.mkdirs() && !etc.isDirectory) throw IOException("Cannot prepare resolver directory")
            val target = File(etc, "resolv.conf")
            stage = DnsConfigStage.READ
            if (target.isFile && target.readText() == text) return DnsConfigReport(DnsConfigOutcome.UNCHANGED, requested)
            // Swapped in whole while DSH runs; also replaces a symlink (e.g. to systemd-resolved) with a plain file.
            val temp = File(etc, ".resolv.conf.dsh-tmp")
            stage = DnsConfigStage.WRITE
            temp.writeText(text)
            stage = DnsConfigStage.REPLACE
            replace(temp.path, target.path)
            return DnsConfigReport(DnsConfigOutcome.WRITTEN, requested)
        } catch (e: Exception) {
            val error = when (e) {
                is ErrnoException -> DnsConfigError.NATIVE
                is SecurityException -> DnsConfigError.SECURITY
                is IOException -> DnsConfigError.IO
                else -> DnsConfigError.OTHER
            }
            return DnsConfigReport(DnsConfigOutcome.FAILED, requested, stage, error, (e as? ErrnoException)?.errno)
        }
    }
}
