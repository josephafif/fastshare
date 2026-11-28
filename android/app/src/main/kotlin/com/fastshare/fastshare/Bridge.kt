package com.fastshare.fastshare

import android.app.Activity
import android.app.DownloadManager
import android.content.ActivityNotFoundException
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.provider.Settings
import android.webkit.MimeTypeMap
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger

/**
 * Kopplingen mellan Flutter-koden och Android: läser delade filer, sparar
 * mottagna filer i Hämtade filer och öppnar filer.
 */
class Bridge(private val activity: Activity, engine: FlutterEngine) {
    private val context: Context = activity.applicationContext
    private val main = Handler(Looper.getMainLooper())
    private val describer = Executors.newSingleThreadExecutor()
    private val messenger = engine.dartExecutor.binaryMessenger
    private val ui = MethodChannel(messenger, "fastshare/ui")
    private val io = MethodChannel(
        messenger,
        "fastshare/io",
        StandardMethodCodec.INSTANCE,
        messenger.makeBackgroundTaskQueue(),
    )

    private val readers = ConcurrentHashMap<Int, Reader>()
    private val writers = ConcurrentHashMap<Int, Writer>()
    private val nextId = AtomicInteger(1)
    private var pendingPick: MethodChannel.Result? = null
    private var multicastLock: WifiManager.MulticastLock? = null

    init {
        ui.setMethodCallHandler { call, result -> onUiCall(call, result) }
        io.setMethodCallHandler { call, result -> onIoCall(call, result) }
    }

    fun dispose() {
        ui.setMethodCallHandler(null)
        io.setMethodCallHandler(null)
        releaseMulticast()
        readers.values.forEach { it.close() }
        readers.clear()
        writers.values.forEach { it.abort() }
        writers.clear()
        describer.shutdown()
    }

    fun notifyNewShare() {
        ui.invokeMethod("newShare", null)
    }

    // ---------------------------------------------------------------- UI --

    private fun onUiCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "deviceName" -> result.success(deviceName())
                "sdkInt" -> result.success(Build.VERSION.SDK_INT)
                "acquireMulticast" -> {
                    acquireMulticast()
                    result.success(true)
                }
                "releaseMulticast" -> {
                    releaseMulticast()
                    result.success(true)
                }
                "pickFiles" -> pickFiles(result)
                "openUri" -> result.success(
                    openUri(call.argument<String>("uri")!!, call.argument<String>("mime")),
                )
                "openDownloads" -> {
                    result.success(startSafely(Intent(DownloadManager.ACTION_VIEW_DOWNLOADS)))
                }
                "openUrl" -> {
                    val intent = Intent(Intent.ACTION_VIEW, Uri.parse(call.argument<String>("url")!!))
                    result.success(startSafely(intent))
                }
                "finish" -> {
                    activity.finish()
                    result.success(true)
                }
                "moveToBack" -> result.success(activity.moveTaskToBack(true))
                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            result.error("error", e.message, null)
        }
    }

    private fun deviceName(): String {
        val fromSettings = try {
            Settings.Global.getString(context.contentResolver, "device_name")
        } catch (e: Exception) {
            null
        }
        if (!fromSettings.isNullOrBlank()) return fromSettings
        val manufacturer = Build.MANUFACTURER.replaceFirstChar { it.uppercase() }
        val model = Build.MODEL
        return if (model.startsWith(manufacturer, ignoreCase = true)) model else "$manufacturer $model"
    }

    private fun acquireMulticast() {
        if (multicastLock?.isHeld == true) return
        val wifi = context.getSystemService(Context.WIFI_SERVICE) as? WifiManager ?: return
        multicastLock = wifi.createMulticastLock("fastshare").apply {
            setReferenceCounted(false)
            acquire()
        }
    }

    private fun releaseMulticast() {
        try {
            multicastLock?.let { if (it.isHeld) it.release() }
        } catch (_: Exception) {
        }
        multicastLock = null
    }

    private fun startSafely(intent: Intent): Boolean = try {
        if (activity.isFinishing) intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        activity.startActivity(intent)
        true
    } catch (e: ActivityNotFoundException) {
        false
    } catch (e: SecurityException) {
        false
    }

    private fun openUri(uri: String, mime: String?): Boolean {
        val parsed = Uri.parse(uri)
        val type = mime ?: context.contentResolver.getType(parsed) ?: "*/*"
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(parsed, type)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        if (startSafely(intent)) return true
        // Ingen app kunde öppna typen: låt användaren välja.
        val fallback = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(parsed, "*/*")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        return startSafely(Intent.createChooser(fallback, null))
    }

    private fun pickFiles(result: MethodChannel.Result) {
        pendingPick?.success(emptyList<Any>())
        pendingPick = result
        val intent = Intent(Intent.ACTION_GET_CONTENT).apply {
            type = "*/*"
            addCategory(Intent.CATEGORY_OPENABLE)
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
        }
        try {
            activity.startActivityForResult(intent, PICK_REQUEST)
        } catch (e: ActivityNotFoundException) {
            pendingPick = null
            result.error("no_picker", "Ingen filväljare hittades", null)
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != PICK_REQUEST) return false
        val result = pendingPick ?: return true
        pendingPick = null
        if (resultCode != Activity.RESULT_OK || data == null) {
            result.success(emptyList<Any>())
            return true
        }
        val uris = mutableListOf<Uri>()
        val clip = data.clipData
        if (clip != null) {
            for (i in 0 until clip.itemCount) clip.getItemAt(i).uri?.let { uris.add(it) }
        } else {
            data.data?.let { uris.add(it) }
        }
        describer.execute {
            val described = uris.mapNotNull { describe(it) }
            main.post { result.success(described) }
        }
        return true
    }

    // ---------------------------------------------------------------- IO --

    private fun onIoCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "sharedItems" -> result.success(sharedItems())
                "openRead" -> {
                    val uri = Uri.parse(call.argument<String>("uri")!!)
                    val offset = (call.argument<Number>("offset") ?: 0).toLong()
                    val length = (call.argument<Number>("length") ?: -1).toLong()
                    val id = nextId.getAndIncrement()
                    readers[id] = Reader.open(context, uri, offset, length)
                    result.success(id)
                }
                "read" -> {
                    val id = call.argument<Int>("id")!!
                    val max = call.argument<Int>("max") ?: (1 shl 20)
                    val reader = readers[id] ?: throw IllegalStateException("closed")
                    result.success(reader.read(max))
                }
                "closeRead" -> {
                    readers.remove(call.argument<Int>("id"))?.close()
                    result.success(true)
                }
                "createDownload" -> {
                    val writer = Writer.create(
                        context,
                        call.argument<String>("name")!!,
                        call.argument<String>("mime"),
                    )
                    val id = nextId.getAndIncrement()
                    writers[id] = writer
                    result.success(id)
                }
                "write" -> {
                    val id = call.argument<Int>("id")!!
                    val offset = (call.argument<Number>("offset") ?: 0).toLong()
                    val data = call.argument<ByteArray>("data")!!
                    val writer = writers[id] ?: throw IllegalStateException("closed")
                    writer.write(offset, data)
                    result.success(true)
                }
                "finishDownload" -> {
                    val writer = writers.remove(call.argument<Int>("id"))
                        ?: throw IllegalStateException("closed")
                    result.success(writer.finish())
                }
                "abortDownload" -> {
                    writers.remove(call.argument<Int>("id"))?.abort()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            result.error("io", e.message ?: e.javaClass.simpleName, null)
        }
    }

    /** Filer och text som någon delat till FastShare via delningsmenyn. */
    private fun sharedItems(): Map<String, Any?> {
        val intent = activity.intent ?: return mapOf("files" to emptyList<Any>(), "texts" to emptyList<Any>())
        val uris = LinkedHashSet<Uri>()
        when (intent.action) {
            Intent.ACTION_SEND -> streamExtra(intent)?.let { uris.add(it) }
            Intent.ACTION_SEND_MULTIPLE -> streamListExtra(intent)?.let { uris.addAll(it) }
        }
        if (uris.isEmpty()) {
            intent.clipData?.let { clip ->
                for (i in 0 until clip.itemCount) clip.getItemAt(i).uri?.let { uris.add(it) }
            }
        }
        val texts = mutableListOf<String>()
        if (uris.isEmpty()) {
            val text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()
            if (!text.isNullOrBlank()) texts.add(text)
        }
        return mapOf(
            "files" to uris.mapNotNull { describe(it) },
            "texts" to texts,
        )
    }

    @Suppress("DEPRECATION")
    private fun streamExtra(intent: Intent): Uri? =
        if (Build.VERSION.SDK_INT >= 33) {
            intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
        } else {
            intent.getParcelableExtra(Intent.EXTRA_STREAM) as? Uri
        }

    @Suppress("DEPRECATION")
    private fun streamListExtra(intent: Intent): List<Uri>? =
        if (Build.VERSION.SDK_INT >= 33) {
            intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
        } else {
            intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)
        }

    /** Namn, storlek och typ för en fil som Android ger oss som en uri. */
    private fun describe(uri: Uri): Map<String, Any?>? {
        val resolver = context.contentResolver
        var name: String? = null
        var size = -1L
        try {
            resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)
                ?.use { c ->
                    if (c.moveToFirst()) {
                        val n = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        if (n >= 0 && !c.isNull(n)) name = c.getString(n)
                        val s = c.getColumnIndex(OpenableColumns.SIZE)
                        if (s >= 0 && !c.isNull(s)) size = c.getLong(s)
                    }
                }
        } catch (_: Exception) {
        }
        var seekable = false
        try {
            resolver.openFileDescriptor(uri, "r")?.use { pfd ->
                val stat = pfd.statSize
                if (stat >= 0) {
                    seekable = true
                    if (size < 0 || size != stat) size = stat
                }
            }
        } catch (_: Exception) {
        }
        if (name.isNullOrBlank()) name = uri.lastPathSegment?.substringAfterLast('/') ?: "fil"
        val mime = try {
            resolver.getType(uri)
        } catch (_: Exception) {
            null
        }
        return mapOf(
            "uri" to uri.toString(),
            "name" to name,
            "size" to size,
            "mime" to mime,
            "seekable" to seekable,
        )
    }

    companion object {
        private const val PICK_REQUEST = 4711
    }
}

/** Läser en fil i bitar, eventuellt från en viss position. */
private class Reader(
    private val stream: InputStream?,
    private val channel: FileChannel?,
    private val pfd: ParcelFileDescriptor?,
    private var remaining: Long,
) {
    fun read(max: Int): ByteArray? {
        if (remaining == 0L) return null
        val want = if (remaining > 0) minOf(max.toLong(), remaining).toInt() else max
        val buffer = ByteArray(want)
        var filled = 0
        while (filled < want) {
            val n = if (channel != null) {
                channel.read(ByteBuffer.wrap(buffer, filled, want - filled))
            } else {
                stream!!.read(buffer, filled, want - filled)
            }
            if (n < 0) break
            filled += n
        }
        if (filled == 0) return null
        if (remaining > 0) remaining -= filled
        return if (filled == want) buffer else buffer.copyOf(filled)
    }

    fun close() {
        try {
            stream?.close()
        } catch (_: Exception) {
        }
        try {
            channel?.close()
        } catch (_: Exception) {
        }
        try {
            pfd?.close()
        } catch (_: Exception) {
        }
    }

    companion object {
        fun open(context: Context, uri: Uri, offset: Long, length: Long): Reader {
            val resolver = context.contentResolver
            if (offset > 0) {
                val pfd = resolver.openFileDescriptor(uri, "r")
                    ?: throw IllegalStateException("Kan inte öppna filen")
                val channel = FileInputStream(pfd.fileDescriptor).channel
                channel.position(offset)
                return Reader(null, channel, pfd, length)
            }
            val stream = resolver.openInputStream(uri)
                ?: throw IllegalStateException("Kan inte öppna filen")
            return Reader(stream.buffered(1 shl 20), null, null, length)
        }
    }
}

/** Skriver en mottagen fil till Hämtade filer/FastShare. */
private class Writer(
    private val context: Context,
    private val uri: Uri,
    private val pfd: ParcelFileDescriptor,
    private val channel: FileChannel,
) {
    fun write(offset: Long, data: ByteArray) {
        val buffer = ByteBuffer.wrap(data)
        var position = offset
        while (buffer.hasRemaining()) {
            position += channel.write(buffer, position)
        }
    }

    fun finish(): Map<String, Any?> {
        channel.force(false)
        channel.close()
        pfd.close()
        val resolver = context.contentResolver
        val values = ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }
        resolver.update(uri, values, null, null)
        var name: String? = null
        resolver.query(uri, arrayOf(MediaStore.MediaColumns.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst() && !c.isNull(0)) name = c.getString(0)
        }
        return mapOf("uri" to uri.toString(), "name" to name)
    }

    fun abort() {
        try {
            channel.close()
        } catch (_: Exception) {
        }
        try {
            pfd.close()
        } catch (_: Exception) {
        }
        try {
            context.contentResolver.delete(uri, null, null)
        } catch (_: Exception) {
        }
    }

    companion object {
        fun create(context: Context, name: String, mime: String?): Writer {
            val extension = name.substringAfterLast('.', "").lowercase()
            val type = MimeTypeMap.getSingleton().getMimeTypeFromExtension(extension)
                ?: mime ?: "application/octet-stream"
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, name)
                put(MediaStore.MediaColumns.MIME_TYPE, type)
                put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS + "/FastShare")
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            }
            val resolver = context.contentResolver
            val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                ?: throw IllegalStateException("Kunde inte skapa filen")
            try {
                val pfd = resolver.openFileDescriptor(uri, "rw")
                    ?: throw IllegalStateException("Kunde inte öppna filen")
                val channel = FileOutputStream(pfd.fileDescriptor).channel
                return Writer(context, uri, pfd, channel)
            } catch (e: Exception) {
                resolver.delete(uri, null, null)
                throw e
            }
        }
    }
}
