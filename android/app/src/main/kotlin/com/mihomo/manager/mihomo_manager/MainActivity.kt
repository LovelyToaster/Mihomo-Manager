package com.mihomo.manager.mihomo_manager

import android.app.Activity
import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.VpnService
import android.os.Bundle
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.util.Log
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.util.ArrayDeque

class MainActivity : FlutterActivity() {
    companion object {
        private const val PLATFORM_CHANNEL = "mihomo_manager/platform"
        private const val RUNTIME_CHANNEL = "mihomo_manager/runtime"
        private const val EVENTS_CHANNEL = "mihomo_manager/runtime_events"
        private const val REQUEST_DOCUMENT = 4101
        private const val REQUEST_DIRECTORY = 4102
        private const val REQUEST_VPN = 4103
        private const val REQUEST_NOTIFICATIONS = 4104
        private const val REQUEST_BUNDLE = 4105
        private const val REQUEST_EXPORT = 4106
        private const val TAG = "MihomoManager"
    }

    private var pendingPicker: MethodChannel.Result? = null
    private var pendingPickerKind: Int = 0
    private var pendingExport: MethodChannel.Result? = null
    private var pendingExportSource: String = ""
    private var pendingVpn: MethodChannel.Result? = null
    private var pendingNotifications: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        RuntimeBridge.context = applicationContext

        AppUpdateInstaller(this).register(flutterEngine.dartExecutor.binaryMessenger)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, PLATFORM_CHANNEL)
            .setMethodCallHandler { call, result -> handlePlatform(call, result) }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, RUNTIME_CHANNEL)
            .setMethodCallHandler { call, result -> handleRuntime(call, result) }
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, EVENTS_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    RuntimeBridge.eventSink = events
                    events?.success(MihomoForegroundService.currentState(applicationContext))
                }

                override fun onCancel(arguments: Any?) {
                    RuntimeBridge.eventSink = null
                }
            })
    }

    private fun handlePlatform(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "pickAndCopyFile" -> {
                val workspace = call.argument<String>("workspace")
                if (workspace.isNullOrBlank()) {
                    result.error("invalid_workspace", "工作目录无效", null)
                    return
                }
                launchPicker(Intent.ACTION_OPEN_DOCUMENT, REQUEST_DOCUMENT, result, workspace)
            }
            "pickAndCopyDirectory" -> {
                val workspace = call.argument<String>("workspace")
                if (workspace.isNullOrBlank()) {
                    result.error("invalid_workspace", "工作目录无效", null)
                    return
                }
                launchPicker(Intent.ACTION_OPEN_DOCUMENT_TREE, REQUEST_DIRECTORY, result, workspace)
            }
            "pickAndCopyBundle" -> {
                val workspace = call.argument<String>("workspace")
                if (workspace.isNullOrBlank()) {
                    result.error("invalid_workspace", "临时目录无效", null)
                    return
                }
                launchPicker(Intent.ACTION_OPEN_DOCUMENT, REQUEST_BUNDLE, result, workspace)
            }
            "exportFile" -> {
                val sourcePath = call.argument<String>("sourcePath")
                val suggestedName = call.argument<String>("suggestedName")
                if (sourcePath.isNullOrBlank() || suggestedName.isNullOrBlank()) {
                    result.error("invalid_export", "导出文件参数无效", null)
                    return
                }
                launchExport(sourcePath, suggestedName, result)
            }
            "secretWrite" -> {
                val key = call.argument<String>("key")
                val value = call.argument<String>("value")
                if (key.isNullOrBlank() || value == null) {
                    result.error("invalid_secret", "安全存储参数无效", null)
                    return
                }
                try {
                    AndroidSecretStore(applicationContext).write(key, value)
                    result.success(null)
                } catch (error: Exception) {
                    result.error("secret_write_failed", error.message, null)
                }
            }
            "secretRead" -> {
                val key = call.argument<String>("key")
                if (key.isNullOrBlank()) {
                    result.error("invalid_secret", "安全存储键无效", null)
                    return
                }
                try {
                    result.success(AndroidSecretStore(applicationContext).read(key))
                } catch (error: Exception) {
                    result.error("secret_read_failed", error.message, null)
                }
            }
            "secretDelete" -> {
                val key = call.argument<String>("key")
                if (key.isNullOrBlank()) {
                    result.error("invalid_secret", "安全存储键无效", null)
                    return
                }
                try {
                    AndroidSecretStore(applicationContext).delete(key)
                    result.success(null)
                } catch (error: Exception) {
                    result.error("secret_delete_failed", error.message, null)
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun handleRuntime(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "status" -> result.success(MihomoForegroundService.currentState(applicationContext))
            "start" -> {
                val profileId = call.argument<String>("profileId")
                val configPath = call.argument<String>("configPath")
                val workDir = call.argument<String>("workDir")
                if (profileId.isNullOrBlank() || configPath.isNullOrBlank() ||
                    workDir.isNullOrBlank()) {
                    result.error("invalid_runtime", "核心启动参数无效", null)
                    return
                }
                val intent = Intent(applicationContext, MihomoForegroundService::class.java)
                    .putExtra(MihomoForegroundService.EXTRA_PROFILE_ID, profileId)
                    .putExtra(MihomoForegroundService.EXTRA_CONFIG_PATH, configPath)
                    .putExtra(MihomoForegroundService.EXTRA_WORK_DIR, workDir)
                    .putExtra(MihomoForegroundService.EXTRA_TUN_ENABLED, call.argument<Boolean>("tunEnabled") == true)
                try {
                    if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.O) {
                        startForegroundService(intent)
                    } else {
                        startService(intent)
                    }
                    result.success(MihomoForegroundService.currentState(applicationContext))
                } catch (error: Exception) {
                    result.error("runtime_start_failed", error.message, null)
                }
            }
            "stop" -> {
                val intent = Intent(applicationContext, MihomoForegroundService::class.java)
                    .setAction(MihomoForegroundService.ACTION_STOP)
                startService(intent)
                result.success(MihomoForegroundService.stoppedState())
            }
            "requestVpnPermission" -> requestVpnPermission(result)
            "requestNotificationPermission" -> requestNotificationPermission(result)
            else -> result.notImplemented()
        }
    }

    private fun requestNotificationPermission(result: MethodChannel.Result) {
        if (android.os.Build.VERSION.SDK_INT < 33 ||
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) {
            result.success(true)
            return
        }
        pendingNotifications = result
        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQUEST_NOTIFICATIONS)
    }

    private fun requestVpnPermission(result: MethodChannel.Result) {
        val intent = VpnService.prepare(this)
        if (intent == null) {
            result.success(true)
            return
        }
        pendingVpn = result
        startActivityForResult(intent, REQUEST_VPN)
    }

    private fun launchPicker(
        action: String,
        requestCode: Int,
        result: MethodChannel.Result,
        workspace: String,
    ) {
        if (pendingPicker != null) {
            result.error("picker_busy", "已有文件选择操作正在进行", null)
            return
        }
        val intent = Intent(action).addCategory(Intent.CATEGORY_OPENABLE)
        if (action == Intent.ACTION_OPEN_DOCUMENT && requestCode == REQUEST_DOCUMENT) {
            intent.type = "text/*"
            intent.putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("text/yaml", "text/x-yaml", "application/yaml"))
        } else if (action == Intent.ACTION_OPEN_DOCUMENT && requestCode == REQUEST_BUNDLE) {
            intent.type = "application/zip"
            intent.putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("application/zip", "application/octet-stream"))
        } else {
            intent.putExtra("android.content.extra.SHOW_ADVANCED", true)
        }
        pendingPicker = result
        pendingPickerKind = requestCode
        intentWorkspaceFallback = workspace
        intent.putExtra("mihomo_workspace", workspace)
        startActivityForResult(intent, requestCode)
    }

    private fun launchExport(
        sourcePath: String,
        suggestedName: String,
        result: MethodChannel.Result,
    ) {
        if (pendingExport != null) {
            result.error("export_busy", "已有文件导出操作正在进行", null)
            return
        }
        val source = File(sourcePath)
        if (!source.exists() || !source.isFile) {
            result.error("export_source_missing", "导出源文件不存在", null)
            return
        }
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType("application/zip")
            .putExtra(Intent.EXTRA_TITLE, suggestedName)
        pendingExport = result
        pendingExportSource = sourcePath
        try {
            startActivityForResult(intent, REQUEST_EXPORT)
        } catch (error: Exception) {
            pendingExport = null
            pendingExportSource = ""
            result.error("export_picker_failed", error.message, null)
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQUEST_VPN) {
            pendingVpn?.success(resultCode == Activity.RESULT_OK)
            pendingVpn = null
            return
        }
        if (requestCode == REQUEST_EXPORT) {
            val result = pendingExport ?: return
            pendingExport = null
            val sourcePath = pendingExportSource
            pendingExportSource = ""
            if (resultCode != Activity.RESULT_OK || data?.data == null) {
                result.success(false)
                return
            }
            val uri = data.data!!
            Thread {
                try {
                    FileInputStream(File(sourcePath)).use { input ->
                        contentResolver.openOutputStream(uri).use { output ->
                            requireNotNull(output) { "无法写入所选目标文件" }
                            input.copyTo(output)
                        }
                    }
                    runOnUiThread { result.success(true) }
                } catch (error: Exception) {
                    runOnUiThread {
                        result.error("document_export_failed", error.message, null)
                    }
                }
            }.start()
            return
        }
        if (requestCode != REQUEST_DOCUMENT &&
            requestCode != REQUEST_DIRECTORY &&
            requestCode != REQUEST_BUNDLE) return
        val result = pendingPicker ?: return
        pendingPicker = null
        if (resultCode != Activity.RESULT_OK || data?.data == null) {
            result.success(if (requestCode == REQUEST_DIRECTORY) emptyList<String>() else null)
            return
        }
        val workspace = data.getStringExtra("mihomo_workspace")
            ?: intentWorkspaceFallback
        val uri = data.data!!
        Thread {
            try {
                val copied = when (requestCode) {
                    REQUEST_DOCUMENT -> copyDocument(uri, workspace)
                    REQUEST_BUNDLE -> copyBundle(uri, workspace)
                    else -> copyDirectory(uri, workspace)
                }
                runOnUiThread {
                    if (requestCode == REQUEST_DIRECTORY) result.success(copied)
                    else result.success(copied.firstOrNull())
                }
            } catch (error: Exception) {
                runOnUiThread {
                    result.error("document_import_failed", error.message, null)
                }
            }
        }.start()
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQUEST_NOTIFICATIONS) {
            pendingNotifications?.success(
                grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED,
            )
            pendingNotifications = null
        }
    }

    // The workspace is carried in the activity result intent by launchPicker.
    // Keeping it separately also handles providers that strip unknown extras.
    private var intentWorkspaceFallback: String = ""

    private fun copyDocument(uri: android.net.Uri, workspace: String): List<String> {
        val name = displayName(uri) ?: "config.yaml"
        if (!isYaml(name)) return emptyList()
        return listOf(copyUri(uri, name, workspace).absolutePath)
    }

    private fun copyBundle(uri: android.net.Uri, workspace: String): List<String> {
        val name = displayName(uri) ?: "mihomo-manager-settings.zip"
        if (!isBundle(name)) return emptyList()
        return listOf(copyUri(uri, name, workspace).absolutePath)
    }

    private fun copyDirectory(treeUri: android.net.Uri, workspace: String): List<String> {
        val result = mutableListOf<String>()
        val pending = ArrayDeque<android.net.Uri>()
        val visited = mutableSetOf<String>()
        pending.add(treeUri)
        while (pending.isNotEmpty()) {
            val directoryUri = pending.removeFirst()
            val currentId = if (directoryUri == treeUri) {
                DocumentsContract.getTreeDocumentId(treeUri)
            } else {
                DocumentsContract.getDocumentId(directoryUri)
            }
            if (!visited.add(currentId)) continue
            val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, currentId)
            val projection = arrayOf(
                DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                DocumentsContract.Document.COLUMN_MIME_TYPE,
            )
            contentResolver.query(childrenUri, projection, null, null, null)?.use { cursor ->
                val idIndex = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
                val nameIndex = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
                val mimeIndex = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_MIME_TYPE)
                if (idIndex < 0 || nameIndex < 0 || mimeIndex < 0) {
                    throw IllegalStateException("文件提供方返回的目录信息不完整")
                }
                while (cursor.moveToNext()) {
                    val childId = cursor.getString(idIndex) ?: continue
                    val name = cursor.getString(nameIndex) ?: ""
                    val mime = cursor.getString(mimeIndex) ?: ""
                    val childUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, childId)
                    if (mime == DocumentsContract.Document.MIME_TYPE_DIR) {
                        pending.add(childUri)
                    } else if (isYaml(name)) {
                        try {
                            result += copyUri(childUri, name, workspace).absolutePath
                        } catch (error: Exception) {
                            Log.w(TAG, "跳过无法读取的配置文件：$name", error)
                        }
                    }
                }
            }
        }
        return result
    }

    private fun copyUri(uri: android.net.Uri, name: String, workspace: String): File {
        val directory = File(workspace).apply { mkdirs() }
        val cleaned = name.replace(Regex("[\\\\/:*?\"<>|]"), "_")
        val base = if (cleaned.isBlank()) "config.yaml" else cleaned
        var target = File(directory, base)
        var index = 2
        while (target.exists()) {
            val dot = base.lastIndexOf('.')
            val stem = if (dot > 0) base.substring(0, dot) else base
            val extension = if (dot > 0) base.substring(dot) else ".yaml"
            target = File(directory, "$stem-$index$extension")
            index++
        }
        contentResolver.openInputStream(uri).use { input ->
            requireNotNull(input) { "无法读取所选文件" }
            FileOutputStream(target).use { output -> input.copyTo(output) }
        }
        return target
    }

    private fun displayName(uri: android.net.Uri): String? {
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { cursor ->
                if (cursor.moveToFirst() && cursor.columnCount > 0) return cursor.getString(0)
            }
        return uri.lastPathSegment?.substringAfterLast('/')
    }

    private fun isYaml(name: String): Boolean =
        name.lowercase().endsWith(".yaml") || name.lowercase().endsWith(".yml")

    private fun isBundle(name: String): Boolean =
        name.lowercase().endsWith(".zip")

}
