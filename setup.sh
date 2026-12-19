#!/usr/bin/env bash
set -e
mkdir -p app/src/main/kotlin/com/toingauth app/src/main/res/values app/src/main/res/layout app/src/main/res/xml app/src/main/assets app/libs .github/workflows

cat > settings.gradle.kts <<'EOS'
pluginManagement { repositories { google(); mavenCentral(); gradlePluginPortal() } }
dependencyResolutionManagement {
    repositories {
        google()
        mavenCentral()
        maven("https://api.xposed.info/")
        maven("https://artifactory.appodeal.com/appodeal-public/")
    }
}
rootProject.name = "toing-auth"
include(":app")
EOS

cat > build.gradle.kts <<'EOS'
plugins {
    id("com.android.application") version "8.5.2" apply false
    id("org.jetbrains.kotlin.android") version "2.0.20" apply false
}
EOS

cat > gradle.properties <<'EOS'
org.gradle.jvmargs=-Xmx2048m
android.useAndroidX=true
kotlin.code.style=official
EOS

cat > .gitignore <<'EOS'
*.iml
.gradle/
local.properties
.idea/
build/
captures/
app/libs/*.jar
EOS

cat > app/build.gradle.kts <<'EOS'
plugins { id("com.android.application"); id("org.jetbrains.kotlin.android") }

android {
    namespace = "com.toingauth"
    compileSdk = 34
    defaultConfig {
        applicationId = "com.toingauth"
        minSdk = 26
        targetSdk = 34
        versionCode = 1
        versionName = "1.0"
    }
    buildFeatures { viewBinding = true }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
    buildTypes { debug { isMinifyEnabled = false } }
    sourceSets["main"].java.srcDirs("src/main/kotlin")
}

dependencies {
    // Xposed API is compileOnly: the runtime supplies these classes.
    // Prefer a locally staged jar, fall back to the maven repo.
    val xposedApi = file("libs/XposedBridge-api-82.jar")
    if (xposedApi.exists()) compileOnly(files(xposedApi))
    else compileOnly("de.robv.android.xposed:api:82")

    implementation("androidx.core:core-ktx:1.13.1")
    implementation("androidx.appcompat:appcompat:1.7.0")
    implementation("androidx.recyclerview:recyclerview:1.3.2")
    implementation("com.google.android.material:material:1.12.0")
}
EOS

cat > app/src/main/AndroidManifest.xml <<'EOS'
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android">
    <uses-permission android:name="android.permission.INTERNET" />

    <application
        android:allowBackup="false"
        android:label="toing Auth"
        android:supportsRtl="true"
        android:theme="@style/Theme.Material3.DayNight.NoActionBar">

        <meta-data android:name="xposedmodule" android:value="true" />
        <meta-data android:name="xposeddescription"
            android:value="Dumps logged-in toing account data from each clone" />
        <meta-data android:name="xposedminversion" android:value="93" />
        <meta-data android:name="xposedscope" android:resource="@array/xposed_scope" />

        <activity android:name=".MainActivity" android:exported="true">
            <intent-filter>
                <action android:name="android.intent.action.MAIN" />
                <category android:name="android.intent.category.LAUNCHER" />
            </intent-filter>
        </activity>

        <service
            android:name=".ToingWatchService"
            android:exported="true"
            android:permission="android.permission.BIND_ACCESSIBILITY_SERVICE">
            <intent-filter>
                <action android:name="android.accessibilityservice.AccessibilityService" />
            </intent-filter>
            <meta-data
                android:name="android.accessibilityservice"
                android:resource="@xml/accessibility_service" />
        </service>

        <provider
            android:name=".ToingAuthProvider"
            android:authorities="com.toingauth.provider"
            android:exported="true" />
    </application>
</manifest>
EOS

printf 'com.toingauth.HookEntry\n' > app/src/main/assets/xposed_init

cat > app/src/main/res/values/arrays.xml <<'EOS'
<?xml version="1.0" encoding="utf-8"?>
<resources>
    <string-array name="xposed_scope">
        <item>in.swiggy.android.toing</item>
    </string-array>
</resources>
EOS

cat > app/src/main/res/values/strings.xml <<'EOS'
<?xml version="1.0" encoding="utf-8"?>
<resources>
    <string name="a11y_desc">Reads the account details shown on screen in toing and saves them per clone.</string>
</resources>
EOS

cat > app/src/main/res/xml/accessibility_service.xml <<'EOS'
<?xml version="1.0" encoding="utf-8"?>
<accessibility-service xmlns:android="http://schemas.android.com/apk/res/android"
    android:accessibilityEventTypes="typeWindowContentChanged|typeWindowStateChanged|typeViewTextChanged"
    android:accessibilityFeedbackType="feedbackGeneric"
    android:accessibilityFlags="flagIncludeNotImportantViews|flagReportViewIds"
    android:canRetrieveWindowContent="true"
    android:notificationTimeout="200"
    android:description="@string/a11y_desc"
    android:packageNames="in.swiggy.android.toing" />
EOS

cat > app/src/main/kotlin/com/toingauth/HookEntry.kt <<'EOS'
package com.toingauth

import android.app.Application
import android.content.Context
import de.robv.android.xposed.IXposedHookLoadPackage
import de.robv.android.xposed.XC_MethodHook
import de.robv.android.xposed.XposedBridge
import de.robv.android.xposed.XposedHelpers
import de.robv.android.xposed.callbacks.XC_LoadPackage

class HookEntry : IXposedHookLoadPackage {

    override fun handleLoadPackage(lpparam: XC_LoadPackage.LoadPackageParam) {
        if (lpparam.packageName != TARGET) return
        XposedBridge.log("[toingAuth] loaded into ${lpparam.processName}")
        try {
            XposedHelpers.findAndHookMethod(
                Application::class.java, "onCreate", object : XC_MethodHook() {
                    override fun afterHookedMethod(p: MethodHookParam) {
                        install(p.thisObject as Context, lpparam.classLoader)
                    }
                })
        } catch (t: Throwable) {
            XposedBridge.log(t)
        }
    }

    private fun install(ctx: Context, cl: ClassLoader) {
        val bag = Capture(CloneId.of(ctx))
        hookPrefs(cl, bag)
        hookOkHttp(cl, bag)
        hookFirebase(cl, bag)
    }

    private fun hookPrefs(cl: ClassLoader, bag: Capture) {
        try {
            XposedHelpers.findAndHookMethod(
                "android.app.SharedPreferencesImpl", cl, "getString",
                String::class.java, String::class.java,
                object : XC_MethodHook() {
                    override fun afterHookedMethod(p: MethodHookParam) {
                        val key = p.args[0] as? String ?: return
                        val v = p.result as? String ?: return
                        if (KEY_RX.containsMatchIn(key) && v.length in 6..4096) bag.put(key, v)
                    }
                })
        } catch (t: Throwable) {
            XposedBridge.log(t)
        }
    }

    private fun hookOkHttp(cl: ClassLoader, bag: Capture) {
        try {
            val cls = XposedHelpers.findClass("okhttp3.Request", cl)
            XposedHelpers.findAndHookMethod(cls, "newBuilder", object : XC_MethodHook() {
                override fun afterHookedMethod(p: MethodHookParam) {
                    val url = XposedHelpers.callMethod(p.thisObject, "url").toString()
                    if (!HOST_RX.containsMatchIn(url)) return
                    val hdrs = XposedHelpers.callMethod(p.thisObject, "headers") ?: return
                    val auth = XposedHelpers.callMethod(hdrs, "get", "Authorization") as? String ?: return
                    if (auth.length > 8) bag.put("authorization", auth.substringAfter(' '))
                }
            })
        } catch (t: Throwable) {
            XposedBridge.log(t)
        }
    }

    private fun hookFirebase(cl: ClassLoader, bag: Capture) {
        try {
            val cls = XposedHelpers.findClass("com.google.firebase.auth.FirebaseUser", cl)
            XposedHelpers.findAndHookMethod(cls, "getUid", object : XC_MethodHook() {
                override fun afterHookedMethod(p: MethodHookParam) {
                    (p.result as? String)?.let { bag.put("firebase_uid", it) }
                }
            })
            XposedHelpers.findAndHookMethod(cls, "getPhoneNumber", object : XC_MethodHook() {
                override fun afterHookedMethod(p: MethodHookParam) {
                    (p.result as? String)?.let { bag.put("phone", it) }
                }
            })
        } catch (t: Throwable) {
            XposedBridge.log(t)
        }
    }

    companion object {
        const val TARGET = "in.swiggy.android.toing"
        val KEY_RX = Regex(
            "(?i)(access_?token|refresh_?token|id_?token|auth|session|jwt|" +
            "user_?id|userId|uid|mobile|phone|device_?id|cart_?token)"
        )
        val HOST_RX = Regex("(?i)(toing|swiggy)")
    }
}
EOS

cat > app/src/main/kotlin/com/toingauth/CloneId.kt <<'EOS'
package com.toingauth

import android.content.Context
import java.security.MessageDigest

/** Clone identity from the data dir: every clone shares one package name. */
object CloneId {
    fun of(ctx: Context): String {
        val dir = ctx.dataDir?.absolutePath
            ?: ctx.filesDir?.parentFile?.absolutePath
            ?: "unknown"
        val idx = Regex("""/(?:virtual|users|clones|user)/?(\d+)/""")
            .find(dir)?.groupValues?.get(1)
        return if (idx != null) "c$idx-" + sha(dir) else "m-" + sha(dir)
    }

    fun sha(s: String): String = MessageDigest.getInstance("SHA-1")
        .digest(s.toByteArray())
        .joinToString("") { "%02x".format(it) }
        .take(8)
}
EOS

cat > app/src/main/kotlin/com/toingauth/Capture.kt <<'EOS'
package com.toingauth

import android.os.Handler
import android.os.Looper
import org.json.JSONObject
import java.util.concurrent.ConcurrentHashMap

/** Collects fields for one clone, emits 1500 ms after the last write. */
class Capture(private val cloneId: String) {
    private val map = ConcurrentHashMap<String, String>()
    private val handler = Handler(Looper.getMainLooper())
    private var pending: Runnable? = null

    fun put(k: String, v: String) {
        if (map[k] == v) return
        map[k] = v
        pending?.let(handler::removeCallbacks)
        pending = Runnable { emit() }.also { handler.postDelayed(it, 1500) }
    }

    private fun emit() {
        if (map.isEmpty()) return
        val out = JSONObject()
            .put("clone", cloneId)
            .put("package", HookEntry.TARGET)
            .put("source", "hook")
            .put("capturedAt", System.currentTimeMillis())
        val fields = JSONObject()
        map.forEach { (k, v) -> fields.put(k, v) }
        out.put("captured", fields)
        Bridge.push(out.toString())
    }
}
EOS

cat > app/src/main/kotlin/com/toingauth/Bridge.kt <<'EOS'
package com.toingauth

import android.app.AndroidAppHelper
import android.net.Uri
import de.robv.android.xposed.XposedBridge

object Bridge {
    private val URI: Uri = Uri.parse("content://com.toingauth.provider")

    fun push(json: String) {
        val ctx = AndroidAppHelper.currentApplication() ?: return
        try {
            ctx.contentResolver.call(URI, "capture", json, null)
        } catch (t: Throwable) {
            XposedBridge.log("[toingAuth] bridge: ${t.message}")
        }
    }
}
EOS

cat > app/src/main/kotlin/com/toingauth/ToingWatchService.kt <<'EOS'
package com.toingauth

import android.accessibilityservice.AccessibilityService
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import org.json.JSONObject

/**
 * No-root capture path: reads the account details shown on screen in toing
 * and stores them per clone. Runs only while toing is in front.
 */
class ToingWatchService : AccessibilityService() {

    private var lastKey = ""
    private var lastAt = 0L

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        if (event?.packageName?.toString() != HookEntry.TARGET) return
        val root = rootInActiveWindow ?: return

        val sb = StringBuilder()
        collect(root, sb, 0)
        val screen = sb.toString()
        if (screen.length < 5) return

        val phone = PHONE.find(screen)?.groupValues?.get(1) ?: return
        val now = System.currentTimeMillis()
        if (phone == lastKey && now - lastAt < 3000) return
        lastKey = phone
        lastAt = now

        val fields = JSONObject().put("phone", phone)
        UID.find(screen)?.groupValues?.get(1)?.let { fields.put("user_id", it) }
        NAME.find(screen)?.groupValues?.get(1)?.trim()
            ?.takeIf { it.length in 2..40 }?.let { fields.put("name", it) }
        fields.put("screen_excerpt", screen.take(500))

        val record = JSONObject()
            .put("clone", "p-" + CloneId.sha(phone))
            .put("package", HookEntry.TARGET)
            .put("source", "accessibility")
            .put("capturedAt", now)
            .put("captured", fields)

        runCatching { Store.write(applicationContext, record.toString()) }
    }

    private fun collect(node: AccessibilityNodeInfo?, sb: StringBuilder, depth: Int) {
        if (node == null || depth > 25) return
        node.text?.toString()?.takeIf { it.isNotBlank() }?.let { sb.append(it).append('\n') }
        node.contentDescription?.toString()?.takeIf { it.isNotBlank() }?.let { sb.append(it).append('\n') }
        for (i in 0 until node.childCount) collect(node.getChild(i), sb, depth + 1)
    }

    override fun onInterrupt() {}

    companion object {
        val PHONE = Regex("""(?:\+?91[\s-]?)?([6-9]\d{9})\b""")
        val UID = Regex("""(?i)(?:user\s*id|uid|customer\s*id|account\s*id)\D{0,4}(\d{4,12})""")
        val NAME = Regex("""(?m)^([A-Z][a-zA-Z .]{2,30})$""")
    }
}
EOS

cat > app/src/main/kotlin/com/toingauth/Store.kt <<'EOS'
package com.toingauth

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

object Store {

    private fun dir(c: Context) = File(c.filesDir, "captures").apply { mkdirs() }

    fun write(c: Context, json: String) {
        val incoming = JSONObject(json)
        val id = incoming.optString("clone", "unknown")
        val target = File(dir(c), "$id.json")
        val record = if (target.exists()) {
            val old = JSONObject(target.readText())
            val merged = old.optJSONObject("captured") ?: JSONObject()
            incoming.optJSONObject("captured")?.keys()?.forEach { k ->
                merged.put(k, incoming.getJSONObject("captured").get(k))
            }
            old.put("captured", merged)
                .put("capturedAt", incoming.optLong("capturedAt"))
                .put("source", incoming.optString("source", old.optString("source")))
        } else incoming
        target.writeText(record.toString(2))
    }

    fun list(c: Context): List<JSONObject> =
        dir(c).listFiles()
            ?.filter { it.extension == "json" }
            ?.mapNotNull { runCatching { JSONObject(it.readText()) }.getOrNull() }
            ?.sortedByDescending { it.optLong("capturedAt") }
            ?: emptyList()

    fun clear(c: Context) { dir(c).listFiles()?.forEach { it.delete() } }

    fun bundle(c: Context): String {
        val arr = JSONArray()
        list(c).forEach { arr.put(it) }
        return JSONObject()
            .put("exported", System.currentTimeMillis())
            .put("count", arr.length())
            .put("clones", arr)
            .toString(2)
    }
}
EOS

cat > app/src/main/kotlin/com/toingauth/Probe.kt <<'EOS'
package com.toingauth

import android.util.Base64
import org.json.JSONObject

enum class Status { ACTIVE, EXPIRED, UNKNOWN }

object Probe {
    fun statusOf(o: JSONObject): Status {
        val cap = o.optJSONObject("captured") ?: return Status.UNKNOWN
        val tok = cap.optString("access_token")
            .ifEmpty { cap.optString("authorization") }
            .ifEmpty { cap.optString("id_token") }
        if (tok.isEmpty()) {
            return if (cap.optString("phone").isNotEmpty()) Status.ACTIVE else Status.UNKNOWN
        }
        val exp = jwtExp(tok) ?: return Status.ACTIVE
        return if (exp * 1000 > System.currentTimeMillis()) Status.ACTIVE else Status.EXPIRED
    }

    private fun jwtExp(tok: String): Long? = runCatching {
        val payload = tok.split('.').getOrNull(1) ?: return null
        val raw = Base64.decode(payload, Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP)
        JSONObject(String(raw)).optLong("exp").takeIf { it > 0 }
    }.getOrNull()
}
EOS

cat > app/src/main/kotlin/com/toingauth/ToingAuthProvider.kt <<'EOS'
package com.toingauth

import android.content.ContentProvider
import android.content.ContentValues
import android.database.Cursor
import android.net.Uri
import android.os.Bundle

class ToingAuthProvider : ContentProvider() {

    override fun onCreate() = true

    override fun call(method: String, arg: String?, extras: Bundle?): Bundle? {
        if (method == "capture" && arg != null) {
            runCatching { Store.write(requireNotNull(context), arg) }
        }
        return Bundle.EMPTY
    }

    override fun query(
        u: Uri, p: Array<out String>?, s: String?, a: Array<out String>?, o: String?
    ): Cursor? = null

    override fun getType(u: Uri): String? = null
    override fun insert(u: Uri, v: ContentValues?): Uri? = null
    override fun delete(u: Uri, s: String?, a: Array<out String>?) = 0
    override fun update(u: Uri, v: ContentValues?, s: String?, a: Array<out String>?) = 0
}
EOS

cat > app/src/main/kotlin/com/toingauth/MainActivity.kt <<'EOS'
package com.toingauth

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.provider.Settings
import android.text.Editable
import android.text.TextWatcher
import android.view.LayoutInflater
import android.view.ViewGroup
import android.widget.Toast
import androidx.appcompat.app.AppCompatActivity
import androidx.recyclerview.widget.LinearLayoutManager
import androidx.recyclerview.widget.RecyclerView
import com.toingauth.databinding.ActivityMainBinding
import com.toingauth.databinding.ItemCloneBinding
import org.json.JSONObject
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

class MainActivity : AppCompatActivity() {

    private lateinit var b: ActivityMainBinding
    private val adapter = Adapter()
    private var all: List<JSONObject> = emptyList()

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        b = ActivityMainBinding.inflate(layoutInflater)
        setContentView(b.root)

        b.list.layoutManager = LinearLayoutManager(this)
        b.list.adapter = adapter
        b.refresh.setOnClickListener { reload() }
        b.enable.setOnClickListener {
            startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
        }

        b.search.addTextChangedListener(object : TextWatcher {
            override fun afterTextChanged(e: Editable) = filter(e.toString())
            override fun beforeTextChanged(c: CharSequence?, a: Int, bb: Int, cc: Int) {}
            override fun onTextChanged(c: CharSequence?, a: Int, bb: Int, cc: Int) {}
        })

        b.export.setOnClickListener {
            if (all.isEmpty()) return@setOnClickListener
            val dir = getExternalFilesDir(null) ?: filesDir
            val f = File(dir, "toing-auth-${System.currentTimeMillis()}.json")
            f.writeText(Store.bundle(this))
            Toast.makeText(this, "Saved to ${f.parentFile}", Toast.LENGTH_LONG).show()
        }

        b.clear.setOnClickListener { Store.clear(this); reload() }
    }

    override fun onResume() { super.onResume(); paintMode(); reload() }

    private fun paintMode() {
        val on = serviceEnabled()
        b.mode.text = if (on)
            "Service is on. Open a clone and log in — the card appears by itself."
        else
            "Service is off. Tap Enable service and switch on toing Auth."
        b.enable.visibility = if (on) android.view.View.GONE else android.view.View.VISIBLE
    }

    private fun serviceEnabled(): Boolean {
        val flat = Settings.Secure.getString(contentResolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES) ?: return false
        return flat.contains(packageName, true)
    }

    private fun reload() { all = Store.list(this); filter(b.search.text.toString()) }

    private fun filter(q: String) {
        val shown = all.filter { q.isBlank() || it.toString().contains(q, true) }
        b.count.text = "${shown.size} clone${if (shown.size == 1) "" else "s"} captured"
        adapter.submit(shown)
    }

    inner class Adapter : RecyclerView.Adapter<Adapter.VH>() {
        private var data: List<JSONObject> = emptyList()

        fun submit(l: List<JSONObject>) { data = l; notifyDataSetChanged() }

        override fun onCreateViewHolder(parent: ViewGroup, vt: Int) =
            VH(ItemCloneBinding.inflate(LayoutInflater.from(parent.context), parent, false))

        override fun getItemCount() = data.size

        override fun onBindViewHolder(h: VH, pos: Int) {
            val o = data[pos]
            val cap = o.optJSONObject("captured") ?: JSONObject()
            val phone = cap.optString("phone").ifEmpty { cap.optString("mobile") }

            h.b.title.text = phone.ifEmpty { "Clone " + o.optString("clone", "?") }

            when (Probe.statusOf(o)) {
                Status.ACTIVE -> {
                    h.b.badge.text = "Active"
                    h.b.badge.setTextColor(0xFF2E7D32.toInt())
                }
                Status.EXPIRED -> {
                    h.b.badge.text = "Expired"
                    h.b.badge.setTextColor(0xFFC62828.toInt())
                }
                Status.UNKNOWN -> {
                    h.b.badge.text = "—"
                    h.b.badge.setTextColor(0xFF757575.toInt())
                }
            }

            val src = o.optString("source", "hook").let { if (it == "hook") "tokens" else "screen" }
            val stamp = SimpleDateFormat("dd MMM HH:mm", Locale.US)
                .format(Date(o.optLong("capturedAt")))
            h.b.meta.text = "$src · $stamp · ${cap.length()} fields"

            h.b.copy.setOnClickListener {
                val cm = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                cm.setPrimaryClip(ClipData.newPlainText("toing", o.toString(2)))
                Toast.makeText(this@MainActivity, "Copied", Toast.LENGTH_SHORT).show()
            }
        }

        inner class VH(val b: ItemCloneBinding) : RecyclerView.ViewHolder(b.root)
    }
}
EOS

cat > app/src/main/res/layout/activity_main.xml <<'EOS'
<?xml version="1.0" encoding="utf-8"?>
<LinearLayout xmlns:android="http://schemas.android.com/apk/res/android"
    android:orientation="vertical"
    android:padding="14dp"
    android:layout_width="match_parent"
    android:layout_height="match_parent">

    <TextView
        android:id="@+id/mode"
        android:textSize="12sp"
        android:paddingBottom="6dp"
        android:layout_width="match_parent"
        android:layout_height="wrap_content" />

    <Button
        android:id="@+id/enable"
        android:text="Enable service"
        android:layout_width="match_parent"
        android:layout_height="wrap_content" />

    <LinearLayout
        android:orientation="horizontal"
        android:gravity="center_vertical"
        android:layout_width="match_parent"
        android:layout_height="wrap_content">

        <EditText
            android:id="@+id/search"
            android:hint="Search phone or id"
            android:inputType="text"
            android:layout_weight="1"
            android:layout_width="0dp"
            android:layout_height="wrap_content" />

        <ImageButton
            android:id="@+id/refresh"
            android:src="@android:drawable/ic_popup_sync"
            android:background="?attr/selectableItemBackgroundBorderless"
            android:contentDescription="Refresh"
            android:layout_width="44dp"
            android:layout_height="44dp" />
    </LinearLayout>

    <TextView
        android:id="@+id/count"
        android:textSize="12sp"
        android:padding="4dp"
        android:layout_width="match_parent"
        android:layout_height="wrap_content" />

    <androidx.recyclerview.widget.RecyclerView
        android:id="@+id/list"
        android:layout_weight="1"
        android:layout_width="match_parent"
        android:layout_height="0dp" />

    <LinearLayout
        android:orientation="horizontal"
        android:layout_width="match_parent"
        android:layout_height="wrap_content">

        <Button
            android:id="@+id/export"
            android:text="Export all JSON"
            android:layout_weight="1"
            android:layout_width="0dp"
            android:layout_height="wrap_content" />

        <Button
            android:id="@+id/clear"
            android:text="Clear"
            android:layout_width="wrap_content"
            android:layout_height="wrap_content" />
    </LinearLayout>
</LinearLayout>
EOS

cat > app/src/main/res/layout/item_clone.xml <<'EOS'
<?xml version="1.0" encoding="utf-8"?>
<LinearLayout xmlns:android="http://schemas.android.com/apk/res/android"
    android:orientation="vertical"
    android:padding="12dp"
    android:layout_marginBottom="8dp"
    android:background="?attr/colorSurfaceVariant"
    android:layout_width="match_parent"
    android:layout_height="wrap_content">

    <LinearLayout
        android:orientation="horizontal"
        android:gravity="center_vertical"
        android:layout_width="match_parent"
        android:layout_height="wrap_content">

        <TextView
            android:id="@+id/title"
            android:textStyle="bold"
            android:textSize="14sp"
            android:layout_weight="1"
            android:layout_width="0dp"
            android:layout_height="wrap_content" />

        <TextView
            android:id="@+id/badge"
            android:textSize="10sp"
            android:padding="4dp"
            android:layout_width="wrap_content"
            android:layout_height="wrap_content" />

        <Button
            android:id="@+id/copy"
            android:text="Copy"
            android:textSize="11sp"
            android:layout_width="wrap_content"
            android:layout_height="wrap_content" />
    </LinearLayout>

    <TextView
        android:id="@+id/meta"
        android:textSize="11sp"
        android:fontFamily="monospace"
        android:paddingTop="4dp"
        android:layout_width="match_parent"
        android:layout_height="wrap_content" />
</LinearLayout>
EOS

echo "project written"
