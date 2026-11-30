package com.mihomo.manager.mihomo_manager

object NativeProcess {
    init {
        System.loadLibrary("mihomo_launcher")
    }

    @JvmStatic
    external fun start(corePath: String, workDir: String, configPath: String, tunFd: Int): LongArray?

    @JvmStatic
    external fun stop(pid: Int): Boolean

    @JvmStatic
    external fun waitFor(pid: Int): Int
}
