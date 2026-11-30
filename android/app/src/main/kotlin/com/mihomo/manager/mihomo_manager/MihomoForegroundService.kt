package com.mihomo.manager.mihomo_manager

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.VpnService
import android.os.Build
import android.os.IBinder
import android.os.ParcelFileDescriptor
import android.util.Log
import java.io.FileInputStream
import java.io.IOException
import java.io.File
import java.text.SimpleDateFormat
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.atomic.AtomicInteger

class MihomoForegroundService : VpnService() {
    companion object {
        const val ACTION_STOP = "com.mihomo.manager.STOP"
        const val EXTRA_PROFILE_ID = "profileId"
        const val EXTRA_CONFIG_PATH = "configPath"
        const val EXTRA_WORK_DIR = "workDir"
        const val EXTRA_TUN_ENABLED = "tunEnabled"

        private const val PREFS = "mihomo_manager_runtime"
        private const val CHANNEL_ID = "mihomo_runtime"
        private const val NOTIFICATION_ID = 1701
        private const val KEY_PID = "pid"
        private const val KEY_PROFILE_ID = "profileId"
        private const val KEY_CORE_PATH = "corePath"
        private const val KEY_CONFIG_PATH = "configPath"
        private const val KEY_WORK_DIR = "workDir"
        private const val KEY_STARTED_AT = "startedAt"
        private const val KEY_TUN_ENABLED = "tunEnabled"
        private const val KEY_LAST_PROFILE_ID = "lastProfileId"
        private const val KEY_LAST_CONFIG_PATH = "lastConfigPath"
        private const val KEY_LAST_WORK_DIR = "lastWorkDir"
        private const val KEY_LAST_TUN_ENABLED = "lastTunEnabled"
        private const val TUN_MTU = 9000
        private const val TUN_SUBNET_PREFIX = 30
        private const val TUN_GATEWAY = "172.19.0.1"
        private const val TUN_DNS = "172.19.0.2"
        private const val TUN_GATEWAY6 = "fdfe:dcba:9876::1"
        private const val TUN_DNS6 = "fdfe:dcba:9876::2"
        private const val TUN_SUBNET6_PREFIX = 126
        private const val TUN_FD = 251
        private const val CORE_LOG_TAG = "MihomoCore"

        fun stoppedState(): Map<String, Any?> = mapOf(
            "type" to "state",
            "status" to "stopped",
        )

        fun currentState(context: Context): Map<String, Any?> {
            val preferences = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val pid = preferences.getInt(KEY_PID, 0)
            val corePath = preferences.getString(KEY_CORE_PATH, null)
            if (pid <= 0 || corePath.isNullOrBlank() || !isPidAlive(pid)) {
                return stoppedState()
            }
            return state(
                status = "running",
                pid = pid,
                profileId = preferences.getString(KEY_PROFILE_ID, null),
                corePath = corePath,
                configPath = preferences.getString(KEY_CONFIG_PATH, null),
                workDir = preferences.getString(KEY_WORK_DIR, null),
                startedAt = preferences.getString(KEY_STARTED_AT, null),
            )
        }

        private fun isPidAlive(pid: Int): Boolean {
            val commandFile = File("/proc/$pid/cmdline")
            if (!commandFile.exists()) return false
            return try {
                val command = commandFile.readBytes().toString(Charsets.UTF_8).replace('\u0000', ' ')
                command.contains("libmihomo.so")
            } catch (_: Exception) {
                false
            }
        }

        private fun state(
            status: String,
            pid: Int? = null,
            profileId: String? = null,
            corePath: String? = null,
            configPath: String? = null,
            workDir: String? = null,
            startedAt: String? = null,
            message: String? = null,
        ): Map<String, Any?> = mapOf(
            "type" to "state",
            "status" to status,
            "pid" to pid,
            "profileId" to profileId,
            "corePath" to corePath,
            "configPath" to configPath,
            "workDir" to workDir,
            "startedAt" to startedAt,
            "message" to message,
        )
    }

    private val lock = Any()
    private var coreProcess: Process? = null
    private var nativePid = 0
    private var nativeStdout: ParcelFileDescriptor? = null
    private var nativeStderr: ParcelFileDescriptor? = null
    private var tunnelConfig: File? = null
    private var corePid = AtomicInteger(0)

    override fun onCreate() {
        super.onCreate()
        createNotificationChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopCore()
            return START_NOT_STICKY
        }
        try {
            startForegroundCompat()
        } catch (error: Throwable) {
            clearState()
            emitState("failed", message = "无法启动 Android 前台服务：${error.message ?: error::class.java.simpleName}")
            stopSelf(startId)
            return START_NOT_STICKY
        }
        val profileId = intent?.getStringExtra(EXTRA_PROFILE_ID)
        val configPath = intent?.getStringExtra(EXTRA_CONFIG_PATH)
        val workDir = intent?.getStringExtra(EXTRA_WORK_DIR)
        val preferences = getSharedPreferences(PREFS, MODE_PRIVATE)
        val restoredProfileId = profileId
            ?: preferences.getString(KEY_PROFILE_ID, null)
            ?: preferences.getString(KEY_LAST_PROFILE_ID, null)
        val restoredConfigPath = configPath
            ?: preferences.getString(KEY_CONFIG_PATH, null)
            ?: preferences.getString(KEY_LAST_CONFIG_PATH, null)
        val restoredWorkDir = workDir
            ?: preferences.getString(KEY_WORK_DIR, null)
            ?: preferences.getString(KEY_LAST_WORK_DIR, null)
        val tunEnabled = intent?.getBooleanExtra(
            EXTRA_TUN_ENABLED,
            preferences.getBoolean(
                KEY_TUN_ENABLED,
                preferences.getBoolean(KEY_LAST_TUN_ENABLED, false),
            ),
        ) ?: preferences.getBoolean(
            KEY_TUN_ENABLED,
            preferences.getBoolean(KEY_LAST_TUN_ENABLED, false),
        )
        if (restoredProfileId.isNullOrBlank() || restoredConfigPath.isNullOrBlank() ||
            restoredWorkDir.isNullOrBlank()) {
            emitState("failed", message = "Android 核心启动参数不完整")
            stopSelf(startId)
            return START_NOT_STICKY
        }
        startCore(restoredProfileId, restoredConfigPath, restoredWorkDir, tunEnabled)
        return START_STICKY
    }

    private fun startCore(
        profileId: String,
        configPath: String,
        workDir: String,
        tunEnabled: Boolean,
    ) {
        synchronized(lock) {
            if (coreProcess?.isAlive == true || (nativePid > 0 && isPidAlive(nativePid))) {
                emitState("running")
                return
            }
            val persisted = currentState(this)
            if (persisted["status"] == "running") {
                emitState("running")
                return
            }
            val executable = try {
                bundledExecutable()
            } catch (error: IOException) {
                emitState("failed", message = error.message ?: "核心文件无法执行")
                return
            }
            if (!executable.canExecute()) {
                emitState("failed", message = "APK 内置核心没有执行权限：${executable.absolutePath}")
                return
            }
            val startedAt = isoNow()
            saveState(profileId, executable.absolutePath, configPath, workDir, startedAt, 0, tunEnabled)
            emitState("starting", message = "正在启动 Android 前台服务")
            try {
                val startedPid = if (tunEnabled) {
                    startTunCore(executable, configPath, workDir)
                } else {
                    startPlainCore(executable, configPath, workDir)
                }
                corePid.set(startedPid)
                saveState(profileId, executable.absolutePath, configPath, workDir, startedAt, corePid.get(), tunEnabled)
                emitState("running")
                if (tunEnabled) watchNativeProcess(startedPid)
                else watchPlainProcess(startedPid)
            } catch (error: Throwable) {
                clearState()
                closeTunnel()
                emitState("failed", message = error.message ?: "无法启动 Mihomo")
                stopForegroundCompat()
            }
        }
    }

    private fun bundledExecutable(): File {
        val bundled = File(applicationInfo.nativeLibraryDir, "libmihomo.so")
        if (!bundled.isFile) {
            throw IOException("当前 APK 未包含 Android Mihomo 核心：${bundled.absolutePath}")
        }
        return bundled
    }

    private fun startPlainCore(executable: File, configPath: String, workDir: String): Int {
        val process = ProcessBuilder(
            executable.absolutePath,
            "-d",
            workDir,
            "-f",
            configPath,
        )
            .directory(File(workDir))
            .redirectErrorStream(false)
            .start()
        coreProcess = process
        val pid = processPid(process, executable.name)
        if (pid <= 0) {
            process.destroyForcibly()
            throw IOException("无法获取 Mihomo 进程 ID")
        }
        readLogs(process)
        return pid
    }

    private fun startTunCore(executable: File, configPath: String, workDir: String): Int {
        val ipv6Enabled = topLevelIpv6Enabled(configPath)
        val vpn = Builder()
            .setSession("Mihomo Manager")
            .addAddress(TUN_GATEWAY, TUN_SUBNET_PREFIX)
            .addDnsServer(TUN_DNS)
            .setMtu(TUN_MTU)
            .setBlocking(false)
        if (ipv6Enabled) {
            vpn.addAddress(TUN_GATEWAY6, TUN_SUBNET6_PREFIX)
                .addDnsServer(TUN_DNS6)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            vpn.addRoute("0.0.0.0", 0)
            if (ipv6Enabled) vpn.addRoute("::", 0)
            TunRoutePlanner.addApi33Exclusions(vpn, ipv6Enabled)
        } else {
            TunRoutePlanner.addPreApi33Routes(vpn, ipv6Enabled)
        }
        // Keep the virtual DNS endpoints inside the VPN even though their
        // IPv4/IPv6 ranges are part of the fixed local-network exclusions.
        vpn.addRoute(TUN_DNS, 32)
        if (ipv6Enabled) vpn.addRoute(TUN_DNS6, 128)
        try {
            vpn.addDisallowedApplication(packageName)
        } catch (_: Exception) {
            // The app UID must stay outside its own VPN to avoid a dial loop.
        }
        // Read the physical network DNS before establish() makes the VPN the
        // app-visible active network. The core itself is excluded from this
        // VPN and must use the underlying network for DNS upstreams.
        val systemDnsServers = activeNetworkDnsServers()
        val descriptor = vpn.establish() ?: throw IOException("无法建立 Android VPN 接口")
        val fd = descriptor.detachFd()
        val runtimeConfig = createTunRuntimeConfig(configPath, systemDnsServers)
        val result = NativeProcess.start(executable.absolutePath, workDir, runtimeConfig.absolutePath, fd)
            ?: throw IOException("无法创建带 TUN 文件描述符的 Mihomo 进程")
        if (result.size < 3) throw IOException("Android 核心启动器返回值无效")
        if (result[0] <= 0L) throw IOException("Android 核心进程未能启动")
        nativePid = result[0].toInt()
        nativeStdout = ParcelFileDescriptor.adoptFd(result[1].toInt())
        nativeStderr = ParcelFileDescriptor.adoptFd(result[2].toInt())
        tunnelConfig = runtimeConfig
        readNativeLogs(nativeStdout, false)
        readNativeLogs(nativeStderr, true)
        return nativePid
    }

    private fun readLogs(process: Process) {
        Thread { process.inputStream.bufferedReader().useLines { lines ->
            lines.forEach { emitLog(it, false) }
        } }.start()
        Thread { process.errorStream.bufferedReader().useLines { lines ->
            lines.forEach { emitLog(it, true) }
        } }.start()
    }

    private fun readNativeLogs(descriptor: ParcelFileDescriptor?, error: Boolean) {
        if (descriptor == null) return
        Thread {
            try {
                FileInputStream(descriptor.fileDescriptor).bufferedReader().useLines { lines ->
                    lines.forEach { emitLog(it, error) }
                }
            } catch (_: IOException) {
                // The pipe closes when the native core exits.
            }
        }.start()
    }

    private fun watchPlainProcess(startedPid: Int) {
        val process = coreProcess ?: return
        Thread {
            val exitCode = try { process.waitFor() } catch (_: InterruptedException) { -1 }
            finishProcess(startedPid, exitCode)
        }.start()
    }

    private fun watchNativeProcess(startedPid: Int) {
        Thread {
            val exitCode = NativeProcess.waitFor(startedPid)
            finishProcess(startedPid, exitCode)
        }.start()
    }

    private fun finishProcess(startedPid: Int, exitCode: Int) {
        synchronized(lock) {
            if (corePid.get() != startedPid) return
            coreProcess = null
            nativePid = 0
            corePid.set(0)
            closeNativeLogs()
            closeTunnel()
            tunnelConfig?.delete()
            tunnelConfig = null
            clearState()
            val message = when {
                exitCode == 0 -> null
                exitCode == 127 ->
                    "Mihomo 无法执行（代码 127）。设备 ABI：${Build.SUPPORTED_ABIS.joinToString()}；请查看运行日志中的 exec 错误。"
                else -> "Mihomo 退出，代码 $exitCode"
            }
            emitState(
                if (exitCode == 0) "stopped" else "failed",
                message = message,
            )
            stopForegroundCompat()
            stopSelf()
        }
    }

    private fun createTunRuntimeConfig(
        sourcePath: String,
        systemDnsServers: List<String>,
    ): File {
        val output = File(sourcePath).readLines().toMutableList()
        replaceRuntimeSystemDns(output, systemDnsServers)
        overrideRuntimeScalar(output, "tun", "stack", "gvisor")
        // The Android VpnService owns the TUN interface and its addresses.
        // Keep Mihomo's private TUN model identical so IPv6 DNS hijacking
        // targets the same virtual DNS endpoint exposed to Android.
        overrideRuntimeList(
            output,
            "tun",
            "inet4-address",
            listOf("$TUN_GATEWAY/$TUN_SUBNET_PREFIX"),
        )
        overrideRuntimeList(
            output,
            "tun",
            "inet6-address",
            if (topLevelIpv6Enabled(sourcePath)) {
                listOf("$TUN_GATEWAY6/$TUN_SUBNET6_PREFIX")
            } else {
                emptyList()
            },
        )
        overrideRuntimeScalar(output, "tun", "auto-route", "false")
        overrideRuntimeScalar(output, "tun", "auto-detect-interface", "false")
        overrideRuntimeScalar(output, "tun", "strict-route", "false")
        overrideRuntimeScalar(output, "tun", "file-descriptor", TUN_FD.toString())
        val runtime = File(cacheDir, "mihomo-runtime-tun.yaml")
        runtime.writeText(output.joinToString("\n") + "\n")
        return runtime
    }

    private fun activeNetworkDnsServers(): List<String> {
        val manager = getSystemService(ConnectivityManager::class.java) ?: return emptyList()
        val network = manager.activeNetwork ?: return emptyList()
        val properties = manager.getLinkProperties(network) ?: return emptyList()
        return properties.dnsServers
            // Preserve the interface scope of link-local IPv6 DNS servers,
            // but encode '%' for Mihomo's URL-based nameserver parser.
            // Without this, udp://[fe80::1%wlan0] is rejected as an invalid
            // URL escape; %25 is decoded back to the IPv6 scope marker.
            .mapNotNull { it.hostAddress }
            .map { address -> address.replace("%", "%25") }
            .filter { address ->
                address.isNotBlank() &&
                    address != "127.0.0.1" &&
                    address != "::1" &&
                    !address.startsWith("172.19.0.")
            }
            .distinct()
    }

    private fun replaceRuntimeSystemDns(
        output: MutableList<String>,
        servers: List<String>,
    ) {
        if (servers.isEmpty()) return
        val dnsLine = output.indexOfFirst { line ->
            line.trimEnd() == "dns:" || line.trimEnd().startsWith("dns: ")
        }
        if (dnsLine < 0) return
        val dnsIndent = output[dnsLine].takeWhile { it == ' ' || it == '\t' }.length
        val systemItem = Regex("^(\\s*)-\\s*system\\s*(#.*)?$")
        var index = dnsLine + 1
        while (index < output.size) {
            val line = output[index]
            if (line.isNotBlank()) {
                val indentation = line.takeWhile { it == ' ' || it == '\t' }.length
                if (indentation <= dnsIndent) break
                val match = systemItem.matchEntire(line)
                if (match != null) {
                    val prefix = match.groupValues[1]
                    val replacement = servers.map { server ->
                        "$prefix- ${yamlScalar(server)}"
                    }
                    output.removeAt(index)
                    output.addAll(index, replacement)
                    index += replacement.size
                    continue
                }
            }
            index++
        }
    }

    private fun overrideRuntimeList(
        output: MutableList<String>,
        sectionName: String,
        key: String,
        values: List<String>,
    ) {
        val sectionPattern = Regex("^(\\s*)${Regex.escape(sectionName)}\\s*:\\s*(.*)$")
        var sectionLine = -1
        var sectionIndent = ""
        for (index in output.indices) {
            val line = output[index]
            if (line.trimStart().startsWith("#")) continue
            val match = sectionPattern.matchEntire(line.trimEnd()) ?: continue
            if (match.groupValues[1].isNotEmpty()) continue
            sectionLine = index
            sectionIndent = match.groupValues[1]
            break
        }

        if (sectionLine < 0) {
            output += "$sectionName:"
            output += "  $key:"
            output.addAll(values.map { "    - ${yamlScalar(it)}" })
            return
        }

        var keyLine = -1
        var keyIndent = "  "
        var firstChild = -1
        for (index in (sectionLine + 1) until output.size) {
            val line = output[index]
            if (line.isBlank() || line.trimStart().startsWith("#")) continue
            val indentation = line.takeWhile { it == ' ' || it == '\t' }
            if (indentation.length <= sectionIndent.length) break
            if (firstChild < 0) firstChild = index
            val keyPattern = Regex("^${Regex.escape(indentation)}${Regex.escape(key)}\\s*:")
            if (keyPattern.containsMatchIn(line)) {
                keyLine = index
                keyIndent = indentation
                break
            }
        }

        val newLines = mutableListOf("$keyIndent$key:")
        newLines.addAll(values.map { "$keyIndent  - ${yamlScalar(it)}" })
        if (keyLine >= 0) {
            var end = keyLine + 1
            while (end < output.size) {
                val line = output[end]
                if (line.isNotBlank()) {
                    val indentation = line.takeWhile { it == ' ' || it == '\t' }
                    if (indentation.length <= keyIndent.length) break
                }
                end++
            }
            output.subList(keyLine, end).clear()
            output.addAll(keyLine, newLines)
        } else {
            val insertAt = if (firstChild >= 0) firstChild else sectionLine + 1
            output.addAll(insertAt, newLines)
        }
    }

    private fun yamlScalar(value: String): String {
        return "\"${value.replace("\\", "\\\\").replace("\"", "\\\"")}\""
    }

    private fun topLevelIpv6Enabled(sourcePath: String): Boolean {
        val pattern = Regex("^ipv6\\s*:\\s*true\\s*(?:#.*)?$", RegexOption.IGNORE_CASE)
        return try {
            File(sourcePath).useLines { lines -> lines.any { pattern.matches(it) } }
        } catch (_: Exception) {
            false
        }
    }

    private fun overrideRuntimeScalar(
        output: MutableList<String>,
        sectionName: String,
        key: String,
        value: String,
    ) {
        val sectionPattern = Regex("^(\\s*)${Regex.escape(sectionName)}\\s*:\\s*(.*)$")
        var sectionLine = -1
        var sectionIndent = ""
        var inlineValue = ""
        for (index in output.indices) {
            val line = output[index]
            if (line.trimStart().startsWith("#")) continue
            val match = sectionPattern.matchEntire(line.trimEnd()) ?: continue
            if (match.groupValues[1].isNotEmpty()) continue
            sectionLine = index
            sectionIndent = match.groupValues[1]
            inlineValue = match.groupValues[2].trim()
            break
        }

        if (sectionLine < 0) {
            output += "$sectionName:"
            output += "  $key: $value"
            return
        }

        if (inlineValue.startsWith("{")) {
            val line = output[sectionLine]
            val close = line.lastIndexOf('}')
            if (close <= 0) return
            val keyPattern = Regex("${Regex.escape(key)}\\s*:\\s*[^,}]+")
            output[sectionLine] = if (keyPattern.containsMatchIn(inlineValue)) {
                line.replace(keyPattern, "$key: $value")
            } else {
                val prefix = line.substring(0, close).trimEnd()
                val separator = if (prefix.endsWith('{')) "" else ","
                "$prefix$separator $key: $value${line.substring(close)}"
            }
            return
        }

        var firstChild = -1
        var childIndent = "  "
        val keyPattern = Regex("^\\s*${Regex.escape(key)}\\s*:")
        for (index in (sectionLine + 1) until output.size) {
            val line = output[index]
            if (line.isBlank() || line.trimStart().startsWith("#")) continue
            val indentation = line.takeWhile { it == ' ' || it == '\t' }
            if (indentation.length <= sectionIndent.length) break
            if (firstChild < 0) {
                firstChild = index
                childIndent = indentation
            }
            if (keyPattern.containsMatchIn(line)) {
                output[index] = "${indentation}$key: $value"
                return
            }
        }
        val insertAt = if (firstChild >= 0) firstChild else sectionLine + 1
        output.add(insertAt, "${childIndent}$key: $value")
    }

    private fun closeNativeLogs() {
        try { nativeStdout?.close() } catch (_: IOException) { }
        try { nativeStderr?.close() } catch (_: IOException) { }
        nativeStdout = null
        nativeStderr = null
    }

    private fun closeTunnel() {
        // The detached VPN descriptor is owned by the native Mihomo child.
        // Once the child exits, Android removes the interface automatically.
    }

    private fun stopCore() {
        synchronized(lock) {
            val process = coreProcess
            val preferences = getSharedPreferences(PREFS, MODE_PRIVATE)
            val persistedPid = preferences.getInt(KEY_PID, 0)
            val wasTun = preferences.getBoolean(KEY_TUN_ENABLED, false)
            val pid = if (nativePid > 0) nativePid else persistedPid
            coreProcess = null
            corePid.set(0)
            if (process != null && process.isAlive) {
                process.destroy()
                try {
                    if (!process.waitFor(1500, java.util.concurrent.TimeUnit.MILLISECONDS)) {
                        process.destroyForcibly()
                    }
                } catch (_: InterruptedException) {
                    process.destroyForcibly()
                }
            } else if (wasTun && pid > 0) {
                NativeProcess.stop(pid)
                NativeProcess.waitFor(pid)
            } else if (persistedPid > 0 && isPidAlive(persistedPid)) {
                // The service may have been recreated while its child survived.
                android.os.Process.killProcess(persistedPid)
            }
            nativePid = 0
            closeNativeLogs()
            closeTunnel()
            tunnelConfig?.delete()
            tunnelConfig = null
            clearState()
            emitState("stopped")
            stopForegroundCompat()
            stopSelf()
        }
    }

    private fun saveState(
        profileId: String,
        corePath: String,
        configPath: String,
        workDir: String,
        startedAt: String,
        pid: Int,
        tunEnabled: Boolean,
    ) {
        getSharedPreferences(PREFS, MODE_PRIVATE).edit()
            .putInt(KEY_PID, pid)
            .putString(KEY_PROFILE_ID, profileId)
            .putString(KEY_CORE_PATH, corePath)
            .putString(KEY_CONFIG_PATH, configPath)
            .putString(KEY_WORK_DIR, workDir)
            .putString(KEY_STARTED_AT, startedAt)
            .putBoolean(KEY_TUN_ENABLED, tunEnabled)
            .putString(KEY_LAST_PROFILE_ID, profileId)
            .putString(KEY_LAST_CONFIG_PATH, configPath)
            .putString(KEY_LAST_WORK_DIR, workDir)
            .putBoolean(KEY_LAST_TUN_ENABLED, tunEnabled)
            .apply()
    }

    private fun clearState() {
        getSharedPreferences(PREFS, MODE_PRIVATE).edit()
            .remove(KEY_PID)
            .remove(KEY_PROFILE_ID)
            .remove(KEY_CORE_PATH)
            .remove(KEY_CONFIG_PATH)
            .remove(KEY_WORK_DIR)
            .remove(KEY_STARTED_AT)
            .remove(KEY_TUN_ENABLED)
            .apply()
    }

    private fun emitState(status: String, message: String? = null) {
        val current = getSharedPreferences(PREFS, MODE_PRIVATE)
        RuntimeBridge.emit(mapOf(
            "type" to "state",
            "status" to status,
            "pid" to current.getInt(KEY_PID, 0).takeIf { it > 0 },
            "profileId" to current.getString(KEY_PROFILE_ID, null),
            "corePath" to current.getString(KEY_CORE_PATH, null),
            "configPath" to current.getString(KEY_CONFIG_PATH, null),
            "workDir" to current.getString(KEY_WORK_DIR, null),
            "startedAt" to current.getString(KEY_STARTED_AT, null),
            "message" to message,
        ))
    }

    private fun emitLog(line: String, error: Boolean) {
        Log.println(if (error) Log.ERROR else Log.INFO, CORE_LOG_TAG, line)
        RuntimeBridge.emit(mapOf("type" to "log", "line" to line, "error" to error))
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL_ID, "Mihomo", NotificationManager.IMPORTANCE_LOW),
        )
    }

    private fun startForegroundCompat() {
        val launchIntent = packageManager.getLaunchIntentForPackage(packageName)
        val pending = launchIntent?.let {
            PendingIntent.getActivity(
                this,
                0,
                it,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        }
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        val notification: Notification = builder
            .setSmallIcon(android.R.drawable.stat_sys_warning)
            .setContentTitle("Mihomo 正在运行")
            .setContentText("Mihomo Manager 正在托管核心进程")
            .setOngoing(true)
            .setContentIntent(pending)
            .build()
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun stopForegroundCompat() {
        @Suppress("DEPRECATION")
        stopForeground(true)
    }

    private fun processPid(process: Process, coreName: String): Int {
        return try {
            (process.javaClass.getMethod("pid").invoke(process) as Number).toInt()
        } catch (_: Exception) {
            File("/proc").listFiles()
                ?.asSequence()
                ?.filter { it.name.all(Char::isDigit) }
                ?.mapNotNull { directory ->
                    try {
                        val command = File(directory, "cmdline").readBytes()
                            .toString(Charsets.UTF_8)
                            .replace('\u0000', ' ')
                        if (command.contains(coreName)) directory.name.toInt() else null
                    } catch (_: Exception) {
                        null
                    }
                }
                ?.firstOrNull { it != android.os.Process.myPid() }
                ?: 0
        }
    }

    private fun isoNow(): String = SimpleDateFormat(
        "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'",
        Locale.US,
    ).apply { timeZone = TimeZone.getTimeZone("UTC") }.format(java.util.Date())

    override fun onBind(intent: Intent?): IBinder? = super.onBind(intent)
}
