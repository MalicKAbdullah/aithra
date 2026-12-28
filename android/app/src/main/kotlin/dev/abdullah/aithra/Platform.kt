package dev.abdullah.aithra

import android.app.ActivityManager
import android.content.Context
import android.graphics.Bitmap
import android.graphics.ImageDecoder
import android.net.Uri
import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.GLES20
import android.os.Build
import android.os.StatFs
import android.provider.OpenableColumns
import dev.abdullah.aithra.engine.CpuFeatures
import dev.abdullah.aithra.engine.GgufHeader
import dev.abdullah.aithra.engine.GgufInfo
import dev.abdullah.aithra.engine.LiteRtModelInfo
import dev.abdullah.aithra.engine.LlamaNative
import dev.abdullah.aithra.engine.ModelFormat
import java.io.ByteArrayOutputStream
import java.io.File

/**
 * Model files live in app-specific external storage: private, removed on
 * uninstall, and the only place DownloadManager (another process) can write
 * to for this app. It is null only while shared storage is unmounted.
 */
fun modelsDir(context: Context): File =
    File(checkNotNull(context.getExternalFilesDir(null)) { "Phone storage is not available right now" }, "models")
        .apply { mkdirs() }

object DeviceInfo {
    /** What the graphics driver calls the GPU, like "Mali-G715" or "PowerVR D-Series DXT-48-1536". */
    private val gpuName: String by lazy {
        val display = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
        val version = IntArray(2)
        check(EGL14.eglInitialize(display, version, 0, version, 1)) { "No graphics driver" }
        val configs = arrayOfNulls<EGLConfig>(1)
        val wanted = intArrayOf(
            EGL14.EGL_RENDERABLE_TYPE, EGL14.EGL_OPENGL_ES2_BIT, EGL14.EGL_SURFACE_TYPE, EGL14.EGL_PBUFFER_BIT, EGL14.EGL_NONE,
        )
        check(EGL14.eglChooseConfig(display, wanted, 0, configs, 0, 1, IntArray(1), 0)) { "No graphics configuration" }
        val context = EGL14.eglCreateContext(
            display, configs[0], EGL14.EGL_NO_CONTEXT, intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 2, EGL14.EGL_NONE), 0,
        )
        val surface = EGL14.eglCreatePbufferSurface(
            display, configs[0], intArrayOf(EGL14.EGL_WIDTH, 1, EGL14.EGL_HEIGHT, 1, EGL14.EGL_NONE), 0,
        )
        check(EGL14.eglMakeCurrent(display, surface, surface, context)) { "The graphics driver did not start" }
        try {
            checkNotNull(GLES20.glGetString(GLES20.GL_RENDERER)) { "The graphics driver does not say its name" }
        } finally {
            // The display itself is shared with the app's own drawing.
            EGL14.eglMakeCurrent(display, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
            EGL14.eglDestroySurface(display, surface)
            EGL14.eglDestroyContext(display, context)
        }
    }

    fun collect(context: Context): Map<String, Any?> {
        val am = context.getSystemService(ActivityManager::class.java)
        val mem = ActivityManager.MemoryInfo().also { am.getMemoryInfo(it) }
        val pkg = context.packageManager.getPackageInfo(context.packageName, 0)
        val features = File("/proc/cpuinfo").readLines()
            .firstOrNull { it.startsWith("Features") }
            ?.substringAfter(":")?.trim()
        return mapOf(
            "manufacturer" to Build.MANUFACTURER,
            "model" to Build.MODEL,
            "device" to Build.DEVICE,
            "androidRelease" to Build.VERSION.RELEASE,
            "sdkInt" to Build.VERSION.SDK_INT,
            "systemBuild" to Build.FINGERPRINT,
            "socManufacturer" to Build.SOC_MANUFACTURER,
            "socModel" to Build.SOC_MODEL,
            "gpu" to gpuName,
            "totalRamMb" to mem.totalMem / (1024 * 1024),
            "availRamMb" to mem.availMem / (1024 * 1024),
            "appVersion" to pkg.versionName,
            "appBuild" to pkg.longVersionCode,
            // By Runtime name in Dart (catalog.dart).
            "runtimeVersions" to mapOf(
                "litertlm" to BuildConfig.LITERT_LM_VERSION,
                "llamacpp" to BuildConfig.LLAMA_CPP_VERSION,
            ),
            "cpuFeatures" to features,
            "llamaSystemInfo" to if (CpuFeatures.runsLlama) LlamaNative.nativeSystemInfo() else null,
            // The Tensor NPU dispatch library talks to this vendor library.
            "edgeTpuRuntime" to listOf("/vendor/lib64/libedgetpu_litert.so", "/system/lib64/libedgetpu_litert.so")
                .any { File(it).exists() },
        )
    }
}

object Storage {
    private const val DB = "aithra.db"

    private fun vaultFiles(context: Context) =
        context.filesDir.listFiles()!!.filter { it.name.endsWith(".vault") || it.name.endsWith(".vault.tmp") }

    /** Encrypted data from an earlier run: the chat database or a vault document. */
    fun hasData(context: Context): Boolean =
        context.getDatabasePath(DB).exists() || vaultFiles(context).isNotEmpty()

    /** Deletes all encrypted data. Only before the database is opened. */
    fun erase(context: Context) {
        context.deleteDatabase(DB)
        vaultFiles(context).forEach { it.delete() }
    }

    fun info(context: Context): Map<String, Any?> {
        val dir = modelsDir(context)
        val stat = StatFs(dir.path)
        return mapOf(
            "modelsDir" to dir.path,
            "freeBytes" to stat.availableBytes,
        )
    }
}

object Media {
    /** Decodes, downsizes to at most [maxSide] px on the long edge and re-encodes as JPEG. */
    fun normalizeImage(context: Context, uri: Uri, maxSide: Int = 1024): ByteArray {
        val source = ImageDecoder.createSource(context.contentResolver, uri)
        val bitmap = ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
            val w = info.size.width
            val h = info.size.height
            val scale = minOf(1.0, maxSide.toDouble() / maxOf(w, h))
            decoder.setTargetSize((w * scale).toInt().coerceAtLeast(1), (h * scale).toInt().coerceAtLeast(1))
            decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
        }
        val out = ByteArrayOutputStream()
        bitmap.compress(Bitmap.CompressFormat.JPEG, 88, out)
        return out.toByteArray()
    }

    /** A small JPEG for list thumbnails, made once when the image is stored. */
    fun thumbnail(jpeg: ByteArray, side: Int = 256): ByteArray {
        val full = android.graphics.BitmapFactory.decodeByteArray(jpeg, 0, jpeg.size)
        val scale = minOf(1.0, side.toDouble() / maxOf(full.width, full.height))
        val small = Bitmap.createScaledBitmap(
            full, (full.width * scale).toInt().coerceAtLeast(1), (full.height * scale).toInt().coerceAtLeast(1), true,
        )
        val out = ByteArrayOutputStream()
        small.compress(Bitmap.CompressFormat.JPEG, 80, out)
        return out.toByteArray()
    }

    fun displayName(context: Context, uri: Uri): String {
        context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) return it.getString(0)
        }
        return uri.lastPathSegment ?: "model"
    }

    const val PARTIAL_SUFFIX = ".importing"
    const val SIDECAR_SUFFIX = ".aithra.json"
    private val MODEL_EXTENSIONS = listOf(".litertlm", ".gguf")

    /**
     * What a picked model file is, before anything is copied: its name and
     * size, the free space, what a GGUF header says, and `error` when the
     * file cannot be imported (not a model, not enough space, no chat
     * template, an architecture llama.cpp cannot read). Importing is never
     * blocked on RAM; the caller warns.
     */
    /**
     * The header summary kept beside an imported GGUF [file]; an import from
     * before headers were read gets it written now.
     */
    /**
     * A model file as the model list sees it: its path, name and size, and
     * what it says about itself: a GGUF's header summary (`meta`) or a
     * LiteRT-LM bundle's `info`. A file that cannot be read carries its
     * `problem` instead, so one bad file never hides the others.
     */
    fun describeModelFile(file: File, root: File): Map<String, Any?> {
        val base = mapOf("path" to file.path, "name" to file.relativeTo(root).path, "size" to file.length())
        return try {
            when {
                file.name.endsWith(".gguf", ignoreCase = true) -> base + ("meta" to sidecarOf(file)?.readText())
                file.name.endsWith(".litertlm", ignoreCase = true) ->
                    LiteRtModelInfo.of(file).let { info -> if (info["problem"] != null) base + ("problem" to info["problem"]) else base + ("info" to info) }
                else -> base
            }
        } catch (e: java.io.IOException) {
            base + ("problem" to "${file.name} is not a readable model file (${e.message}).")
        }
    }

    fun sidecarOf(file: File): File? {
        if (!file.name.endsWith(".gguf", ignoreCase = true)) return null
        val sidecar = File(file.path + SIDECAR_SUFFIX)
        if (!sidecar.exists()) {
            val info = file.inputStream().use { GgufHeader.read(it, file.length()) }
            sidecar.writeText(org.json.JSONObject(ggufMap(info)).toString())
        }
        return sidecar
    }

    private fun ggufMap(info: GgufInfo) = mapOf(
        "name" to info.name,
        "architecture" to info.architecture,
        "contextLength" to info.contextLength,
        "quant" to GgufHeader.quantName(info.fileType),
        "sizeLabel" to info.sizeLabel,
        "kvBytesPerToken" to info.kvBytesPerToken,
    )

    fun inspectModel(context: Context, uri: Uri): Map<String, Any?> {
        val name = displayName(context, uri).replace('/', '_')
        val size = context.contentResolver.query(uri, arrayOf(OpenableColumns.SIZE), null, null, null)?.use {
            if (it.moveToFirst()) it.getLong(0) else -1L
        } ?: -1L
        val free = android.os.StatFs(modelsDir(context).path).availableBytes
        val out = mutableMapOf<String, Any?>("name" to name, "size" to size, "free" to free)
        fun fail(message: String): Map<String, Any?> = out + ("error" to message)
        val gguf = name.endsWith(".gguf", ignoreCase = true)
        if (!gguf && !name.endsWith(".litertlm", ignoreCase = true)) {
            return fail("$name is not a model file. Aithra runs .litertlm and .gguf files.")
        }
        out["runtime"] = if (gguf) "llamacpp" else "litertlm"
        if (size > free) return fail("Not enough storage: this file needs ${size / (1 shl 20)} MB and ${free / (1 shl 20)} MB is free.")
        if (!gguf) {
            // The bundle must describe itself (its real context, thinking support, sampler).
            val problem = context.contentResolver.openFileDescriptor(uri, "r")!!.use {
                LiteRtModelInfo.of(File("/proc/self/fd/${it.fd}"))["problem"] as String?
            }
            return if (problem != null) fail(problem) else out
        }
        val info = try {
            context.contentResolver.openInputStream(uri)!!.use { GgufHeader.read(it, if (size >= 0) size else Long.MAX_VALUE) }
        } catch (e: java.io.IOException) {
            return fail("$name is not a valid GGUF file (${e.message}).")
        }
        out["gguf"] = ggufMap(info)
        if (info.contextLength == null) {
            return fail("This file does not say how much context the model supports, so Aithra cannot size it for this phone.")
        }
        if (!info.hasChatTemplate) {
            return fail("This file has no chat format, so Aithra can't hold a conversation with it.")
        }
        val readable = context.contentResolver.openFileDescriptor(uri, "r")!!.use {
            LlamaNative.nativeProbe("/proc/self/fd/${it.fd}")
        }
        if (!readable) return fail("llama.cpp in this version of Aithra cannot read models of the \"${info.architecture}\" architecture.")
        return out
    }

    /**
     * Copies a picked model file into `models/imported/`, reporting progress
     * as `import` events. Imports live apart from catalog downloads so a
     * file named like a catalog model can neither replace nor hide one.
     */
    fun importModel(context: Context, uri: Uri): String {
        val name = displayName(context, uri).replace('/', '_')
        require(MODEL_EXTENSIONS.any { name.endsWith(it, ignoreCase = true) }) {
            "$name is not a model file. Aithra runs .litertlm and .gguf files."
        }
        val total = context.contentResolver.query(uri, arrayOf(OpenableColumns.SIZE), null, null, null)?.use {
            if (it.moveToFirst()) it.getLong(0) else -1L
        } ?: -1L
        val dir = File(modelsDir(context), IMPORTED_DIR).apply { mkdirs() }
        val target = File(dir, name)
        val partial = File(target.path + PARTIAL_SUFFIX)
        try {
            context.contentResolver.openInputStream(uri)!!.use { input ->
                partial.outputStream().use { output ->
                    val buf = ByteArray(1 shl 20)
                    var copied = 0L
                    var lastReport = 0L
                    while (true) {
                        val n = input.read(buf)
                        if (n < 0) break
                        output.write(buf, 0, n)
                        copied += n
                        if (copied - lastReport >= 32L shl 20) {
                            lastReport = copied
                            Events.send(mapOf("type" to "import", "copied" to copied, "total" to total))
                        }
                    }
                }
            }
            require(ModelFormat.runtimeOf(partial) != null) {
                "$name is not a model file Aithra can run"
            }
            check(partial.renameTo(target)) { "Could not move the imported file into place" }
            // What the header said, kept for the model's name and context.
            if (name.endsWith(".gguf", ignoreCase = true)) {
                val info = context.contentResolver.openInputStream(uri)!!.use { GgufHeader.read(it, target.length()) }
                File(target.path + SIDECAR_SUFFIX).writeText(org.json.JSONObject(ggufMap(info)).toString())
            }
        } finally {
            partial.delete()
        }
        return target.path
    }

    const val IMPORTED_DIR = "imported"
}
