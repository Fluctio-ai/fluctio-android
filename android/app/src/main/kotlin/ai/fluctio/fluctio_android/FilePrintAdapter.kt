package ai.fluctio.fluctio_android

import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.pdf.PdfDocument
import android.graphics.pdf.PdfRenderer
import android.os.Bundle
import android.os.CancellationSignal
import android.os.ParcelFileDescriptor
import android.print.PageRange
import android.print.PrintAttributes
import android.print.PrintDocumentAdapter
import android.print.PrintDocumentInfo
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import kotlin.math.min

/// Prints a staged workspace file through Android's print services. Text is
/// laid out with the platform font stack, so CJK works without a bundled or
/// downloaded PDF font. Markdown is intentionally printed as source text.
class FilePrintAdapter(
    private val file: File,
    private val name: String,
) : PrintDocumentAdapter() {
    private enum class PrintKind { PDF, BITMAP, TEXT }

    private val kind = when (name.substringAfterLast('.', "").lowercase()) {
        "pdf" -> PrintKind.PDF
        in bitmapExtensions -> PrintKind.BITMAP
        else -> PrintKind.TEXT
    }
    private var pdfDescriptor: ParcelFileDescriptor? = null
    private var pdfRenderer: PdfRenderer? = null
    private var textLayout: StaticLayout? = null
    private var pageStarts: List<Int> = emptyList()
    private var pageCount = 0
    private var pageWidth = 0
    private var pageHeight = 0
    private var content = Rect()

    override fun onLayout(
        oldAttributes: PrintAttributes?,
        newAttributes: PrintAttributes,
        cancellationSignal: CancellationSignal?,
        callback: LayoutResultCallback,
        extras: Bundle?,
    ) {
        if (cancellationSignal?.isCanceled == true) {
            callback.onLayoutCancelled()
            return
        }
        try {
            closePdf()
            val media = requireNotNull(newAttributes.mediaSize)
            val resolution = requireNotNull(newAttributes.resolution)
            val margins = requireNotNull(newAttributes.minMargins)
            pageWidth = media.widthMils * resolution.horizontalDpi / 1000
            pageHeight = media.heightMils * resolution.verticalDpi / 1000
            content = Rect(
                margins.leftMils * resolution.horizontalDpi / 1000,
                margins.topMils * resolution.verticalDpi / 1000,
                pageWidth - margins.rightMils * resolution.horizontalDpi / 1000,
                pageHeight - margins.bottomMils * resolution.verticalDpi / 1000,
            )
            when (kind) {
                PrintKind.PDF -> {
                    val descriptor = ParcelFileDescriptor.open(
                        file, ParcelFileDescriptor.MODE_READ_ONLY
                    )
                    pdfDescriptor = descriptor
                    pdfRenderer = PdfRenderer(descriptor)
                    pageCount = requireNotNull(pdfRenderer).pageCount
                }
                PrintKind.BITMAP -> {
                    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                    BitmapFactory.decodeFile(file.absolutePath, bounds)
                    if (bounds.outWidth <= 0 || bounds.outHeight <= 0) {
                        throw IOException("Unsupported or invalid image")
                    }
                    pageCount = 1
                }
                PrintKind.TEXT -> layoutText(resolution.horizontalDpi)
            }
            val info = PrintDocumentInfo.Builder(name)
                .setContentType(PrintDocumentInfo.CONTENT_TYPE_DOCUMENT)
                .setPageCount(pageCount)
                .build()
            callback.onLayoutFinished(info, oldAttributes != newAttributes)
        } catch (e: Exception) {
            callback.onLayoutFailed(e.message)
        }
    }

    private fun layoutText(dpi: Int) {
        val text = file.readText(Charsets.UTF_8)
        val paint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.BLACK
            textSize = 12f * dpi / 72f
        }
        val layout = StaticLayout.Builder.obtain(
            text, 0, text.length, paint, content.width()
        )
            .setAlignment(Layout.Alignment.ALIGN_NORMAL)
            .setLineSpacing(0f, 1.35f)
            .setIncludePad(false)
            .build()
        val height = content.height()
        val starts = mutableListOf(0)
        var firstLine = 0
        while (firstLine < layout.lineCount) {
            var nextLine = firstLine
            while (nextLine < layout.lineCount &&
                layout.getLineBottom(nextLine) - layout.getLineTop(firstLine) <= height
            ) {
                nextLine++
            }
            if (nextLine == firstLine) nextLine++
            if (nextLine < layout.lineCount) starts.add(nextLine)
            firstLine = nextLine
        }
        textLayout = layout
        pageStarts = starts
        pageCount = starts.size
    }

    override fun onWrite(
        pages: Array<out PageRange>?,
        destination: ParcelFileDescriptor,
        cancellationSignal: CancellationSignal?,
        callback: WriteResultCallback,
    ) {
        val document = PdfDocument()
        val requestedPages = pages ?: arrayOf(PageRange(0, pageCount - 1))
        try {
            for (range in requestedPages) {
                for (index in range.start..range.end) {
                    if (cancellationSignal?.isCanceled == true) {
                        callback.onWriteCancelled()
                        return
                    }
                    val page = document.startPage(
                        PdfDocument.PageInfo.Builder(pageWidth, pageHeight, index + 1).create()
                    )
                    page.canvas.drawColor(Color.WHITE)
                    when (kind) {
                        PrintKind.PDF -> drawPdfPage(page.canvas, index)
                        PrintKind.BITMAP -> drawImagePage(page.canvas)
                        PrintKind.TEXT -> drawTextPage(page.canvas, pageStarts[index])
                    }
                    document.finishPage(page)
                }
            }
            FileOutputStream(destination.fileDescriptor).use { document.writeTo(it) }
            callback.onWriteFinished(requestedPages)
        } catch (e: Exception) {
            callback.onWriteFailed(e.message)
        } finally {
            document.close()
        }
    }

    private fun drawPdfPage(canvas: Canvas, index: Int) {
        val source = requireNotNull(pdfRenderer).openPage(index)
        try {
            val width = content.width()
            val height = content.height()
            val bitmap = android.graphics.Bitmap.createBitmap(
                width, height, android.graphics.Bitmap.Config.ARGB_8888
            )
            try {
                bitmap.eraseColor(Color.WHITE)
                val scale = min(
                    width.toFloat() / source.width,
                    height.toFloat() / source.height,
                )
                val transform = Matrix().apply {
                    setScale(scale, scale)
                    postTranslate(
                        (width - source.width * scale) / 2,
                        (height - source.height * scale) / 2,
                    )
                }
                source.render(bitmap, null, transform, PdfRenderer.Page.RENDER_MODE_FOR_PRINT)
                canvas.drawBitmap(
                    bitmap, content.left.toFloat(), content.top.toFloat(), null
                )
            } finally {
                bitmap.recycle()
            }
        } finally {
            source.close()
        }
    }

    private fun drawImagePage(canvas: Canvas) {
        val bitmap = BitmapFactory.decodeFile(file.absolutePath)
            ?: throw IOException("Unsupported or invalid image")
        val scale = min(
            content.width().toFloat() / bitmap.width,
            content.height().toFloat() / bitmap.height,
        )
        val width = bitmap.width * scale
        val height = bitmap.height * scale
        val left = content.left + (content.width() - width) / 2
        val top = content.top + (content.height() - height) / 2
        canvas.drawBitmap(
            bitmap,
            null,
            RectF(left, top, left + width, top + height),
            Paint(Paint.FILTER_BITMAP_FLAG),
        )
        bitmap.recycle()
    }

    private fun drawTextPage(canvas: Canvas, firstLine: Int) {
        val layout = requireNotNull(textLayout)
        canvas.save()
        canvas.clipRect(content)
        canvas.translate(
            content.left.toFloat(),
            (content.top - layout.getLineTop(firstLine)).toFloat(),
        )
        layout.draw(canvas)
        canvas.restore()
    }

    override fun onFinish() {
        closePdf()
        file.delete()
    }

    private fun closePdf() {
        pdfRenderer?.close()
        pdfDescriptor?.close()
        pdfRenderer = null
        pdfDescriptor = null
    }

    private companion object {
        val bitmapExtensions = setOf("png", "jpg", "jpeg", "gif", "webp", "bmp")
    }
}
