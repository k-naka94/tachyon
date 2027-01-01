package io.github.knaka94.tachyon

import android.content.Context
import android.opengl.GLES30
import android.opengl.GLSurfaceView
import android.os.SystemClock
import android.util.Log
import javax.microedition.khronos.egl.EGLConfig
import javax.microedition.khronos.opengles.GL10

/** The black globe, its light and the dark glass around it. The same shader as on the other systems. */
class Globe(context: Context) : GLSurfaceView(context) {
    /** What to draw, in points. Replaced whole, so the drawing thread never sees half of it. */
    class Look(val t: Float, val flow: Float, val lit: Float, val radius: Float, val progress: Float, val cx: Float, val cy: Float)

    @Volatile var look = Look(6f, 0f, 1f, 92f, -1f, 200f, 300f)
    private val density = resources.displayMetrics.density
    /** Share of the screen's own sharpness. Falls until the graphics chip keeps up. */
    private var detail = 1f
    private var broad = 0
    private var high = 0
    /** When the next picture may be drawn. Very slow chips get breaks, so buttons and typing stay quick. */
    @Volatile private var next = 0L

    init {
        setEGLContextClientVersion(3)
        setEGLConfigChooser(8, 8, 8, 0, 0, 0)
        setRenderer(Painter())
        renderMode = RENDERMODE_WHEN_DIRTY
        preserveEGLContextOnPause = true
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        broad = w; high = h
        // More than about two million pixels is beyond what most phones can light at full speed.
        detail = minOf(1f, kotlin.math.sqrt(2_000_000f / maxOf(1, w * h)))
        fit()
    }

    private fun fit() { if (broad > 0 && high > 0) holder.setFixedSize((broad * detail).toInt().coerceAtLeast(1), (high * detail).toInt().coerceAtLeast(1)) }

    private fun soften(to: Float) { if (to < detail) { detail = to; fit() } }

    fun draw(new: Look) { look = new; if (SystemClock.elapsedRealtimeNanos() >= next) requestRender() }

    private inner class Painter : Renderer {
        private var program = 0
        private val spots = HashMap<String, Int>()
        private var wide = 1
        private var tall = 1
        private var slow = 0
        private var slowest = 0

        private fun shader(kind: Int, text: String): Int {
            val made = GLES30.glCreateShader(kind)
            GLES30.glShaderSource(made, text)
            GLES30.glCompileShader(made)
            val ok = IntArray(1)
            GLES30.glGetShaderiv(made, GLES30.GL_COMPILE_STATUS, ok, 0)
            if (ok[0] == 0) Log.e("Tachyon", "The globe can't be drawn: " + GLES30.glGetShaderInfoLog(made))
            return made
        }

        override fun onSurfaceCreated(gl: GL10?, config: EGLConfig?) {
            program = GLES30.glCreateProgram()
            GLES30.glAttachShader(program, shader(GLES30.GL_VERTEX_SHADER, "#version 300 es\nout vec2 at;void main(){vec2 p=vec2(float((gl_VertexID<<1)&2),float(gl_VertexID&2));at=vec2(p.x,1.-p.y);gl_Position=vec4(p*2.-1.,0.,1.);}"))
            GLES30.glAttachShader(program, shader(GLES30.GL_FRAGMENT_SHADER, context.assets.open("globe.frag").use { it.readBytes().decodeToString() }))
            GLES30.glLinkProgram(program)
            spots.clear()
        }

        override fun onSurfaceChanged(gl: GL10?, width: Int, height: Int) { wide = width; tall = height; GLES30.glViewport(0, 0, width, height) }

        private fun spot(name: String) = spots.getOrPut(name) { GLES30.glGetUniformLocation(program, name) }
        private fun set(name: String, v: Float) = GLES30.glUniform1f(spot(name), v)

        override fun onDrawFrame(gl: GL10?) {
            val began = SystemClock.elapsedRealtimeNanos()
            val look = look
            GLES30.glUseProgram(program)
            set("t", look.t); set("flow", look.flow); set("lit", look.lit); set("lens", 0.6f); set("hawk", 0.6f)
            set("radius", look.radius); set("progress", look.progress); set("grainy", 1f)
            set("ratio", wide * density / maxOf(1, broad))
            GLES30.glUniform2f(spot("size"), broad / density, high / density)
            GLES30.glUniform2f(spot("center"), look.cx, look.cy)
            GLES30.glUniform4f(spot("tint"), 0.0296f, 0.0296f, 0.0328f, 1f)
            GLES30.glUniform4f(spot("purple"), 90 / 255f, 47 / 255f, 176 / 255f, 1f)
            GLES30.glDrawArrays(GLES30.GL_TRIANGLES, 0, 3)
            GLES30.glFinish()
            val now = SystemClock.elapsedRealtimeNanos()
            val took = now - began
            slow = if (took > 13_000_000) slow + 1 else maxOf(0, slow - 1)
            if (slow > 30) { slow = 0; post { soften(maxOf(0.4f, detail * 0.8f)) } }
            if (took > 50_000_000) { next = now + 3 * took; slowest++; if (slowest > 3) post { soften(0.2f) } } else slowest = 0
        }
    }
}
