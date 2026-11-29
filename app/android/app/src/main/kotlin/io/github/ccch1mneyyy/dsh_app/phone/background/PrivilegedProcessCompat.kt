package io.github.ccch1mneyyy.dsh_app.phone.background

import java.io.FileDescriptor
import java.lang.reflect.InvocationTargetException

/**
 * Process-level framework shims for standalone privileged helper processes
 * (`app_process` via Root / self-ADB, and Shizuku / Sui UserService).
 *
 * Unlike Zygote-forked app processes, standalone helpers boot through
 * `ActivityThread.systemMain()` without `handleBindApplication()`, leaving Android 16/17's
 * `ApplicationSharedMemory.sInstance` uninitialized. On Android 17+,
 * `WindowManagerGlobal.getWindowManagerService()` reads
 * `ApplicationSharedMemory.getInstance().getCurrentAnimatorScale()` unconditionally and throws
 * `IllegalStateException("ApplicationSharedMemory not initialized")`.
 */
internal object PrivilegedProcessCompat {
    private const val SHARED_MEMORY_CLASS = "com.android.internal.os.ApplicationSharedMemory"

    enum class SharedMemoryOutcome {
        ABSENT,
        ALREADY_INITIALIZED,
        INITIALIZED_READ_ONLY,
        INITIALIZED_MUTABLE,
        FAILED,
    }

    /**
     * Ensures `ApplicationSharedMemory.sInstance` is initialized in standalone helper processes.
     * Safe no-op on Android <= 14 (class absent) and whenever an instance is already installed.
     * Installs a read-only mapping when possible so `PropertyInvalidatedCache.NonceStore` sees
     * an immutable client block with all `NONCE_UNSET (0)` entries (bypassing stale caches).
     */
    @Synchronized
    fun ensureApplicationSharedMemory(
        classLoader: ClassLoader? = PrivilegedProcessCompat::class.java.classLoader,
        className: String = SHARED_MEMORY_CLASS,
    ): SharedMemoryOutcome {
        val cls = try {
            Class.forName(className, false, classLoader)
        } catch (_: ClassNotFoundException) {
            return SharedMemoryOutcome.ABSENT
        } catch (_: LinkageError) {
            return SharedMemoryOutcome.ABSENT
        }
        return runCatching {
            val existing = runCatching { cls.getMethod("getInstance").invoke(null) }.getOrNull()
            if (existing != null) return SharedMemoryOutcome.ALREADY_INITIALIZED
            val mutable = cls.getMethod("create").invoke(null) ?: return SharedMemoryOutcome.FAILED
            runCatching {
                cls.getMethod("setCurrentAnimatorScale", Float::class.javaPrimitiveType).invoke(mutable, 1.0f)
            }
            var readOnly: Any? = null
            runCatching {
                val roFd = cls.getMethod("getReadOnlyFileDescriptor").invoke(mutable) as? FileDescriptor
                if (roFd != null) {
                    readOnly = cls.getMethod(
                        "fromFileDescriptor",
                        FileDescriptor::class.java,
                        Boolean::class.javaPrimitiveType,
                    ).invoke(null, roFd, false)
                    if (readOnly != null) {
                        runCatching { cls.getMethod("close").invoke(mutable) }
                    }
                }
            }
            val target = readOnly ?: mutable
            try {
                cls.getMethod("setInstance", cls).invoke(null, target)
            } catch (e: InvocationTargetException) {
                runCatching { cls.getMethod("close").invoke(target) }
                if (runCatching { cls.getMethod("getInstance").invoke(null) }.getOrNull() != null) {
                    return SharedMemoryOutcome.ALREADY_INITIALIZED
                }
                throw e
            }
            if (readOnly != null) SharedMemoryOutcome.INITIALIZED_READ_ONLY else SharedMemoryOutcome.INITIALIZED_MUTABLE
        }.getOrDefault(SharedMemoryOutcome.FAILED)
    }

    /** Compact single-line diagnostic for unexpected helper exceptions (framework class + message + top site). */
    fun formatUnexpectedFailure(error: Throwable, maxLen: Int = 160): String {
        val name = error.javaClass.simpleName.ifEmpty { error.javaClass.name }
        val msg = error.message
            ?.replace(Regex("[\\r\\n\\t]+"), " ")
            ?.trim()
            ?.takeIf { it.isNotEmpty() }
        val site = error.stackTrace.firstOrNull()?.let { frame ->
            val shortCls = frame.className.substringAfterLast('.')
            val line = if (frame.lineNumber > 0) ":${frame.lineNumber}" else ""
            "$shortCls.${frame.methodName}$line"
        }
        val combined = buildString {
            append(name)
            if (msg != null) append(": ").append(msg)
            if (site != null) append(" @ ").append(site)
        }
        return if (combined.length <= maxLen) combined else combined.take(maxLen - 1) + "…"
    }
}
