package com.rpniu.nutvault

import android.app.Activity
import android.content.ContentValues
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.io.IOException

/**
 * 下载落位通道。
 *
 * 客户端先把文件下到临时目录，再交给这里写入最终位置：
 * - saveToDownloads：Android 10 及以上用 MediaStore 写公共「下载」目录，不需要权限；
 *   更低版本退回应用专属目录，避免申请存储权限。
 * - saveAs：弹系统文件选择器，由用户指定任意目录。
 */
class MainActivity : FlutterActivity() {
    private var pendingResult: MethodChannel.Result? = null
    private var pendingSource: File? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result -> handleCall(call, result) }
    }

    private fun handleCall(call: MethodCall, result: MethodChannel.Result) {
        val sourcePath = call.argument<String>("sourcePath")
        val fileName = call.argument<String>("fileName")
        val mime = call.argument<String>("mime") ?: "application/octet-stream"

        if (sourcePath == null || fileName == null) {
            result.error("bad_args", "缺少 sourcePath 或 fileName", null)
            return
        }

        when (call.method) {
            "saveToDownloads" -> {
                try {
                    val location = saveToDownloads(File(sourcePath), fileName, mime)
                    result.success(mapOf("ok" to true, "location" to location))
                } catch (e: Exception) {
                    result.error("save_failed", e.message ?: "写入下载目录失败", null)
                }
            }

            "saveAs" -> {
                if (pendingResult != null) {
                    result.error("busy", "已有保存操作在进行", null)
                    return
                }
                pendingResult = result
                pendingSource = File(sourcePath)
                val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                    addCategory(Intent.CATEGORY_OPENABLE)
                    type = mime
                    putExtra(Intent.EXTRA_TITLE, fileName)
                }
                startActivityForResult(intent, REQUEST_SAVE_AS)
            }

            else -> result.notImplemented()
        }
    }

    private fun saveToDownloads(source: File, name: String, mime: String): String {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val resolver = contentResolver
            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, name)
                put(MediaStore.Downloads.MIME_TYPE, mime)
                put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS)
                // 写入完成前标记为待定，避免其他应用读到半个文件。
                put(MediaStore.Downloads.IS_PENDING, 1)
            }

            val uri: Uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                ?: throw IOException("无法在下载目录创建文件")

            try {
                resolver.openOutputStream(uri)?.use { output ->
                    source.inputStream().use { input -> input.copyTo(output) }
                } ?: throw IOException("无法写入下载目录")

                values.clear()
                values.put(MediaStore.Downloads.IS_PENDING, 0)
                resolver.update(uri, values, null, null)
            } catch (e: Exception) {
                resolver.delete(uri, null, null)
                throw e
            }
            return "Download/$name"
        }

        // Android 10 以下没有 MediaStore.Downloads，写应用专属目录可免权限。
        val dir = getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS) ?: filesDir
        val target = uniqueFile(dir, name)
        source.inputStream().use { input ->
            FileOutputStream(target).use { output -> input.copyTo(output) }
        }
        return target.absolutePath
    }

    /** 同名文件已存在时追加序号，避免覆盖用户已有文件。 */
    private fun uniqueFile(dir: File, name: String): File {
        var candidate = File(dir, name)
        if (!candidate.exists()) return candidate

        val dot = name.lastIndexOf('.')
        val base = if (dot > 0) name.substring(0, dot) else name
        val ext = if (dot > 0) name.substring(dot) else ""

        for (i in 1 until 1000) {
            candidate = File(dir, "$base($i)$ext")
            if (!candidate.exists()) return candidate
        }
        return File(dir, "$base-${System.currentTimeMillis()}$ext")
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == REQUEST_SAVE_AS) {
            val result = pendingResult
            val source = pendingSource
            pendingResult = null
            pendingSource = null
            if (result == null) return

            val uri: Uri? = data?.data
            if (resultCode != Activity.RESULT_OK || uri == null || source == null) {
                result.success(mapOf("ok" to false, "location" to null))
                return
            }

            try {
                contentResolver.openOutputStream(uri)?.use { output ->
                    source.inputStream().use { input -> input.copyTo(output) }
                } ?: throw IOException("无法写入所选位置")
                result.success(mapOf("ok" to true, "location" to "所选位置"))
            } catch (e: Exception) {
                result.error("save_failed", e.message ?: "写入所选位置失败", null)
            }
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onDestroy() {
        // 保存未完成就销毁时给 Dart 一个明确错误，避免 MethodChannel 的 Future 永久挂起。
        // 进程被杀时回调会丢失，由 Dart 侧的超时兜底。
        pendingResult?.error("interrupted", "保存被中断", null)
        pendingResult = null
        pendingSource = null
        super.onDestroy()
    }

    private companion object {
        const val CHANNEL = "nutvault/save"
        const val REQUEST_SAVE_AS = 20054
    }
}
