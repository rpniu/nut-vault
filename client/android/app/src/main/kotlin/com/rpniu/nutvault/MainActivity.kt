package com.rpniu.nutvault

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ContentValues
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.MediaStore
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.util.ArrayDeque
import java.util.concurrent.Executors

/**
 * 下载落位与目录读写通道。
 *
 * 客户端先把文件下到临时目录，再交给这里写入最终位置：
 * - saveToDownloads：Android 10 及以上用 MediaStore 写公共「下载」目录，不需要权限；
 *   更低版本退回应用专属目录，避免申请存储权限。
 * - saveAs：弹系统文件选择器，由用户指定任意目录。
 *
 * 目录上传与下载走 SAF（Storage Access Framework）：Android 11 起不能按路径读写任意目录，
 * 必须由用户授权一棵目录树，再用 DocumentsContract 在树内读写。
 * - pickTree：弹目录选择器并持久化授权，返回目录树 URI。
 * - copyTreeToCache：把目录树整棵复制到应用缓存，供上传队列按路径分片读取。
 * - saveIntoTree：把临时文件写入目录树内的指定子目录。
 */
class MainActivity : FlutterActivity() {
    private var pendingResult: MethodChannel.Result? = null
    private var pendingSource: File? = null

    /** 目录复制与写入涉及大量 IO，不能占用主线程。 */
    private val io = Executors.newSingleThreadExecutor()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result -> handleCall(call, result) }
    }

    private fun handleCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "saveToDownloads" -> {
                val sourcePath = call.argument<String>("sourcePath")
                val fileName = call.argument<String>("fileName")
                val mime = call.argument<String>("mime") ?: DEFAULT_MIME
                if (sourcePath == null || fileName == null) {
                    result.error("bad_args", "缺少 sourcePath 或 fileName", null)
                    return
                }
                try {
                    val location = saveToDownloads(File(sourcePath), fileName, mime)
                    result.success(mapOf("ok" to true, "location" to location))
                } catch (e: Exception) {
                    result.error("save_failed", e.message ?: "写入下载目录失败", null)
                }
            }

            "saveAs" -> {
                val sourcePath = call.argument<String>("sourcePath")
                val fileName = call.argument<String>("fileName")
                val mime = call.argument<String>("mime") ?: DEFAULT_MIME
                if (sourcePath == null || fileName == null) {
                    result.error("bad_args", "缺少 sourcePath 或 fileName", null)
                    return
                }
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

            "openFile" -> {
                val path = call.argument<String>("path")
                val rawMime = call.argument<String>("mime")?.takeIf { it.isNotBlank() } ?: DEFAULT_MIME
                if (path == null) {
                    result.error("bad_args", "缺少 path", null)
                    return
                }
                val file = File(path)
                if (!file.exists()) {
                    result.error("not_found", "文件不存在，无法打开", null)
                    return
                }
                try {
                    val canonical = file.canonicalFile
                    val allowedRoots = listOf(cacheDir.canonicalFile, filesDir.canonicalFile)
                    if (allowedRoots.none { root ->
                            val rootPath = root.path.trimEnd(File.separatorChar) + File.separatorChar
                            canonical.path.startsWith(rootPath)
                        }
                    ) {
                        result.error("bad_path", "无法打开应用目录以外的文件", null)
                        return
                    }
                    val inferredMime = if (rawMime == DEFAULT_MIME) {
                        val ext = canonical.extension.lowercase()
                        if (ext.isNotEmpty()) {
                            android.webkit.MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext)
                                ?: DEFAULT_MIME
                        } else {
                            DEFAULT_MIME
                        }
                    } else {
                        rawMime
                    }
                    val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", canonical)
                    var intent = Intent(Intent.ACTION_VIEW).apply {
                        setDataAndType(uri, inferredMime)
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                    if (packageManager.queryIntentActivities(intent, 0).isEmpty() && inferredMime != "*/*") {
                        val fallbackIntent = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(uri, "*/*")
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                        if (packageManager.queryIntentActivities(fallbackIntent, 0).isNotEmpty()) {
                            intent = fallbackIntent
                        }
                    }
                    if (packageManager.queryIntentActivities(intent, 0).isEmpty()) {
                        result.error("no_handler", "系统没有可打开该文件的应用", null)
                        return
                    }
                    val chooser = Intent.createChooser(intent, "用其他应用打开").apply {
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                    startActivity(chooser)
                    result.success(mapOf("ok" to true))
                } catch (e: ActivityNotFoundException) {
                    result.error("no_handler", "系统没有可打开该文件的应用", null)
                } catch (e: Exception) {
                    result.error("open_failed", e.message ?: "无法用系统应用打开", null)
                }
            }

            "pickTree" -> {
                if (pendingResult != null) {
                    result.error("busy", "已有目录操作在进行", null)
                    return
                }
                pendingResult = result
                val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                    addFlags(
                        Intent.FLAG_GRANT_READ_URI_PERMISSION or
                            Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                            Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
                    )
                }
                startActivityForResult(intent, REQUEST_PICK_TREE)
            }

            "copyTreeToCache" -> {
                val treeUri = call.argument<String>("treeUri")
                val destDir = call.argument<String>("destDir")
                if (treeUri == null || destDir == null) {
                    result.error("bad_args", "缺少 treeUri 或 destDir", null)
                    return
                }
                io.execute {
                    try {
                        val copied = copyTree(Uri.parse(treeUri), File(destDir))
                        runOnUiThread {
                            result.success(
                                mapOf("ok" to true, "files" to copied.first, "bytes" to copied.second)
                            )
                        }
                    } catch (e: Exception) {
                        runOnUiThread { result.error("copy_failed", e.message ?: "读取所选目录失败", null) }
                    }
                }
            }

            "saveIntoTree" -> {
                val treeUri = call.argument<String>("treeUri")
                val relativeDir = call.argument<String>("relativeDir") ?: ""
                val fileName = call.argument<String>("fileName")
                val mime = call.argument<String>("mime") ?: DEFAULT_MIME
                val sourcePath = call.argument<String>("sourcePath")
                if (treeUri == null || fileName == null || sourcePath == null) {
                    result.error("bad_args", "缺少 treeUri、fileName 或 sourcePath", null)
                    return
                }
                io.execute {
                    try {
                        val location = saveIntoTree(
                            Uri.parse(treeUri),
                            relativeDir,
                            fileName,
                            mime,
                            File(sourcePath)
                        )
                        runOnUiThread { result.success(mapOf("ok" to true, "location" to location)) }
                    } catch (e: Exception) {
                        runOnUiThread { result.error("save_failed", e.message ?: "写入所选目录失败", null) }
                    }
                }
            }

            "openDownloads" -> {
                try {
                    val opened = openDownloads()
                    result.success(mapOf("ok" to opened))
                } catch (e: Exception) {
                    result.error("open_failed", e.message ?: "无法打开下载目录", null)
                }
            }

            "moveToBackground" -> {
                result.success(moveTaskToBack(true))
            }

            else -> result.notImplemented()
        }
    }

    /** 唤起系统「下载」管理器或文件管理器。 */
    private fun openDownloads(): Boolean {
        val candidates = listOf(
            Intent(android.app.DownloadManager.ACTION_VIEW_DOWNLOADS),
            Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(
                    DocumentsContract.buildRootUri(
                        "com.android.externalstorage.documents",
                        "primary"
                    ),
                    DocumentsContract.Document.MIME_TYPE_DIR
                )
            }
        )
        for (intent in candidates) {
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            try {
                if (intent.resolveActivity(packageManager) != null) {
                    startActivity(intent)
                    return true
                }
            } catch (_: Exception) {
                // 尝试下一个候选 Intent。
            }
        }
        return false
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

    /** 目录树内的一个直接子项。 */
    private data class TreeEntry(val id: String, val name: String, val mime: String)

    /** 目录树根对应的文档 URI，SAF 的查询与创建都以它为起点。 */
    private fun documentUriForTree(treeUri: Uri): Uri =
        DocumentsContract.buildDocumentUriUsingTree(treeUri, DocumentsContract.getTreeDocumentId(treeUri))

    private fun queryChildren(treeUri: Uri, parent: Uri): List<TreeEntry> {
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(
            treeUri,
            DocumentsContract.getDocumentId(parent)
        )
        val entries = mutableListOf<TreeEntry>()
        contentResolver.query(
            childrenUri,
            arrayOf(
                DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                DocumentsContract.Document.COLUMN_MIME_TYPE
            ),
            null,
            null,
            null
        )?.use { cursor ->
            while (cursor.moveToNext()) {
                entries.add(
                    TreeEntry(
                        id = cursor.getString(0) ?: "",
                        name = cursor.getString(1) ?: "",
                        mime = cursor.getString(2) ?: ""
                    )
                )
            }
        } ?: throw IOException("无法列出所选目录的内容")
        return entries
    }

    /**
     * 把目录树整棵复制到 [destDir]，保留相对结构，返回文件数与字节数。
     *
     * SAF 目录树不能按路径分片读取，复制一份后由 Dart 侧复用既有上传管线。
     */
    private fun copyTree(treeUri: Uri, destDir: File): Pair<Int, Long> {
        if (!destDir.exists() && !destDir.mkdirs()) throw IOException("无法创建缓存目录")

        var files = 0
        var bytes = 0L
        val pending = ArrayDeque<Pair<Uri, File>>()
        pending.add(documentUriForTree(treeUri) to destDir)

        while (pending.isNotEmpty()) {
            val (parentUri, target) = pending.removeLast()
            for (entry in queryChildren(treeUri, parentUri)) {
                if (entry.id.isEmpty() || entry.name.isEmpty()) continue
                val childUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, entry.id)

                if (entry.mime == DocumentsContract.Document.MIME_TYPE_DIR) {
                    pending.add(childUri to File(target, entry.name))
                    continue
                }

                val out = File(target, entry.name)
                out.parentFile?.mkdirs()
                contentResolver.openInputStream(childUri)?.use { input ->
                    FileOutputStream(out).use { output -> input.copyTo(output) }
                } ?: throw IOException("无法读取 ${entry.name}")
                files++
                bytes += out.length()
            }
        }
        return files to bytes
    }

    /** 在目录树内找到或创建名为 [name] 的子目录。 */
    private fun ensureDirectory(treeUri: Uri, parent: Uri, name: String): Uri {
        for (entry in queryChildren(treeUri, parent)) {
            if (entry.mime == DocumentsContract.Document.MIME_TYPE_DIR && entry.name == name) {
                return DocumentsContract.buildDocumentUriUsingTree(treeUri, entry.id)
            }
        }
        return DocumentsContract.createDocument(
            contentResolver,
            parent,
            DocumentsContract.Document.MIME_TYPE_DIR,
            name
        ) ?: throw IOException("无法在所选目录创建子目录 $name")
    }

    /** 把 [source] 写入目录树内的 [relativeDir]/[fileName]，返回系统给出的文件名。 */
    private fun saveIntoTree(
        treeUri: Uri,
        relativeDir: String,
        fileName: String,
        mime: String,
        source: File
    ): String {
        var parent = documentUriForTree(treeUri)
        for (segment in relativeDir.split('/')) {
            if (segment.isEmpty() || segment == "." || segment == "..") continue
            parent = ensureDirectory(treeUri, parent, segment)
        }

        // SAF 遇到同名文件会自动改名，不会覆盖用户已有文件。
        val created = DocumentsContract.createDocument(contentResolver, parent, mime, fileName)
            ?: throw IOException("无法在所选目录创建文件")
        contentResolver.openOutputStream(created)?.use { output ->
            source.inputStream().use { input -> input.copyTo(output) }
        } ?: throw IOException("无法写入所选目录")

        return queryDisplayName(created) ?: fileName
    }

    private fun queryDisplayName(docUri: Uri): String? {
        return contentResolver.query(
            docUri,
            arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME),
            null,
            null,
            null
        )?.use { cursor -> if (cursor.moveToFirst()) cursor.getString(0) else null }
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

        if (requestCode == REQUEST_PICK_TREE) {
            val result = pendingResult
            pendingResult = null
            pendingSource = null
            if (result == null) return

            val uri: Uri? = data?.data
            if (resultCode != Activity.RESULT_OK || uri == null) {
                result.success(mapOf("ok" to false, "uri" to null))
                return
            }

            try {
                // 持久化授权，进程重启后仍可读写同一棵目录树。
                contentResolver.takePersistableUriPermission(
                    uri,
                    Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                )
                result.success(mapOf("ok" to true, "uri" to uri.toString()))
            } catch (e: Exception) {
                result.error("pick_failed", e.message ?: "无法授权所选目录", null)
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
        io.shutdown()
        super.onDestroy()
    }

    private companion object {
        const val CHANNEL = "nutvault/save"
        const val REQUEST_SAVE_AS = 20054
        const val REQUEST_PICK_TREE = 20055
        const val DEFAULT_MIME = "application/octet-stream"
    }
}
