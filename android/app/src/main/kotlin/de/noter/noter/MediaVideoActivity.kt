package de.noter.noter

import android.app.Activity
import android.graphics.Color
import android.os.Bundle
import android.widget.FrameLayout
import android.widget.MediaController
import android.widget.Toast
import android.widget.VideoView
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat

/** A system-backed player keeps local video playback offline and in the app. */
class MediaVideoActivity : Activity() {
    private lateinit var video: VideoView
    private var position = 0
    private var resumePlayback = true
    private var prepared = false
    private var resumed = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        position = savedInstanceState?.getInt("position") ?: 0
        resumePlayback = savedInstanceState?.getBoolean("playing", true) ?: true
        video = VideoView(this)
        val content = FrameLayout(this).apply {
            setBackgroundColor(Color.BLACK)
            addView(video, FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT,
                android.view.Gravity.CENTER,
            ))
        }
        ViewCompat.setOnApplyWindowInsetsListener(content) { view, insets ->
            val safe = insets.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout())
            view.setPadding(safe.left, safe.top, safe.right, safe.bottom)
            insets
        }
        setContentView(content)
        ViewCompat.requestApplyInsets(content)
        val controls = MediaController(this)
        controls.setAnchorView(video)
        video.setMediaController(controls)
        video.setOnErrorListener { _, _, _ ->
            Toast.makeText(this, "This video cannot be played on this device.", Toast.LENGTH_LONG).show()
            finish()
            true
        }
        video.setOnPreparedListener {
            prepared = true
            if (position > 0) video.seekTo(position)
            if (resumed && resumePlayback) video.start()
        }
        video.setVideoURI(intent.data)
    }

    override fun onResume() {
        super.onResume()
        resumed = true
        if (prepared && resumePlayback) video.start()
    }

    override fun onPause() {
        resumed = false
        if (prepared) {
            resumePlayback = video.isPlaying
            position = video.currentPosition
            video.pause()
        }
        super.onPause()
    }

    override fun onSaveInstanceState(outState: Bundle) {
        outState.putInt("position", if (prepared) video.currentPosition else position)
        outState.putBoolean("playing", if (resumed && prepared) video.isPlaying else resumePlayback)
        super.onSaveInstanceState(outState)
    }

    override fun onDestroy() {
        video.stopPlayback()
        super.onDestroy()
    }
}
