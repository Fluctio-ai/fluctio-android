package ai.fluctio.fluctio_android

import android.app.Activity
import android.os.Bundle
import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.print.PageRange
import android.print.PrintAttributes
import android.print.PrintDocumentAdapter
import android.print.PrintManager
import android.webkit.CookieManager
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import io.flutter.plugin.common.MethodChannel

/// Loads the currently browsed HTML URL in an offscreen WebView and hands its
/// native adapter to Android PrintManager. The WebView lives until printing
/// finishes; loading failures and a 30s timeout complete the Dart call early.
class HtmlPrintRequest(
    activity: Activity,
    url: String,
    private val name: String,
    cookie: String,
    private val result: MethodChannel.Result,
) {
    private val webView = WebView(activity)
    private val manager = activity.getSystemService(PrintManager::class.java)
    private val handler = Handler(Looper.getMainLooper())
    private var settled = false
    private val timeout = Runnable { fail("Timed out loading print page") }

    init {
        webView.settings.javaScriptEnabled = true
        webView.settings.domStorageEnabled = true
        webView.webViewClient = object : WebViewClient() {
            override fun onPageFinished(view: WebView, finishedUrl: String) {
                handOff()
            }

            override fun onReceivedError(
                view: WebView,
                request: WebResourceRequest,
                error: WebResourceError,
            ) {
                if (request.isForMainFrame) fail(error.description.toString())
            }

            override fun onReceivedHttpError(
                view: WebView,
                request: WebResourceRequest,
                response: WebResourceResponse,
            ) {
                if (request.isForMainFrame) fail("HTTP ${response.statusCode}")
            }
        }
        if (cookie.isNotEmpty()) {
            val value = StringBuilder("fluctio_session=")
                .append(cookie)
                .append("; Path=/; SameSite=Lax")
            if (url.startsWith("https://")) value.append("; Secure")
            CookieManager.getInstance().setCookie(url, value.toString())
        }
        handler.postDelayed(timeout, 30_000)
        try {
            webView.loadUrl(url)
        } catch (e: Exception) {
            fail(e.message)
        }
    }

    private fun handOff() {
        if (settled) return
        settled = true
        handler.removeCallbacks(timeout)
        try {
            val delegate = webView.createPrintDocumentAdapter(name)
            val adapter = object : PrintDocumentAdapter() {
                override fun onStart() = delegate.onStart()

                override fun onLayout(
                    oldAttributes: PrintAttributes?,
                    newAttributes: PrintAttributes,
                    cancellationSignal: CancellationSignal?,
                    callback: LayoutResultCallback,
                    extras: Bundle?,
                ) = delegate.onLayout(
                    oldAttributes, newAttributes, cancellationSignal, callback, extras
                )

                override fun onWrite(
                    pages: Array<out PageRange>?,
                    destination: ParcelFileDescriptor,
                    cancellationSignal: CancellationSignal?,
                    callback: WriteResultCallback,
                ) = delegate.onWrite(pages, destination, cancellationSignal, callback)

                override fun onFinish() {
                    try {
                        delegate.onFinish()
                    } finally {
                        webView.destroy()
                    }
                }
            }
            manager.print(name, adapter, PrintAttributes.Builder().build())
            result.success(null)
        } catch (e: Exception) {
            webView.destroy()
            result.error("print-failed", e.message, null)
        }
    }

    private fun fail(message: String?) {
        if (settled) return
        settled = true
        handler.removeCallbacks(timeout)
        webView.destroy()
        result.error("print-failed", message, null)
    }
}
