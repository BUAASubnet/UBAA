package cn.edu.ubaa.ubaa_flutter.platform

import android.app.Activity
import android.content.Intent
import android.content.ClipData
import androidx.core.content.FileProvider
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import java.io.ByteArrayOutputStream
import kotlin.math.roundToInt
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import java.io.File
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** 系统选择器只取得目标，Dart 核对账号与路线后单独提交日历内容。 */
class AgendaFileChannel(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "cn.edu.buaa.ubaa/agenda-file")
    private var pending: MethodChannel.Result? = null
    private var target: Uri? = null
    private var selection = 0
    private var binarySelection = false
    private var pickingFolder = false
    private enum class UploadPick { SINGLE, PRINT }
    private var pickingFiles: UploadPick? = null
    private var stagingFiles = false
    @Volatile private var closed = false
    private val stagedFiles = HashSet<String>()
    private var folder: Uri? = null
    private var writingFolder = false

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "shareReport" -> {
                    try {
                        val name = requireNotNull(call.argument<String>("name"))
                        require(name.matches(Regex("UBAA-report-[0-9]+\\.json")))
                        val bytes = requireNotNull(call.argument<ByteArray>("bytes"))
                        val directory = File(activity.cacheDir, "diagnostic_reports").apply { mkdirs() }
                        // 保留接收应用读取附件的时间，后续分享时清理七天前的报告。
                        directory.listFiles()?.filter { it.lastModified() < System.currentTimeMillis() - 7L * 86400000 }
                            ?.forEach { it.delete() }
                        val file = File(directory, name).apply { writeBytes(bytes) }
                        val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.diagnostic-reports", file)
                        val intent = Intent(Intent.ACTION_SEND).apply {
                            type = "application/json"
                            putExtra(Intent.EXTRA_STREAM, uri)
                            clipData = ClipData.newRawUri("错误报告", uri)
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                        activity.startActivity(Intent.createChooser(intent, "分享错误报告"))
                        result.success(null)
                    } catch (_: Exception) { result.error("share_failed", "无法分享错误报告", null) }
                }
                "pickFile", "pickFiles" -> {
                    if (pending != null || target != null || folder != null || stagingFiles) {
                        result.error("busy", "请先结束当前文件操作", null)
                    } else {
                        val print = call.method == "pickFiles"
                        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "*/*"
                            if (print) {
                                val types = call.argument<List<String>>("extensions").orEmpty().mapNotNull {
                                    MimeTypeMap.getSingleton().getMimeTypeFromExtension(it)
                                }.distinct() + "application/octet-stream"
                                putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                                putExtra(Intent.EXTRA_MIME_TYPES, types.toTypedArray())
                            }
                        }
                        pending = result
                        pickingFiles = if (print) UploadPick.PRINT else UploadPick.SINGLE
                        try { activity.startActivityForResult(intent, REQUEST) }
                        catch (_: Exception) {
                            pending = null
                            pickingFiles = null
                            result.error("unavailable", "无法打开文件选择面板", null)
                        }
                    }
                }
                "releaseFile" -> {
                    val path = call.argument<String>("path")
                    if (path != null && stagedFiles.remove(path)) File(path).delete()
                    result.success(null)
                }
                "renderScanPdf" -> {
                    val path = call.argument<String>("path")
                    val page = call.argument<Int>("page")
                    if (path == null || page == null || page < 1) {
                        result.error("invalid", "缺少 PDF 或页码无效", null)
                    } else Thread {
                        try {
                            val payload = renderPdfPage(path, page)
                            activity.runOnUiThread { result.success(payload) }
                        } catch (_: Exception) {
                            activity.runOnUiThread { result.error("pdf_preview_failed", "无法打开 PDF", null) }
                        }
                    }.start()
                }
                "selectFolder" -> {
                    if (pending != null || target != null || folder != null) {
                        result.error("busy", "请先结束当前保存操作", null)
                    } else {
                        pickingFolder = true
                        pending = result
                        try {
                            activity.startActivityForResult(
                                Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                                }, REQUEST
                            )
                        } catch (_: Exception) {
                            pending = null
                            pickingFolder = false
                            result.error("unavailable", "无法打开文件夹选择面板", null)
                        }
                    }
                }
                "writeFolderFile" -> {
                    val directory = folder
                    val name = call.argument<String>("name")
                    val path = call.argument<String>("path")
                    if (directory == null || writingFolder || call.argument<String>("selection") != selection.toString()
                        || name == null || name.isEmpty() || name == "." || name == ".." || name.contains('/') || path == null) {
                        result.error("invalid", "文件夹或文件名无效", null)
                    } else {
                        writingFolder = true
                        Thread {
                            try {
                                val actual = writeFolderFile(directory, name, path)
                                activity.runOnUiThread { writingFolder = false; result.success(actual) }
                            } catch (_: Exception) {
                                activity.runOnUiThread { writingFolder = false; result.error("write_failed", "文件未保存", null) }
                            }
                        }.start()
                    }
                }
                "discardFolder" -> {
                    if (folder != null && !writingFolder && call.argument<String>("selection") == selection.toString()) {
                        folder = null
                        result.success(null)
                    } else result.error("expired", "保存位置已失效", null)
                }
                "select" -> {
                    if (pending != null || target != null || folder != null) {
                        result.error("busy", "请先结束当前保存操作", null)
                    } else {
                        val fileName = call.argument<String>("name")
                        binarySelection = call.argument<String>("kind") == "binary"
                        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = if (binarySelection) mimeTypeForFileName(fileName, "*/*") else "text/calendar"
                            putExtra(Intent.EXTRA_TITLE, fileName)
                        }
                        pending = result
                        try { activity.startActivityForResult(intent, REQUEST) }
                        catch (_: Exception) { pending = null; result.error("unavailable", "无法打开保存面板", null) }
                    }
                }
                "write", "writeFile", "discard" -> {
                    val uri = target
                    if (uri == null || call.argument<String>("selection") != selection.toString()) {
                        result.error("expired", "保存位置已失效", null)
                    } else {
                        target = null
                        val binary = binarySelection
                        if (call.method == "writeFile") {
                            val source = call.argument<String>("path")
                            if (source == null) { result.error("invalid", "缺少本机文件", null) }
                            else Thread {
                                try {
                                    File(source).inputStream().use { input ->
                                        requireNotNull(activity.contentResolver.openOutputStream(uri, "wt")).use { output -> input.copyTo(output, 64 * 1024) }
                                    }
                                    activity.runOnUiThread { result.success(null) }
                                } catch (_: Exception) {
                                    if (binary) discardBinary(uri)
                                    activity.runOnUiThread { result.error("write_failed", "文件未保存", null) }
                                }
                            }.start()
                        } else try {
                            if (call.method == "write") {
                                val bytes = requireNotNull(call.argument<ByteArray>("bytes"))
                                requireNotNull(activity.contentResolver.openOutputStream(uri, "wt")).use { it.write(bytes) }
                            } else if (binary) discardBinary(uri)
                            result.success(null)
                        } catch (_: Exception) { result.error("write_failed", "文件未保存", null) }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun stageFiles(data: Intent?, result: MethodChannel.Result, pick: UploadPick) {
        val print = pick == UploadPick.PRINT
        val items = linkedSetOf<Uri>()
        data?.clipData?.let { clip ->
            for (i in 0 until clip.itemCount) clip.getItemAt(i).uri?.let { items.add(it) }
        }
        data?.data?.let { items.add(it) }
        if (items.size > (if (print) 20 else 1)) {
            result.error("too_many", if (print) "每批最多上传 20 份" else "请选择一个文件", null)
            return
        }
        if (items.isEmpty()) {
            result.success(if (print) emptyList<Map<String, String>>() else null)
            return
        }
        stagingFiles = true
        Thread {
            val files = items.map { uri ->
                val resolver = activity.contentResolver
                val name = try {
                    resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
                        if (it.moveToFirst()) it.getString(0) else null
                    }
                } catch (_: Exception) { null }
                val path = try {
                    check(!closed && (print || !name.isNullOrBlank()))
                    stageUpload(activity.cacheDir, print, active = { !closed }) {
                        requireNotNull(resolver.openInputStream(uri))
                    }.path
                } catch (_: Exception) {
                    ""
                }
                mapOf("path" to path, "name" to (name ?: "无法识别的文件"))
            }
            activity.runOnUiThread {
                stagingFiles = false
                val paths = files.mapNotNull { it["path"]?.takeIf(String::isNotEmpty) }
                if (closed) {
                    paths.forEach { File(it).delete() }
                    result.error("closed", "文件选择已结束", null)
                } else {
                    if (!print && paths.isEmpty()) {
                        result.error("read_failed", "无法读取所选文件", null)
                        return@runOnUiThread
                    }
                    stagedFiles.addAll(paths)
                    result.success(if (print) files else files.single())
                }
            }
        }.start()
    }

    private fun renderPdfPage(path: String, page: Int): Map<String, Any> {
        val descriptor = ParcelFileDescriptor.open(File(path), ParcelFileDescriptor.MODE_READ_ONLY)
        val renderer = try { PdfRenderer(descriptor) } catch (error: Exception) {
            descriptor.close()
            throw error
        }
        renderer.use { pdf ->
            pdf.openPage(page - 1).use { source ->
                val scale = 1800.0 / maxOf(source.width, source.height).coerceAtLeast(1)
                val bitmap = Bitmap.createBitmap(
                    (source.width * scale).roundToInt().coerceAtLeast(1),
                    (source.height * scale).roundToInt().coerceAtLeast(1),
                    Bitmap.Config.ARGB_8888
                )
                try {
                    bitmap.eraseColor(Color.WHITE)
                    source.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                    val png = ByteArrayOutputStream()
                    check(bitmap.compress(Bitmap.CompressFormat.PNG, 100, png))
                    return mapOf("totalPages" to pdf.pageCount, "image" to png.toByteArray())
                } finally { bitmap.recycle() }
            }
        }
    }

    private fun writeFolderFile(tree: Uri, name: String, path: String): String {
        val resolver = activity.contentResolver
        val id = DocumentsContract.getTreeDocumentId(tree)
        val directory = DocumentsContract.buildDocumentUriUsingTree(tree, id)
        val names = HashSet<String>()
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, id)
        val nameColumn = DocumentsContract.Document.COLUMN_DISPLAY_NAME
        resolver.query(children, arrayOf(nameColumn), null, null, null)?.use { cursor ->
            while (cursor.moveToNext()) names.add(cursor.getString(0))
        }
        var candidate = name
        var suffix = 1
        val dot = name.lastIndexOf('.')
        val base = if (dot > 0) name.substring(0, dot) else name
        val extension = if (dot > 0) name.substring(dot) else ""
        while (candidate in names) candidate = "$base (${suffix++})$extension"
        val mime = mimeTypeForFileName(name, "application/octet-stream")
        val uri = requireNotNull(DocumentsContract.createDocument(resolver, directory, mime, candidate))
        try {
            File(path).inputStream().use { input ->
                requireNotNull(resolver.openOutputStream(uri, "wt")).use { output -> input.copyTo(output, 64 * 1024) }
            }
        } catch (error: Exception) {
            discardBinary(uri)
            throw error
        }
        return try {
            resolver.query(uri, arrayOf(nameColumn), null, null, null)?.use {
                if (it.moveToFirst()) it.getString(0) else null
            } ?: candidate
        } catch (_: Exception) { candidate }
    }

    private fun mimeTypeForFileName(name: String?, fallback: String): String {
        val dot = name?.lastIndexOf('.') ?: -1
        if (name == null || dot <= 0 || dot == name.lastIndex) return fallback
        val extension = name.substring(dot + 1).lowercase()
        return MimeTypeMap.getSingleton().getMimeTypeFromExtension(extension) ?: fallback
    }

    private fun discardBinary(uri: Uri) {
        try { DocumentsContract.deleteDocument(activity.contentResolver, uri) } catch (_: Exception) { }
    }

    fun onActivityResult(request: Int, resultCode: Int, data: Intent?): Boolean {
        if (request != REQUEST) return false
        val result = pending ?: return true
        pending = null
        pickingFiles?.let { pick ->
            pickingFiles = null
            stageFiles(if (resultCode == Activity.RESULT_OK) data else null, result, pick)
            return true
        }
        val uri = if (resultCode == Activity.RESULT_OK) data?.data else null
        if (pickingFolder) folder = uri else target = uri
        pickingFolder = false
        selection++
        result.success(if (uri == null) null else selection.toString())
        return true
    }

    fun dispose() {
        closed = true
        stagedFiles.forEach { File(it).delete() }
        stagedFiles.clear()
        pending?.error("closed", "保存面板已关闭", null)
        pending = null
        target = null
        folder = null
        channel.setMethodCallHandler(null)
    }

    companion object { private const val REQUEST = 27139 }
}
