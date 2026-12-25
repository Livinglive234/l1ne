package com.livenet.l1ne.ui

import android.graphics.SurfaceTexture
import android.view.Surface
import android.view.TextureView
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import com.livenet.l1ne.sip.Native
import kotlinx.coroutines.delay

/** The picture of a video call, behind the call screen's buttons: the other side as large as it fits, your own camera in a corner.
 *  [generation] changes when PJSIP may have made new windows (hold and resume), so the surfaces are handed over again. */
@Composable
internal fun VideoLayer(call: Int, generation: Any, camera: Boolean = true) {
    Box(Modifier.fillMaxSize().background(Color.Black)) {
        VideoView(call, false, generation, Modifier.align(Alignment.Center).testTag("video-remote"))
        if (camera) Box(Modifier.align(Alignment.TopEnd).statusBarsPadding().padding(top = 56.dp, end = 12.dp).width(96.dp)) {
            VideoView(call, true, generation, Modifier.clip(RoundedCornerShape(10.dp)).testTag("video-preview"))
        }
    }
}

@Composable
private fun VideoView(call: Int, preview: Boolean, generation: Any, modifier: Modifier) {
    var surface by remember { mutableStateOf<Surface?>(null) }
    var ratio by remember { mutableFloatStateOf(3f / 4f) }
    // PJSIP's window can appear a moment after the media does: try until it takes the surface, then keep the shape in step with the picture
    LaunchedEffect(call, surface, generation) {
        val s = surface ?: return@LaunchedEffect
        var placed = false
        while (true) {
            if (!placed) placed = Native.nVideoSurface(call, preview, s)
            val size = Native.nVideoSize(call, preview)
            if (size != 0 && (size and 0xffff) != 0) ratio = (size shr 16).toFloat() / (size and 0xffff)
            delay(if (placed) 1000 else 200)
        }
    }
    AndroidView({ ctx ->
        TextureView(ctx).apply {
            surfaceTextureListener = object : TextureView.SurfaceTextureListener {
                override fun onSurfaceTextureAvailable(t: SurfaceTexture, w: Int, h: Int) { surface = Surface(t) }
                override fun onSurfaceTextureSizeChanged(t: SurfaceTexture, w: Int, h: Int) {}
                override fun onSurfaceTextureDestroyed(t: SurfaceTexture): Boolean { Native.nVideoSurface(call, preview, null); surface?.release(); surface = null; return true }
                override fun onSurfaceTextureUpdated(t: SurfaceTexture) {}
            }
        }
    }, modifier.fillMaxWidth().aspectRatio(ratio))
}
