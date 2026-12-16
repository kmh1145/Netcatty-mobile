package app.netcatty.mobile

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import kotlin.math.max
import kotlin.math.roundToInt

class PdfPreviewChannel(messenger: BinaryMessenger) : MethodChannel.MethodCallHandler {
    private val channel = MethodChannel(messenger, "app.netcatty.mobile/pdf_preview")
    private val executor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())
    private val documents = ConcurrentHashMap<String, OpenDocument>()

    private data class OpenDocument(
        val fd: ParcelFileDescriptor,
        val renderer: PdfRenderer,
    ) {
        val lock = Any()
    }

    init {
        channel.setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "openDocument" -> {
                val path = call.argument<String>("path")
                if (path.isNullOrEmpty()) {
                    result.error("invalid_args", "Missing PDF path", null)
                    return
                }
                executor.execute {
                    try {
                        val file = File(path)
                        val fd = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
                        val renderer = PdfRenderer(fd)
                        val docId = UUID.randomUUID().toString()
                        documents[docId] = OpenDocument(fd, renderer)
                        val payload = mapOf(
                            "docId" to docId,
                            "pageCount" to renderer.pageCount,
                        )
                        mainHandler.post { result.success(payload) }
                    } catch (e: Exception) {
                        mainHandler.post {
                            result.error("pdf_open_failed", e.message ?: "Failed to open PDF", null)
                        }
                    }
                }
            }
            "renderPage" -> {
                val docId = call.argument<String>("docId")
                val pageIndex = call.argument<Number>("pageIndex")?.toInt() ?: 0
                val maxWidth = (call.argument<Number>("maxWidth")?.toInt() ?: 1440)
                    .coerceIn(240, 2880)
                val doc = if (docId != null) documents[docId] else null
                if (doc == null) {
                    result.error("not_found", "PDF document handle not found", null)
                    return
                }
                executor.execute {
                    try {
                        val bytes = synchronized(doc.lock) {
                            if (pageIndex < 0 || pageIndex >= doc.renderer.pageCount) {
                                throw IndexOutOfBoundsException("Page index $pageIndex out of bounds")
                            }
                            doc.renderer.openPage(pageIndex).use { page ->
                                val ratio = page.height.toFloat() / max(1, page.width).toFloat()
                                val width = maxWidth
                                val height = max(1, (width * ratio).roundToInt())
                                val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
                                try {
                                    val canvas = Canvas(bitmap)
                                    canvas.drawColor(Color.WHITE)
                                    page.render(
                                        bitmap,
                                        null,
                                        null,
                                        PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY,
                                    )
                                    ByteArrayOutputStream().use { out ->
                                        bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
                                        out.toByteArray()
                                    }
                                } finally {
                                    bitmap.recycle()
                                }
                            }
                        }
                        mainHandler.post { result.success(bytes) }
                    } catch (e: Exception) {
                        mainHandler.post {
                            result.error("pdf_render_failed", e.message ?: "Failed to render page", null)
                        }
                    }
                }
            }
            "closeDocument" -> {
                val docId = call.argument<String>("docId")
                val removed = if (docId != null) documents.remove(docId) else null
                executor.execute {
                    if (removed != null) {
                        closeQuietly(removed)
                    }
                    mainHandler.post { result.success(null) }
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun closeQuietly(doc: OpenDocument) {
        synchronized(doc.lock) {
            try {
                doc.renderer.close()
            } catch (_: Exception) {
            }
            try {
                doc.fd.close()
            } catch (_: Exception) {
            }
        }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        val all = documents.values.toList()
        documents.clear()
        executor.execute {
            all.forEach { closeQuietly(it) }
            executor.shutdown()
        }
    }
}
