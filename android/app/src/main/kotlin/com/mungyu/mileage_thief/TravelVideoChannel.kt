package com.mungyu.mileage_thief

import android.Manifest
import android.app.Activity
import android.content.ContentValues
import android.content.pm.PackageManager
import android.graphics.BitmapFactory
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.MediaMuxer
import android.opengl.EGL14
import android.opengl.EGLExt
import android.opengl.EGLConfig
import android.opengl.EGLContext
import android.opengl.EGLDisplay
import android.opengl.EGLSurface
import android.opengl.GLES20
import android.opengl.GLUtils
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.HandlerThread
import android.provider.MediaStore
import android.view.Surface
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder

/** Streams one bounded frame at a time to Android's hardware AVC encoder. */
class TravelVideoChannel(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "milecatch/travel_video")
    private val thread = HandlerThread("milecatch-video").apply { start() }
    private val worker = Handler(thread.looper)
    private val main = Handler(activity.mainLooper)
    private var codec: MediaCodec? = null
    private var muxer: MediaMuxer? = null
    private var track = -1
    private var started = false
    private var output: String? = null
    private var fps = 30
    private var surface: Surface? = null
    private var display: EGLDisplay = EGL14.EGL_NO_DISPLAY
    private var context: EGLContext = EGL14.EGL_NO_CONTEXT
    private var window: EGLSurface = EGL14.EGL_NO_SURFACE
    private var texture = 0
    private var program = 0
    private val vertexBuffers = mutableListOf<java.nio.FloatBuffer>()
    private var pendingSave: Pair<String, MethodChannel.Result>? = null

    init {
        channel.setMethodCallHandler { call, result ->
            if (call.method == "save") {
                val path = call.argument<String>("path")
                if (path == null) { result.error("invalid", "Missing video", null); return@setMethodCallHandler }
                if (Build.VERSION.SDK_INT < 29 && activity.checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) != PackageManager.PERMISSION_GRANTED) {
                    pendingSave = path to result
                    activity.requestPermissions(arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE), 7132)
                } else save(path, result)
                return@setMethodCallHandler
            }
            worker.post {
                try {
                    when (call.method) {
                        "start" -> start(call.argument<String>("path")!!, call.argument<Int>("width")!!, call.argument<Int>("height")!!, call.argument<Int>("fps")!!)
                        "frame" -> frame(call.argument<ByteArray>("png")!!, call.argument<Int>("index")!!)
                        "finish" -> { codec!!.signalEndOfInputStream(); drain(true); release(false) }
                        "cancel" -> release(true)
                        else -> { main.post { result.notImplemented() }; return@post }
                    }
                    main.post { result.success(null) }
                } catch (error: Exception) {
                    release(true)
                    main.post { result.error("video_failed", error.message, null) }
                }
            }
        }
    }

    fun onPermissionResult(requestCode: Int, grantResults: IntArray): Boolean {
        if (requestCode != 7132) return false
        val pending = pendingSave ?: return true
        pendingSave = null
        if (grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED) save(pending.first, pending.second)
        else pending.second.error("permission", "Photo library permission denied", null)
        return true
    }

    private fun start(path: String, width: Int, height: Int, rate: Int) {
        release(true)
        require(width == 1080 && height == 1920 && rate == 30)
        val file = File(path).canonicalFile
        require(file.path.startsWith(activity.cacheDir.canonicalPath + File.separator))
        output = path; fps = rate
        val format = MediaFormat.createVideoFormat("video/avc", width, height).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
            setInteger(MediaFormat.KEY_BIT_RATE, 5_000_000)
            setInteger(MediaFormat.KEY_FRAME_RATE, fps)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
        }
        codec = MediaCodec.createEncoderByType("video/avc").apply { configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE) }
        surface = codec!!.createInputSurface()
        codec!!.start()
        muxer = MediaMuxer(path, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        display = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
        check(EGL14.eglInitialize(display, null, 0, null, 0))
        val configs = arrayOfNulls<EGLConfig>(1); val count = IntArray(1)
        check(EGL14.eglChooseConfig(display, intArrayOf(EGL14.EGL_RED_SIZE, 8, EGL14.EGL_GREEN_SIZE, 8,
            EGL14.EGL_BLUE_SIZE, 8, EGL14.EGL_RENDERABLE_TYPE, EGL14.EGL_OPENGL_ES2_BIT, 0x3142, 1, EGL14.EGL_NONE), 0, configs, 0, 1, count, 0))
        context = EGL14.eglCreateContext(display, configs[0], EGL14.EGL_NO_CONTEXT, intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 2, EGL14.EGL_NONE), 0)
        window = EGL14.eglCreateWindowSurface(display, configs[0], surface, intArrayOf(EGL14.EGL_NONE), 0)
        check(EGL14.eglMakeCurrent(display, window, window, context))
        fun shader(type: Int, source: String): Int {
            val id = GLES20.glCreateShader(type); GLES20.glShaderSource(id, source); GLES20.glCompileShader(id)
            val status = IntArray(1); GLES20.glGetShaderiv(id, GLES20.GL_COMPILE_STATUS, status, 0)
            check(status[0] != 0) { GLES20.glGetShaderInfoLog(id) }; return id
        }
        val vertex = shader(GLES20.GL_VERTEX_SHADER, "attribute vec2 p; attribute vec2 t; varying vec2 uv; void main(){gl_Position=vec4(p,0.,1.);uv=t;}")
        val fragment = shader(GLES20.GL_FRAGMENT_SHADER, "precision mediump float; uniform sampler2D image; varying vec2 uv; void main(){gl_FragColor=texture2D(image,uv);}")
        program = GLES20.glCreateProgram(); GLES20.glAttachShader(program, vertex); GLES20.glAttachShader(program, fragment); GLES20.glLinkProgram(program)
        val linked = IntArray(1); GLES20.glGetProgramiv(program, GLES20.GL_LINK_STATUS, linked, 0)
        check(linked[0] != 0) { GLES20.glGetProgramInfoLog(program) }
        GLES20.glDeleteShader(vertex); GLES20.glDeleteShader(fragment); GLES20.glUseProgram(program)
        val textures = IntArray(1); GLES20.glGenTextures(1, textures, 0); texture = textures[0]
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, texture)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
        GLES20.glViewport(0, 0, width, height)
        val positions = floatArrayOf(-1f, -1f, 1f, -1f, -1f, 1f, 1f, 1f)
        val coords = floatArrayOf(0f, 1f, 1f, 1f, 0f, 0f, 1f, 0f)
        for ((name, values) in listOf("p" to positions, "t" to coords)) {
            val buffer = ByteBuffer.allocateDirect(values.size * 4).order(ByteOrder.nativeOrder()).asFloatBuffer().apply { put(values); position(0) }
            vertexBuffers.add(buffer)
            val location = GLES20.glGetAttribLocation(program, name)
            GLES20.glEnableVertexAttribArray(location); GLES20.glVertexAttribPointer(location, 2, GLES20.GL_FLOAT, false, 0, buffer)
        }
    }

    private fun frame(bytes: ByteArray, index: Int) {
        val bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size) ?: error("Invalid frame")
        try { GLUtils.texImage2D(GLES20.GL_TEXTURE_2D, 0, bitmap, 0) } finally { bitmap.recycle() }
        GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
        EGLExt.eglPresentationTimeANDROID(display, window, index.toLong() * 1_000_000_000L / fps)
        check(EGL14.eglSwapBuffers(display, window))
        drain(false)
    }

    private fun drain(end: Boolean) {
        val info = MediaCodec.BufferInfo(); val encoder = codec ?: return
        val deadline = System.nanoTime() + 15_000_000_000L
        while (true) {
            val index = encoder.dequeueOutputBuffer(info, if (end) 10000 else 0)
            when {
                index == MediaCodec.INFO_TRY_AGAIN_LATER -> {
                    if (!end) return
                    check(System.nanoTime() < deadline) { "Encoder timed out" }
                }
                index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                    check(!started); track = muxer!!.addTrack(encoder.outputFormat); muxer!!.start(); started = true
                }
                index >= 0 -> {
                    val buffer = encoder.getOutputBuffer(index)!!
                    if (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0) info.size = 0
                    if (info.size > 0) {
                        check(started); buffer.position(info.offset); buffer.limit(info.offset + info.size)
                        muxer!!.writeSampleData(track, buffer, info)
                    }
                    encoder.releaseOutputBuffer(index, false)
                    if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return
                }
            }
        }
    }

    private fun release(delete: Boolean) {
        try { if (started) muxer?.stop() } catch (_: Exception) { }
        try { muxer?.release() } catch (_: Exception) { }
        muxer = null; started = false; track = -1
        if (display != EGL14.EGL_NO_DISPLAY) {
            if (program != 0) GLES20.glDeleteProgram(program)
            if (texture != 0) GLES20.glDeleteTextures(1, intArrayOf(texture), 0)
            EGL14.eglMakeCurrent(display, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
            EGL14.eglDestroySurface(display, window); EGL14.eglDestroyContext(display, context); EGL14.eglTerminate(display)
        }
        display = EGL14.EGL_NO_DISPLAY; window = EGL14.EGL_NO_SURFACE; context = EGL14.EGL_NO_CONTEXT; program = 0; texture = 0
        vertexBuffers.clear()
        surface?.release(); surface = null
        try { codec?.stop() } catch (_: Exception) { }
        try { codec?.release() } catch (_: Exception) { }
        codec = null
        if (delete) output?.let { File(it).delete() }
        output = null
    }

    private fun save(path: String, result: MethodChannel.Result) = worker.post {
        try {
            val source = File(path).canonicalFile
            require(source.path.startsWith(activity.cacheDir.canonicalPath + File.separator) && source.exists())
            val values = ContentValues().apply {
                put(MediaStore.Video.Media.DISPLAY_NAME, source.name)
                put(MediaStore.Video.Media.MIME_TYPE, "video/mp4")
                if (Build.VERSION.SDK_INT >= 29) {
                    put(MediaStore.Video.Media.RELATIVE_PATH, Environment.DIRECTORY_MOVIES + "/Milecatch")
                    put(MediaStore.Video.Media.IS_PENDING, 1)
                }
            }
            val resolver = activity.contentResolver
            val uri = resolver.insert(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, values) ?: error("Cannot create video")
            try {
                resolver.openOutputStream(uri)!!.use { out -> source.inputStream().use { it.copyTo(out) } }
                if (Build.VERSION.SDK_INT >= 29) resolver.update(uri, ContentValues().apply { put(MediaStore.Video.Media.IS_PENDING, 0) }, null, null)
            } catch (e: Exception) { resolver.delete(uri, null, null); throw e }
            main.post { result.success(null) }
        } catch (e: Exception) { main.post { result.error("save_failed", e.message, null) } }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        worker.post { release(true); thread.quitSafely() }
    }
}
