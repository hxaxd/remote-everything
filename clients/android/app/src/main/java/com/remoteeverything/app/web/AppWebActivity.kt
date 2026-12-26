package com.remoteeverything.app.web

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Color
import android.net.Uri
import android.os.Bundle
import android.view.View
import android.view.ViewGroup
import android.view.Gravity
import android.webkit.CookieManager
import androidx.webkit.ProfileStore
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import com.remoteeverything.core.store.WebSessionScope
import android.webkit.ClientCertRequest
import android.webkit.GeolocationPermissions
import android.webkit.PermissionRequest
import android.webkit.RenderProcessGoneDetail
import android.webkit.SslErrorHandler
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.webkit.JavascriptInterface
import android.widget.FrameLayout
import android.widget.ProgressBar
import android.widget.LinearLayout
import android.widget.TextView
import androidx.activity.ComponentActivity
import androidx.activity.OnBackPressedCallback
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.lifecycle.lifecycleScope
import com.remoteeverything.app.BuildConfig
import com.remoteeverything.app.R
import com.remoteeverything.app.i18n.LocaleHelper
import com.remoteeverything.core.api.GatewayClients
import com.remoteeverything.core.api.GatewayClientPool
import com.remoteeverything.core.api.ControlCode
import com.remoteeverything.core.api.isGatewayHost
import com.remoteeverything.app.NodesController
import com.remoteeverything.core.identity.AndroidKeyStoreIdentityVault
import com.remoteeverything.core.identity.Pkcs12
import com.remoteeverything.core.model.ServerPin
import com.remoteeverything.core.store.SettingsStore
import com.remoteeverything.core.store.WebAppPrefs
import com.remoteeverything.core.store.WebOrientation
import com.remoteeverything.core.store.WebUserAgent
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

class AppWebActivity : ComponentActivity() {
    override fun attachBaseContext(newBase: Context) {
        super.attachBaseContext(LocaleHelper.wrap(newBase))
    }

    private lateinit var web: WebView
    private lateinit var container: FrameLayout
    private lateinit var palette: WebPalette
    private var loadingView: View? = null
    private var loadingWeb: WebView? = null
    private var popupLoadingView: View? = null
    private var panel: WebPanelView? = null
    private var popup: WebView? = null
    private var material: Pkcs12.Material? = null
    private var identityOrigin: String = ""
    private var serverPin: ServerPin? = null
    private var appUrl: String = ""
    private var appKey: String = ""
    private lateinit var browserProfile: String
    private lateinit var profileCookies: CookieManager
    private var crashCount: Int = 0
    private var customView: View? = null
    private var customViewCallback: WebChromeClient.CustomViewCallback? = null
    private val fileChooser = WebFileChooser(this)
    private val permissions = WebPermissions(this, ::allowedOrigin)
    private val firstPaintScript by lazy {
        resources.openRawResource(R.raw.first_paint).bufferedReader().use { it.readText() }
    }
    private var downloads: WebDownloadBridge? = null
    private var prefs: WebAppPrefs = WebAppPrefs()
    private var webDestroyed: Boolean = false
    private var errorView: View? = null
    private var resolveJob: Job? = null
    private val vault = AndroidKeyStoreIdentityVault()
    private val pool = GatewayClientPool()
    private val routes = NodesController({ pool.deviceClient(it,vault) })
    private var launchFragment: String = ""

    private val dark: Boolean get() = intent.getBooleanExtra(ExtraDark, false)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val url = intent.getStringExtra(ExtraUrl) ?: run { finish(); return }
        identityOrigin = intent.getStringExtra(ExtraIdentityOrigin) ?: run { finish(); return }
        appKey = intent.getStringExtra(ExtraAppKey) ?: run { finish(); return }
        val pinFingerprint = intent.getStringExtra(ExtraPinFingerprint)
        val pinPublicKey = intent.getStringExtra(ExtraPinPublicKey)
        appUrl = url
        launchFragment = Uri.parse(url).encodedFragment?.let { "#$it" }.orEmpty()
        serverPin = if (pinFingerprint != null && pinPublicKey != null) {
            ServerPin(certFingerprint = pinFingerprint, publicKeyPin = pinPublicKey)
        } else null
        palette = WebPalette(dark)
        goFullscreen()
        buildUi()

        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() {
                val overlay = panel
                when {
                    customView != null -> hideVideoFullscreen()
                    overlay != null && overlay.visible -> overlay.hide()
                    popup != null -> closePopup(popup)
                    overlay != null -> overlay.show()
                    else -> finish()
                }
            }
        })

        if (!WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE)) {
            showFailure(getString(R.string.web_isolation_unavailable))
            return
        }
        lifecycleScope.launch {
            prefs = runCatching { SettingsStore(this@AppWebActivity).webAppPrefs(appKey) }.getOrDefault(WebAppPrefs())
            applyOrientation(prefs.orientation)
            panel = WebPanelView(
                host = this@AppWebActivity,
                palette = palette,
                initial = prefs,
                onOrientation = { chosen ->
                    prefs = prefs.copy(orientation = chosen)
                    applyOrientation(chosen)
                    persistPrefs()
                },
                onUserAgent = { chosen ->
                    prefs = prefs.copy(userAgent = chosen)
                    applyUserAgent(chosen, reload = true)
                    persistPrefs()
                },
                onRefresh = { reloadPage() },
                onExit = { finish() },
            )
            panel?.let { container.addView(it.root, matchParent()) }
            reloadPage()
        }
    }

    private fun goFullscreen() {
        WindowCompat.setDecorFitsSystemWindows(window, false)
        window.attributes = window.attributes.apply {
            layoutInDisplayCutoutMode = android.view.WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
        }
        hideSystemBars()
    }

    private fun hideSystemBars() {
        WindowInsetsControllerCompat(window, window.decorView).apply {
            systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            hide(WindowInsetsCompat.Type.systemBars())
        }
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) hideSystemBars()
    }

    override fun onConfigurationChanged(newConfig: android.content.res.Configuration) {
        super.onConfigurationChanged(newConfig)
        // Rotating keeps this activity alive without a new focus event.
        hideSystemBars()
    }

    private fun buildUi() {
        container = FrameLayout(this).apply { setBackgroundColor(palette.background) }
        showLoading()
        ViewCompat.setOnApplyWindowInsetsListener(container) { view, insets ->
            view.setPadding(0, 0, 0, insets.getInsets(WindowInsetsCompat.Type.ime()).bottom)
            insets
        }
        setContentView(container)
    }

    private fun matchParent(): FrameLayout.LayoutParams =
        FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)

    private fun loadingSurface(): View = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        gravity = Gravity.CENTER
        setBackgroundColor(palette.background)
        isClickable = true
        addView(ProgressBar(this@AppWebActivity).apply {
            indeterminateTintList = android.content.res.ColorStateList.valueOf(palette.accent)
        }, LinearLayout.LayoutParams(dp(36), dp(36)))
        addView(TextView(this@AppWebActivity).apply {
            setText(R.string.web_loading)
            setTextColor(palette.secondary)
            textSize = 16f
            gravity = Gravity.CENTER
        }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
            topMargin = dp(16)
        })
    }

    private fun showLoading() {
        loadingWeb = null
        if (loadingView == null) {
            loadingView = loadingSurface().also { container.addView(it, matchParent()) }
        }
        loadingView?.bringToFront()
        panel?.root?.bringToFront()
    }

    private fun revealContent(view: WebView?) {
        if (view == null || (view !== loadingWeb && view !== popup)) return
        // The navigation callback alone does not guarantee that its pixels are drawable.
        view.postVisualStateCallback(0, object : WebView.VisualStateCallback() {
            override fun onComplete(requestId: Long) {
                if (view === loadingWeb && !webDestroyed && errorView == null) {
                    loadingView?.let { container.removeView(it) }
                    loadingView = null
                    loadingWeb = null
                } else if (view === popup) {
                    popupLoadingView?.let { container.removeView(it) }
                    popupLoadingView = null
                }
            }
        })
    }

    private fun observeFirstPaint(view: WebView?) {
        if (view == null || (view !== loadingWeb && view !== popup)) return
        view.evaluateJavascript(firstPaintScript, null)
    }

    private fun persistPrefs() {
        val chosen = prefs
        lifecycleScope.launch {
            withContext(NonCancellable) {
                runCatching { SettingsStore(this@AppWebActivity).setWebAppPrefs(appKey, chosen) }
            }
        }
    }

    private fun applyOrientation(orientation: WebOrientation) {
        requestedOrientation = when (orientation) {
            WebOrientation.SYSTEM -> android.content.pm.ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
            WebOrientation.PORTRAIT -> android.content.pm.ActivityInfo.SCREEN_ORIENTATION_SENSOR_PORTRAIT
            WebOrientation.LANDSCAPE -> android.content.pm.ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
        }
    }

    private fun applyUserAgent(mode: WebUserAgent, reload: Boolean) {
        val mobile = WebSettings.getDefaultUserAgent(this)
        val agent = when (mode) {
            WebUserAgent.MOBILE -> mobile
            WebUserAgent.DESKTOP -> desktopUserAgent(mobile)
        }
        if (::web.isInitialized && !webDestroyed) {
            web.settings.userAgentString = agent
            if (reload) reloadPage()
        }
    }

    // reload() would reuse the previous identity’s request headers.
    private fun reloadPage() {
        resolvePage(manual = true)
    }

    private fun resolvePage(manual: Boolean) {
        resolveJob?.cancel()
        if (manual) crashCount = 0
        cancelPageRequests()
        closePopup(popup)
        showLoading()
        resolveJob = lifecycleScope.launch {
            try {
                val repository = SettingsStore(this@AppWebActivity)
                val ids = appKey.split('/')
                require(ids.size == 2)
                val identities = repository.currentIdentities()
                val node = routes.refresh(identities,"web").firstOrNull { it.id == ids[0] }
                    ?: error("node is unavailable")
                val target = withWebResolutionTimeout {
                    while (true) {
                        var starting = false
                        for (path in routes.pathsFor(node,"web")) {
                            val identity = repository.currentIdentities().firstOrNull { it.origin == path.origin } ?: continue
                            val client = pool.deviceClient(identity,vault) ?: continue
                            try {
                                val status = client.status(ids[0],ids[1])
                                if (repository.currentIdentities().none { it == identity }) continue
                                if (status.code == ControlCode.STARTING) { starting = true; break }
                                if (status.code != ControlCode.READY) continue
                                val next = client.open(ids[0],ids[1])
                                if (repository.currentIdentities().none { it == identity }) continue
                                return@withWebResolutionTimeout next to identity
                            } catch (error: CancellationException) { throw error }
                            catch (_: Exception) { routes.markPath(node.id,path.origin,false) }
                        }
                        if (!starting) error("application is unavailable")
                        delay(1000)
                    }
                    @Suppress("UNREACHABLE_CODE")
                    error("unreachable")
                }
                destroyMainWeb()
                identityOrigin = target.second.origin
                serverPin = target.second.serverPin
                material = vault.load(target.second.credentialRef) ?: error("identity is unavailable")
                appUrl = target.first + launchFragment
                browserProfile = WebSessionScope.profileName(identityOrigin,appKey)
                profileCookies = ProfileStore.getInstance().getOrCreateProfile(browserProfile).cookieManager
                val origin = identityOrigin
                val credential = material
                val pin = serverPin
                downloads = WebDownloadBridge(context = this@AppWebActivity,gatewayOrigin = origin,cookieManager = profileCookies,
                    clientProvider = { credential?.let { GatewayClients.rawTransport(origin,it,pin) } })
                errorView?.let { container.removeView(it) }; errorView = null
                panel?.let { container.removeView(it.root) }
                createWebView()
                panel?.let { container.addView(it.root,matchParent()) }
                applyOrientation(prefs.orientation)
                web.loadUrl(appUrl)
            } catch (error: CancellationException) { throw error }
            catch (_: Exception) { showFailure(getString(R.string.web_load_failed)) }
        }
    }

    private fun desktopUserAgent(mobile: String): String {
        val engine = Regex("""AppleWebKit/[\d.]+""").find(mobile)?.value ?: "AppleWebKit/537.36"
        val chrome = Regex("""Chrome/[\d.]+""").find(mobile)?.value
            ?: return mobile.replace("Mobile ", "")
        return "Mozilla/5.0 (X11; Linux x86_64) $engine (KHTML, like Gecko) $chrome Safari/537.36"
    }

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density).toInt()

    @Suppress("SetJavaScriptEnabled")
    private fun createWebView() {
        val view = newWebView()
        web = view
        webDestroyed = false
        loadingWeb = view
        container.addView(view, 0, matchParent())
    }

    private fun newWebView(): WebView {
        val view = WebView(this)
        WebViewCompat.setProfile(view, browserProfile)
        view.setBackgroundColor(Color.WHITE)
        view.addJavascriptInterface(object {
            @JavascriptInterface
            fun painted() { runOnUiThread { revealContent(view) } }
        }, "RemoteEverythingPaint")
        view.settings.apply {
            javaScriptEnabled = true
            allowFileAccess = false
            allowContentAccess = false
            domStorageEnabled = true
            mediaPlaybackRequiresUserGesture = false
            useWideViewPort = true
            loadWithOverviewMode = true
            mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
            setSupportMultipleWindows(true)
            javaScriptCanOpenWindowsAutomatically = true
            userAgentString = if (prefs.userAgent == WebUserAgent.DESKTOP) desktopUserAgent(WebSettings.getDefaultUserAgent(this@AppWebActivity)) else WebSettings.getDefaultUserAgent(this@AppWebActivity)
        }
        if (BuildConfig.DEBUG) {
            WebView.setWebContentsDebuggingEnabled(true)
        }
        view.webViewClient = GatewayWebViewClient()
        view.webChromeClient = GatewayChromeClient()
        view.setDownloadListener { url, userAgent, contentDisposition, mimetype, _ ->
            permissions.requestDownloadNotifications()
            downloads?.onDownload(view, url, userAgent, contentDisposition, mimetype)
        }
        downloads?.let { view.addJavascriptInterface(it.blobBridge, "RemoteEverythingBlob") }
        return view
    }

    private fun allowedHost(host: String): Boolean =
        isGatewayHost(identityOrigin, host)

    private fun allowedOrigin(origin: String): Boolean = Uri.parse(origin).let { it.scheme == "https" && allowedHost(it.host.orEmpty()) }

    private fun cancelPageRequests() {
        fileChooser.cancel()
        permissions.cancel()
    }

    private inner class GatewayChromeClient : WebChromeClient() {
        override fun onCreateWindow(view: WebView, isDialog: Boolean, isUserGesture: Boolean, resultMsg: android.os.Message): Boolean {
            if (popup != null) return false
            val created = newWebView()
            created.layoutParams = matchParent()
            container.addView(created)
            popup = created
            popupLoadingView = loadingSurface().also { container.addView(it, matchParent()) }
            val transport = resultMsg.obj as WebView.WebViewTransport
            transport.webView = created
            resultMsg.sendToTarget()
            return true
        }

        override fun onCloseWindow(window: WebView) {
            closePopup(window)
        }

        override fun onShowFileChooser(
            view: WebView,
            callback: android.webkit.ValueCallback<Array<Uri>>,
            params: FileChooserParams,
        ): Boolean = fileChooser.show(params, callback)

        override fun onPermissionRequest(request: PermissionRequest) = permissions.requestMedia(request)

        override fun onPermissionRequestCanceled(request: PermissionRequest) = permissions.cancelMedia(request)

        override fun onGeolocationPermissionsShowPrompt(origin: String?, callback: GeolocationPermissions.Callback?) {
            if (origin != null && callback != null) permissions.requestLocation(origin, callback)
        }
        override fun onShowCustomView(view: View, callback: CustomViewCallback) {
            if (customView != null) {
                callback.onCustomViewHidden()
                return
            }
            customView = view
            customViewCallback = callback
            panel?.hide()
            container.addView(view, matchParent())
            hideSystemBars()
        }

        override fun onHideCustomView() {
            hideVideoFullscreen()
        }
    }

    private fun hideVideoFullscreen(notify: Boolean = true) {
        val view = customView ?: return
        container.removeView(view)
        customView = null
        val callback = customViewCallback
        customViewCallback = null
        // The callback belongs to the old page and must not run after its renderer exits.
        if (notify) callback?.onCustomViewHidden()
    }

    private fun closePopup(window: WebView?) {
        if (window != null && window === popup) {
            cancelPageRequests()
            container.removeView(window)
            popupLoadingView?.let { container.removeView(it) }
            popupLoadingView = null
            window.destroy()
            popup = null
        }
    }

    // WebView.destroy() requires a detached view.
    private fun destroyMainWeb() {
        cancelPageRequests()
        if (webDestroyed || !::web.isInitialized) return
        container.removeView(web)
        web.destroy()
        webDestroyed = true
    }

    private inner class GatewayWebViewClient : WebViewClient() {
        override fun onPageStarted(view: WebView?, url: String?, favicon: Bitmap?) {
            cancelPageRequests()
            super.onPageStarted(view, url, favicon)
        }

        override fun onPageCommitVisible(view: WebView?, url: String?) {
            super.onPageCommitVisible(view, url)
            observeFirstPaint(view)
        }

        override fun onPageFinished(view: WebView?, url: String?) {
            super.onPageFinished(view, url)
            observeFirstPaint(view)
        }

        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
            if (!request.isForMainFrame) return false
            if (view === popup && request.url.scheme in listOf("https","about","blob","data")) return false
            val host = request.url.host.orEmpty()
            if (request.url.scheme == "https" && allowedHost(host)) return false
            runCatching { startActivity(Intent(Intent.ACTION_VIEW, request.url)) }
            return true
        }

        override fun onReceivedError(view: WebView?, request: WebResourceRequest?, error: WebResourceError?) {
            super.onReceivedError(view, request, error)
            if (request?.isForMainFrame == true && errorView == null) {
                if (view === popup) closePopup(view) else showFailure(getString(R.string.web_load_failed))
            }
        }

        override fun onReceivedClientCertRequest(view: WebView, request: ClientCertRequest) {
            certHandler.handle(request)
        }

        override fun onReceivedSslError(view: WebView, handler: SslErrorHandler, error: android.net.http.SslError) {
            pinningClient.handleSslError(
                handler = handler,
                error = error,
                onSuccess = {},
                onFailure = { if (view === popup) closePopup(view) else showFailure(getString(R.string.web_load_failed)) }
            )
        }

        override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
            // A shared renderer reports each affected view separately. Only recreate the main view.
            when {
                view === popup -> {
                    hideVideoFullscreen(notify = false)
                    closePopup(view)
                }
                ::web.isInitialized && view === web -> {
                    crashCount += 1
                    hideVideoFullscreen(notify = false)
                    destroyMainWeb()
                    if (crashCount <= 2) {
                        resolvePage(manual = false)
                    } else {
                        showFailure(getString(R.string.web_load_failed))
                    }
                }
            }
            return true
        }
    }

    private val certHandler by lazy {
        WebClientCertHandler(
            materialProvider = { material },
            isAllowedHost = ::allowedHost
        )
    }

    private val pinningClient by lazy {
        WebPinningClient(
            pinProvider = { serverPin },
            isAllowedHost = ::allowedHost
        )
    }

    private fun showFailure(message: String) {
        loadingWeb = null
        loadingView?.let { container.removeView(it) }
        loadingView = null
        hideVideoFullscreen(notify = false)
        closePopup(popup)
        destroyMainWeb()
        panel?.let { container.removeView(it.root) }
        if (errorView == null) {
            val view = WebErrorView.create(
                context = this,
                message = message,
                dark = dark,
                onRetry = {
                    reloadPage()
                },
                onClose = { finish() }
            )
            errorView = view
            container.addView(view)
        }
    }

    override fun onDestroy() {
        resolveJob?.cancel()
        cancelPageRequests()
        hideVideoFullscreen(notify = false)
        closePopup(popup)
        destroyMainWeb()
        super.onDestroy()
    }

    companion object {
        private const val ExtraUrl = "url"
        private const val ExtraIdentityOrigin = "identityOrigin"
        private const val ExtraAppKey = "appKey"
        private const val ExtraPinFingerprint = "pinFingerprint"
        private const val ExtraPinPublicKey = "pinPublicKey"
        private const val ExtraDark = "dark"

        fun intent(
            context: Context,
            url: String,
            identityOrigin: String,
            appKey: String,
            serverPin: ServerPin?,
            dark: Boolean,
        ): Intent = Intent(context, AppWebActivity::class.java)
            .putExtra(ExtraUrl, url)
            .putExtra(ExtraIdentityOrigin, identityOrigin)
            .putExtra(ExtraAppKey, appKey)
            .putExtra(ExtraPinFingerprint, serverPin?.certFingerprint)
            .putExtra(ExtraPinPublicKey, serverPin?.publicKeyPin)
            .putExtra(ExtraDark, dark)
    }
}
