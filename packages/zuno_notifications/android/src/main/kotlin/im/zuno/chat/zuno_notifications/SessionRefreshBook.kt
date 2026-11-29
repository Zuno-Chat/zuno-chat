package im.zuno.chat.zuno_notifications

class SessionRefreshBook {
    private class Turn(val request: Long, val engine: Long)

    private var holder: Turn? = null
    private val waiters = ArrayDeque<Turn>()

    fun acquire(request: Long, engine: Long): Long? {
        val turn = Turn(request, engine)
        if (holder != null) {
            waiters.addLast(turn)
            return null
        }
        holder = turn
        return request
    }

    fun release(request: Long): Long? {
        if (holder?.request != request) return null
        return next()
    }

    fun detached(engine: Long): Long? {
        waiters.removeAll { it.engine == engine }
        if (holder?.engine != engine) return null
        return next()
    }

    private fun next(): Long? {
        holder = waiters.removeFirstOrNull()
        return holder?.request
    }
}
