package io.github.ccch1mneyyy.dsh_app.phone.background

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.FileDescriptor

class PrivilegedProcessCompatTest {
    /** Fake mirroring Android 17's com.android.internal.os.ApplicationSharedMemory contract. */
    class FakeSharedMemory(val mutable: Boolean) {
        var animatorScale: Float = 0f
        var closed: Boolean = false

        fun setCurrentAnimatorScale(scale: Float) {
            animatorScale = scale
        }

        fun getReadOnlyFileDescriptor(): FileDescriptor = FileDescriptor()

        fun close() {
            closed = true
        }

        companion object {
            var sInstance: FakeSharedMemory? = null
            var lastMutable: FakeSharedMemory? = null
            var lastReadOnly: FakeSharedMemory? = null

            fun reset() {
                sInstance = null
                lastMutable = null
                lastReadOnly = null
            }

            @JvmStatic
            fun getInstance(): FakeSharedMemory =
                sInstance ?: throw IllegalStateException("ApplicationSharedMemory not initialized")

            @JvmStatic
            fun create(): FakeSharedMemory = FakeSharedMemory(mutable = true).also { lastMutable = it }

            @JvmStatic
            fun fromFileDescriptor(fd: FileDescriptor, mutable: Boolean): FakeSharedMemory =
                FakeSharedMemory(mutable = mutable).also {
                    it.animatorScale = lastMutable?.animatorScale ?: 0f
                    lastReadOnly = it
                }

            @JvmStatic
            fun setInstance(instance: FakeSharedMemory) {
                if (sInstance != null) throw IllegalStateException("ApplicationSharedMemory already initialized")
                sInstance = instance
            }
        }
    }

    @Test
    fun `returns ABSENT when ApplicationSharedMemory class does not exist on older Android`() {
        val outcome = PrivilegedProcessCompat.ensureApplicationSharedMemory(
            className = "com.android.internal.os.DoesNotExistSharedMemory",
        )
        assertEquals(PrivilegedProcessCompat.SharedMemoryOutcome.ABSENT, outcome)
    }

    @Test
    fun `initializes read-only shared memory with 1_0 animator scale and stays idempotent`() {
        FakeSharedMemory.reset()
        val first = PrivilegedProcessCompat.ensureApplicationSharedMemory(
            classLoader = FakeSharedMemory::class.java.classLoader,
            className = FakeSharedMemory::class.java.name,
        )
        assertEquals(PrivilegedProcessCompat.SharedMemoryOutcome.INITIALIZED_READ_ONLY, first)
        val installed = FakeSharedMemory.getInstance()
        assertFalse(installed.mutable)
        assertEquals(1.0f, installed.animatorScale)
        assertTrue(FakeSharedMemory.lastMutable!!.closed)

        val second = PrivilegedProcessCompat.ensureApplicationSharedMemory(
            classLoader = FakeSharedMemory::class.java.classLoader,
            className = FakeSharedMemory::class.java.name,
        )
        assertEquals(PrivilegedProcessCompat.SharedMemoryOutcome.ALREADY_INITIALIZED, second)
        assertEquals(installed, FakeSharedMemory.getInstance())
    }

    @Test
    fun `formats unexpected failure with exception class, single-line message, and top frame`() {
        val err = IllegalStateException("ApplicationSharedMemory\n\tnot initialized")
        val detail = PrivilegedProcessCompat.formatUnexpectedFailure(err)
        assertTrue(detail.startsWith("IllegalStateException: ApplicationSharedMemory not initialized @ "))
        assertFalse(detail.contains('\n'))
        assertFalse(detail.contains('\t'))
        assertTrue(detail.length <= 160)
    }
}
