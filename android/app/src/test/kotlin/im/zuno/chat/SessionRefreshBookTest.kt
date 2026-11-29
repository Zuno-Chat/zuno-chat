package im.zuno.chat

import im.zuno.chat.zuno_notifications.SessionRefreshBook
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class SessionRefreshBookTest {
    private val book = SessionRefreshBook()

    private val app = 1L
    private val push = 2L

    @Test
    fun `a free lock is granted at once`() {
        assertEquals(1L, book.acquire(request = 1, engine = push))
    }

    @Test
    fun `a held lock is granted to the next asker only once it is released`() {
        book.acquire(request = 1, engine = push)

        assertNull(book.acquire(request = 2, engine = app))

        assertEquals(2L, book.release(1))
    }

    @Test
    fun `the same engine waits its turn too`() {
        book.acquire(request = 1, engine = app)

        assertNull(book.acquire(request = 2, engine = app))
    }

    @Test
    fun `askers are granted in the order they asked`() {
        book.acquire(request = 1, engine = push)
        book.acquire(request = 2, engine = app)
        book.acquire(request = 3, engine = push)

        assertEquals(2L, book.release(1))
        assertEquals(3L, book.release(2))
    }

    @Test
    fun `a stale release changes nothing`() {
        book.acquire(request = 1, engine = push)
        book.release(1)
        book.acquire(request = 2, engine = app)
        book.acquire(request = 3, engine = push)

        assertNull(book.release(1))
        assertEquals(3L, book.release(2))
    }

    @Test
    fun `an engine that goes away gives the lock to the next asker`() {
        book.acquire(request = 1, engine = push)
        book.acquire(request = 2, engine = app)

        assertEquals(2L, book.detached(push))
    }

    @Test
    fun `an engine that goes away is never granted what it waited for`() {
        book.acquire(request = 1, engine = app)
        book.acquire(request = 2, engine = push)

        assertNull(book.detached(push))
        assertNull(book.release(1))
        assertEquals(3L, book.acquire(request = 3, engine = app))
    }
}
