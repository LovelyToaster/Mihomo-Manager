package com.mihomo.manager.mihomo_manager

import android.app.Activity
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File

internal class AppUpdateInstaller(private val activity: Activity) {
    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, "mihomo_manager/app_update").setMethodCallHandler { call, result ->
            if (call.method != "install") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            try {
                val path = requireNotNull(call.argument<String>("path"))
                val version = requireNotNull(call.argument<String>("version"))
                val buildNumber = call.argument<Int>("buildNumber")
                result.success(install(path, version, buildNumber))
            } catch (error: Exception) {
                result.error("apk_install", error.message ?: "无法打开 Android 安装器。", null)
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun install(path: String, version: String, buildNumber: Int?): String {
        val root = File(activity.filesDir, "MihomoManager/staging/app-updates").canonicalFile
        val apk = File(path).canonicalFile
        require(apk.isFile && apk.parentFile?.parentFile == root &&
            apk.name == "MihomoManager-$version-android-arm64.apk") {
            "安装包不在应用更新暂存目录。"
        }
        val manager = activity.packageManager
        val signingFlag = if (Build.VERSION.SDK_INT >= 28) {
            PackageManager.GET_SIGNING_CERTIFICATES
        } else {
            PackageManager.GET_SIGNATURES
        }
        val current = manager.getPackageInfo(activity.packageName, signingFlag)
        val candidate = requireNotNull(manager.getPackageArchiveInfo(apk.path, signingFlag)) {
            "无法读取安装包元数据。"
        }
        require(candidate.packageName == current.packageName && candidate.versionName == version &&
            versionCode(candidate) > versionCode(current) &&
            (buildNumber == null || versionCode(candidate) == buildNumber.toLong())) {
            "安装包的应用标识或版本不匹配。"
        }
        require(signatures(current).isNotEmpty() && signatures(current) == signatures(candidate)) {
            "安装包与当前应用的签名不一致。"
        }
        if (Build.VERSION.SDK_INT >= 26 && !manager.canRequestPackageInstalls()) {
            activity.startActivity(Intent(
                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                Uri.fromParts("package", activity.packageName, null),
            ))
            return "permission"
        }
        val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.app_updates", apk)
        val intent = Intent(Intent.ACTION_VIEW)
            .setDataAndType(uri, "application/vnd.android.package-archive")
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        activity.startActivity(intent)
        return "installer"
    }

    @Suppress("DEPRECATION")
    private fun versionCode(info: PackageInfo): Long =
        if (Build.VERSION.SDK_INT >= 28) info.longVersionCode else info.versionCode.toLong()

    @Suppress("DEPRECATION")
    private fun signatures(info: PackageInfo) =
        if (Build.VERSION.SDK_INT >= 28) {
            info.signingInfo?.apkContentsSigners.orEmpty().toSet()
        } else {
            info.signatures.orEmpty().toSet()
        }
}
