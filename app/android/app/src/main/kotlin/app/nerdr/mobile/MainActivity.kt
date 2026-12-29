package app.nerdr.mobile

import android.os.Build
import android.os.Bundle
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsAnimation
import androidx.annotation.RequiresApi
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterView

class MainActivity : FlutterActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Before Android 11 Flutter holds no insets back.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val flutter = findViewById<FlutterView>(FLUTTER_VIEW_ID)
            SettledInsets(findViewById(android.R.id.content), flutter).install()
        }
    }
}

/**
 * Tells Flutter the window's insets again once they have settled.
 *
 * While the keyboard opens or closes, Flutter
 * (ImeSyncDeferringInsetsCallback) holds back the insets Android tells it,
 * keeps only the first of them, and applies that when the animation ends.
 * When that one is out of date, Flutter goes on making room for a keyboard
 * that is gone, until it is opened and closed again. So what Android last
 * told [content], the view around [flutter], is given to it again when no
 * animation holds it back. Insets that are right already change nothing.
 */
@RequiresApi(Build.VERSION_CODES.R)
private class SettledInsets(
    private val content: View,
    private val flutter: FlutterView,
) : WindowInsetsAnimation.Callback(DISPATCH_MODE_CONTINUE_ON_SUBTREE) {
    private var last: WindowInsets? = null

    /** The keyboard's animations going on; a back gesture held still is one. */
    private var moving = emptyList<WindowInsetsAnimation>()

    /**
     * Those made ready but not started. On Android 11 one called off before
     * it starts is not told to end, and Flutter would hold insets back for it.
     */
    private var ready = emptyList<WindowInsetsAnimation>()
    private val apply = Runnable {
        val calledOff = ready
        ready = emptyList()
        calledOff.forEach(flutter::dispatchWindowInsetsAnimationEnd)
        last?.let { flutter.dispatchApplyWindowInsets(it) }
    }

    fun install() {
        content.setOnApplyWindowInsetsListener { view, insets ->
            last = insets
            settle()
            view.onApplyWindowInsets(insets)
        }
        content.setWindowInsetsAnimationCallback(this)
    }

    /** Waits anew, and for as long as the keyboard moves: [last] is where it ends. */
    private fun settle() {
        content.removeCallbacks(apply)
        if (moving.isEmpty()) content.postDelayed(apply, SETTLE_MS)
    }

    private fun ofKeyboard(animation: WindowInsetsAnimation) =
        animation.typeMask and WindowInsets.Type.ime() != 0

    override fun onPrepare(animation: WindowInsetsAnimation) {
        if (ofKeyboard(animation)) ready += animation
        settle()
    }

    override fun onStart(
        animation: WindowInsetsAnimation,
        bounds: WindowInsetsAnimation.Bounds,
    ): WindowInsetsAnimation.Bounds {
        ready -= animation
        if (ofKeyboard(animation)) moving += animation
        settle()
        return bounds
    }

    override fun onProgress(
        insets: WindowInsets,
        running: List<WindowInsetsAnimation>,
    ): WindowInsets {
        // Taken anew, so that one whose end was not told is not waited for.
        moving = running.filter(::ofKeyboard)
        settle()
        return insets
    }

    override fun onEnd(animation: WindowInsetsAnimation) {
        ready -= animation
        moving -= animation
        settle()
    }

    private companion object {
        const val SETTLE_MS = 300L
    }
}
