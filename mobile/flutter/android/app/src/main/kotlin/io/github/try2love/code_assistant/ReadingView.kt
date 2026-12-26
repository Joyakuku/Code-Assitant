package io.github.try2love.code_assistant

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Color
import android.net.http.SslError
import android.view.Gravity
import android.view.View
import android.webkit.*
import android.widget.FrameLayout
import android.widget.TextView
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import io.flutter.plugin.common.BasicMessageChannel
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.common.StringCodec
import org.json.JSONObject

class ReadingFactory(private val messenger: BinaryMessenger) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val params = args as Map<*, *>
        val attempt = (params["attempt"] as Number).toLong()
        // Native to Flutter only. The local page never sees a channel or an identifier.
        val status = BasicMessageChannel(messenger, "code_assistant/preview/$attempt", StringCodec.INSTANCE)
        return ReadingView(context, params) { ok -> status.send(if (ok) "ready" else "failed") }
    }
}

private const val origin = "https://reading-preview.invalid/"
private const val page = origin + "index.html"
private const val frame = origin + "mermaid-render-shell"

/** One disposable, local-only renderer. There is no JavaScript interface. */
@SuppressLint("SetJavaScriptEnabled")
private class ReadingView(
    context: Context,
    args: Map<*, *>,
    private val report: (Boolean) -> Unit
) : PlatformView {
    private val box = FrameLayout(context)
    private val label = TextView(context)
    private val dark = args["dark"] == true
    private val diagram = args["kind"] == "mermaid"
    private val source = args["source"] as String
    private val size = (args["size"] as Number).toInt().coerceIn(10,80)
    private var web: WebView? = null
    private var started = false
    private var settled = false
    private val timeout = Runnable { finish(false) }

    init {
        box.setBackgroundColor(if (dark) Color.rgb(23,25,31) else Color.WHITE)
        label.setTextColor(if (dark) Color.WHITE else Color.DKGRAY)
        label.text = "正在生成预览…"
        label.gravity = Gravity.CENTER
        label.textSize = 17f
        box.addView(label)
        try {
            check(source.isNotBlank() && source.length <= (if (diagram) 16384 else 4096))
            check(diagram || args["kind"] == "math")
            check(!diagram || !Regex("""%%\s*\{|^\s*---\s*$""", RegexOption.MULTILINE).containsMatchIn(source))
            val view = WebView(context)
            web = view
            view.visibility = View.INVISIBLE
            box.addView(view)
            view.settings.apply {
                allowFileAccess = false
                allowContentAccess = false
                blockNetworkLoads = true
                mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
                cacheMode = WebSettings.LOAD_NO_CACHE
                domStorageEnabled = false
                setGeolocationEnabled(false)
                javaScriptCanOpenWindowsAutomatically = false
                setSupportMultipleWindows(false)
                builtInZoomControls = true
                displayZoomControls = false
                javaScriptEnabled = true
            }
            view.setDownloadListener { _,_,_,_,_ -> finish(false) }
            view.webChromeClient = object: WebChromeClient() {
                override fun onReceivedTitle(view: WebView, title: String?) {
                    if (started && view.url == page && title in setOf("ready", "failed")) finish(title == "ready")
                }
                override fun onPermissionRequest(request: PermissionRequest) = request.deny()
                override fun onConsoleMessage(message: ConsoleMessage) = true
            }
            view.webViewClient = object: WebViewClient() {
                override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest) =
                    request.isForMainFrame || !diagram || request.url.toString() != frame
                override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse =
                    asset(request.url.toString(), request.method)
                override fun onReceivedSslError(view: WebView, handler: SslErrorHandler, error: SslError) = handler.cancel()
                override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
                    settled = false
                    finish(false)
                    return true
                }
                override fun onPageFinished(view: WebView, url: String?) {
                    if (settled || started || url != page || view.url != page) return
                    started = true
                    val value = JSONObject.quote(source)
                    view.evaluateJavascript("location.href === '$page' && typeof showReading==='function' && (showReading($value,$diagram,$dark,$size),true)") {
                        if (it != "true") finish(false)
                    }
                }
            }
            box.postDelayed(timeout, if (diagram) 15000L else 6000L)
            view.loadUrl(page)
        } catch (_: Exception) { finish(false) }
    }

    private fun asset(url: String, method: String): WebResourceResponse {
        fun denied() = WebResourceResponse("text/plain","utf-8",403,"Forbidden",emptyMap(),null)
        if (method != "GET" || !url.startsWith(origin)) return denied()
        val path = url.removePrefix(origin)
        val file = when {
            url == page || path == "render.js" -> path
            diagram && url == frame -> "frame.html"
            diagram && path in setOf("compat.js","mermaid-renderer.js","mermaid-render-frame.js","vendor/mermaid/mermaid.min.js") -> path
            !diagram && (path == "vendor/katex/katex.min.js" || path == "vendor/katex/katex.min.css" ||
                Regex("vendor/katex/fonts/KaTeX_[a-zA-Z0-9_-]+[.]woff2").matches(path)) -> path
            else -> return denied()
        }
        val type = when (file.substringAfterLast('.')) {
            "js" -> "application/javascript"
            "css" -> "text/css"
            "woff2" -> "font/woff2"
            else -> "text/html"
        }
        val common = "default-src 'none'; connect-src 'none'; base-uri 'none'; form-action 'none'; "
        val policy = common + if (url == frame)
            "sandbox allow-scripts; script-src $origin; style-src 'unsafe-inline'; frame-ancestors 'self'"
        else "script-src 'self'; style-src 'self' 'unsafe-inline'; frame-ancestors 'none'; " +
            if (diagram) "img-src data:; frame-src $frame" else "font-src 'self'"
        val headers = mapOf("Content-Security-Policy" to policy, "Cache-Control" to "no-store",
            "X-Content-Type-Options" to "nosniff", "Referrer-Policy" to "no-referrer")
        return try {
            WebResourceResponse(type,"utf-8",200,"OK",headers,box.context.assets.open("reading/$file"))
        } catch (_: Exception) { denied() }
    }

    private fun finish(success: Boolean) {
        if (settled) return
        settled = true
        box.removeCallbacks(timeout)
        if (success) {
            label.visibility = View.GONE
            web?.visibility = View.VISIBLE
        } else {
            label.visibility = View.VISIBLE
            label.text = "无法显示预览"
            release()
        }
        report(success)
    }
    private fun release() {
        web?.let { box.removeView(it); it.destroy() }
        web = null
    }
    override fun getView(): View = box
    override fun dispose() {
        settled = true
        box.removeCallbacks(timeout)
        release()
    }
}
