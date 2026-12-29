package city.markdown.ui

import android.Manifest
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Color as AndroidColor
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.Preview
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.google.zxing.BarcodeFormat
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.EncodeHintType
import com.google.zxing.MultiFormatReader
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeWriter
import com.google.zxing.qrcode.decoder.ErrorCorrectionLevel
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/** Renders a QR code for the versioned pairing payload using ZXing (no network dependency). */
@Composable
fun QRCodeImage(content: String, sizeDp: Int = 260, modifier: Modifier = Modifier) {
    val density = LocalDensity.current
    val sizePx = with(density) { sizeDp.dp.roundToPx() }.coerceAtLeast(200)
    val bitmap = remember(content, sizePx) { generateQRBitmap(content, sizePx) }
    if (bitmap != null) {
        Image(
            bitmap = bitmap.asImageBitmap(),
            contentDescription = "Pairing QR code",
            modifier = modifier.size(sizeDp.dp).testTag("qr-image"),
        )
    } else {
        Box(Modifier.size(sizeDp.dp).background(Color.White), contentAlignment = Alignment.Center) {
            Text("QR unavailable", color = Color.Black)
        }
    }
}

private fun generateQRBitmap(content: String, sizePx: Int): Bitmap? {
    return try {
        val hints = mapOf(
            EncodeHintType.MARGIN to 1,
            EncodeHintType.ERROR_CORRECTION to ErrorCorrectionLevel.M,
            EncodeHintType.CHARACTER_SET to "UTF-8",
        )
        val matrix = QRCodeWriter().encode(content, BarcodeFormat.QR_CODE, sizePx, sizePx, hints)
        val w = matrix.width
        val h = matrix.height
        val pixels = IntArray(w * h)
        for (y in 0 until h) {
            for (x in 0 until w) {
                pixels[y * w + x] = if (matrix.get(x, y)) AndroidColor.BLACK else AndroidColor.WHITE
            }
        }
        Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888).apply {
            setPixels(pixels, 0, w, 0, 0, w, h)
        }
    } catch (e: Exception) {
        null
    }
}

/** Modal showing the pairing QR payload with an explicit secret-key warning. */
@Composable
fun QRCodeDialog(payload: String, onDismiss: () -> Unit) {
    Dialog(onDismissRequest = onDismiss) {
        Surface(color = Color.White, shape = RoundedCornerShape(12.dp)) {
            Column(
                modifier = Modifier.padding(16.dp).testTag("qr-dialog"),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Text("Pair device", fontWeight = FontWeight.Bold, fontSize = 18.sp, color = Color.Black)
                Spacer(Modifier.height(8.dp))
                QRCodeImage(payload, sizeDp = 260)
                Spacer(Modifier.height(8.dp))
                Text(
                    "Contains your secret key (nsec). Scan only on a device you trust.",
                    color = Color(0xFF8B0000),
                    fontSize = 12.sp,
                    modifier = Modifier.width(280.dp),
                )
                Spacer(Modifier.height(8.dp))
                Button(
                    onClick = onDismiss,
                    colors = ButtonDefaults.buttonColors(containerColor = Color.Black, contentColor = Color.White),
                    modifier = Modifier.testTag("qr-close-button"),
                ) { Text("Close") }
            }
        }
    }
}

/** Full-screen camera QR scanner built on CameraX + ZXing core with runtime permission handling. */
@Composable
fun QRScannerDialog(onDismiss: () -> Unit, onScanned: (String) -> Unit) {
    val context = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current
    var hasPermission by remember {
        mutableStateOf(ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED)
    }
    var permissionRequested by remember { mutableStateOf(false) }
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        hasPermission = granted
        permissionRequested = true
    }
    LaunchedEffect(Unit) {
        if (!hasPermission && !permissionRequested) {
            permissionRequested = true
            launcher.launch(Manifest.permission.CAMERA)
        }
    }
    var previewView by remember { mutableStateOf<PreviewView?>(null) }
    var cameraError by remember { mutableStateOf<String?>(null) }

    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(color = Color.Black, modifier = Modifier.fillMaxSize()) {
            Column(Modifier.fillMaxSize().testTag("qr-scanner")) {
                Row(
                    modifier = Modifier.fillMaxWidth().padding(12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text("Scan pairing QR", color = Color.White, fontSize = 18.sp, fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f))
                    TextButton(onClick = onDismiss, modifier = Modifier.testTag("scanner-close-button")) {
                        Text("Close", color = Color.White)
                    }
                }
                if (!hasPermission) {
                    Column(
                        modifier = Modifier.fillMaxSize().padding(24.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                    ) {
                        Text(
                            "Camera permission is required to scan a pairing QR code.",
                            color = Color.White,
                            modifier = Modifier.testTag("qr-scanner-permission"),
                        )
                        Spacer(Modifier.height(12.dp))
                        Button(
                            onClick = { launcher.launch(Manifest.permission.CAMERA) },
                            modifier = Modifier.testTag("qr-scanner-grant-button"),
                        ) { Text("Grant camera permission") }
                    }
                } else {
                    Box(Modifier.weight(1f).fillMaxWidth()) {
                        AndroidView(
                            factory = { ctx ->
                                PreviewView(ctx).apply {
                                    scaleType = PreviewView.ScaleType.FILL_CENTER
                                    previewView = this
                                }
                            },
                            modifier = Modifier.fillMaxSize(),
                        )
                        val error = cameraError
                        if (error != null) {
                            Text(
                                error,
                                color = Color.White,
                                modifier = Modifier.align(Alignment.Center).padding(16.dp),
                            )
                        }
                    }
                    Text(
                        "Point the camera at the QR code shown on your other device.",
                        color = Color.White,
                        fontSize = 13.sp,
                        modifier = Modifier.padding(16.dp),
                    )
                }
            }
        }
    }

    DisposableEffect(previewView, hasPermission, lifecycleOwner) {
        val pv = previewView
        if (!hasPermission || pv == null) {
            onDispose { }
        } else {
            val cameraExecutor = Executors.newSingleThreadExecutor()
            val mainExecutor = ContextCompat.getMainExecutor(context)
            val handled = AtomicBoolean(false)
            val reader = MultiFormatReader().apply {
                setHints(
                    mapOf(
                        DecodeHintType.POSSIBLE_FORMATS to listOf(BarcodeFormat.QR_CODE),
                        DecodeHintType.TRY_HARDER to true,
                    )
                )
            }
            val future = ProcessCameraProvider.getInstance(context)
            future.addListener({
                try {
                    val provider = future.get()
                    val preview = Preview.Builder().build().also { it.setSurfaceProvider(pv.surfaceProvider) }
                    val analysis = ImageAnalysis.Builder()
                        .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
                        .build()
                    analysis.setAnalyzer(cameraExecutor) { image ->
                        try {
                            if (!handled.get()) {
                                val plane = image.planes[0]
                                val buffer = plane.buffer
                                val width = image.width
                                val height = image.height
                                val rowStride = plane.rowStride
                                val pixelStride = plane.pixelStride
                                val data = ByteArray(width * height)
                                val row = ByteArray(rowStride)
                                buffer.rewind()
                                var offset = 0
                                for (y in 0 until height) {
                                    val toRead = minOf(rowStride, buffer.remaining())
                                    if (toRead <= 0) break
                                    buffer.get(row, 0, toRead)
                                    if (pixelStride == 1) {
                                        val n = minOf(width, toRead)
                                        System.arraycopy(row, 0, data, offset, n)
                                    } else {
                                        val n = minOf(width, toRead / pixelStride)
                                        for (x in 0 until n) data[offset + x] = row[x * pixelStride]
                                    }
                                    offset += width
                                }
                                val source = PlanarYUVLuminanceSource(data, width, height, 0, 0, width, height, false)
                                val result = reader.decodeWithState(BinaryBitmap(HybridBinarizer(source)))
                                if (handled.compareAndSet(false, true)) {
                                    val text = result.text
                                    mainExecutor.execute { onScanned(text) }
                                }
                            }
                        } catch (e: Exception) {
                            // NotFoundException/FormatException are expected while aiming the camera.
                        } finally {
                            reader.reset()
                            image.close()
                        }
                    }
                    provider.unbindAll()
                    provider.bindToLifecycle(lifecycleOwner, CameraSelector.DEFAULT_BACK_CAMERA, preview, analysis)
                    cameraError = null
                } catch (e: Exception) {
                    cameraError = "Camera unavailable: ${e.message ?: e.javaClass.simpleName}"
                }
            }, mainExecutor)
            onDispose {
                try {
                    if (future.isDone) future.get().unbindAll()
                } catch (e: Exception) {
                    // Camera provider failed to initialise; nothing to unbind.
                }
                cameraExecutor.shutdown()
            }
        }
    }
}
