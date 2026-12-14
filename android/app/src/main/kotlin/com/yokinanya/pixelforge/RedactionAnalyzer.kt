package com.yokinanya.pixelforge

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.BitmapRegionDecoder
import android.graphics.Rect
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import com.google.android.gms.tasks.Tasks
import com.google.mlkit.vision.barcode.BarcodeScanner
import com.google.mlkit.vision.barcode.BarcodeScanning
import com.google.mlkit.vision.barcode.BarcodeScannerOptions
import com.google.mlkit.vision.barcode.common.Barcode
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.face.FaceDetection
import com.google.mlkit.vision.face.FaceDetectorOptions
import com.google.mlkit.vision.text.Text
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.TextRecognizer
import com.google.mlkit.vision.text.chinese.ChineseTextRecognizerOptions
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

class RedactionAnalyzer(private val context: Context) {
    private val refinementExecutor: ExecutorService = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())
    private val chineseRecognizer: TextRecognizer = TextRecognition.getClient(
        ChineseTextRecognizerOptions.Builder().build(),
    )
    private val latinRecognizer: TextRecognizer = TextRecognition.getClient(
        TextRecognizerOptions.DEFAULT_OPTIONS,
    )
    private val barcodeScanner: BarcodeScanner = BarcodeScanning.getClient(
        BarcodeScannerOptions.Builder().build(),
    )
    private val faceDetector = lazy {
        FaceDetection.getClient(
            FaceDetectorOptions.Builder()
                .setPerformanceMode(FaceDetectorOptions.PERFORMANCE_MODE_ACCURATE)
                .build(),
        )
    }

    fun analyze(path: String, result: MethodChannel.Result) {
        val file = File(path)
        if (!file.isFile) {
            result.error("INVALID_IMAGE", "图片文件不存在", null)
            return
        }
        val image = try {
            InputImage.fromFilePath(context, Uri.fromFile(file))
        } catch (error: Exception) {
            result.error("IMAGE_READ_FAILED", error.message ?: "无法读取图片", null)
            return
        }
        val barcodeTask = barcodeScanner.process(image)
        val faceTask = faceDetector.value.process(image)
        val textMode = chooseTextRecognitionMode(path, image.width, image.height)

        if (textMode == TextRecognitionMode.DIRECT) {
            val chineseTask = chineseRecognizer.process(image)
            val latinTask = latinRecognizer.process(image)
            Tasks.whenAllComplete(listOf(chineseTask, latinTask, barcodeTask, faceTask))
                .addOnSuccessListener(refinementExecutor) { completed ->
                    val failure = completed.firstOrNull { !it.isSuccessful }?.exception
                    if (failure != null) {
                        postError(result, "DETECTION_FAILED", failure.message ?: "本地识别失败")
                        return@addOnSuccessListener
                    }
                    try {
                        val chinese = completed[0].result as Text
                        val latin = completed[1].result as Text
                        val barcodes = completed[2].result as List<*>
                        val faces = completed[3].result as? List<*> ?: emptyList<Any>()
                        val textLines = buildTextLines(
                            listOf(
                                RecognizedText("chinese", chinese),
                                RecognizedText("latin", latin),
                            ),
                            offsetX = 0,
                            offsetY = 0,
                            scale = 1f,
                            imageWidth = image.width,
                            imageHeight = image.height,
                        )
                        postSuccess(
                            result,
                            buildResponse(image.width, image.height, textLines, barcodes, faces, path),
                        )
                    } catch (error: Exception) {
                        postError(
                            result,
                            "DETECTION_PARSE_FAILED",
                            error.message ?: "识别结果解析失败",
                        )
                    }
                }
                .addOnFailureListener(refinementExecutor) { error ->
                    postError(result, "DETECTION_FAILED", error.message ?: "本地识别失败")
                }
            return
        }

        Tasks.whenAllComplete(listOf(barcodeTask, faceTask))
            .addOnSuccessListener(refinementExecutor) { completed ->
                val failure = completed.firstOrNull { !it.isSuccessful }?.exception
                if (failure != null) {
                    postError(result, "DETECTION_FAILED", failure.message ?: "本地识别失败")
                    return@addOnSuccessListener
                }
                try {
                    val barcodes = completed[0].result as List<*>
                    val faces = completed[1].result as? List<*> ?: emptyList<Any>()
                    val textLines = when (textMode) {
                        TextRecognitionMode.TILED -> recognizeTextTiled(path, image.width, image.height)
                        TextRecognitionMode.UPSCALED -> recognizeTextUpscaled(path, image.width, image.height)
                        TextRecognitionMode.DIRECT -> emptyList()
                    }
                    postSuccess(
                        result,
                        buildResponse(image.width, image.height, textLines, barcodes, faces, path),
                    )
                } catch (error: Exception) {
                    postError(
                        result,
                        "DETECTION_FAILED",
                        error.message ?: "本地识别失败",
                    )
                }
            }
            .addOnFailureListener(refinementExecutor) { error ->
                postError(result, "DETECTION_FAILED", error.message ?: "本地识别失败")
            }
    }

    fun close() {
        chineseRecognizer.close()
        latinRecognizer.close()
        barcodeScanner.close()
        if (faceDetector.isInitialized()) faceDetector.value.close()
        refinementExecutor.shutdownNow()
    }

    private fun chooseTextRecognitionMode(
        path: String,
        imageWidth: Int,
        imageHeight: Int,
    ): TextRecognitionMode {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(path, bounds)
        if (bounds.outWidth != imageWidth || bounds.outHeight != imageHeight) {
            return TextRecognitionMode.DIRECT
        }
        val maxSide = max(imageWidth, imageHeight)
        val minSide = min(imageWidth, imageHeight)
        if (maxSide > TILE_TRIGGER_SIDE || imageHeight > imageWidth * 2.2) {
            return TextRecognitionMode.TILED
        }
        if (minSide in 1 until UPSCALE_TRIGGER_SHORT_SIDE && maxSide < 1800) {
            return TextRecognitionMode.UPSCALED
        }
        return TextRecognitionMode.DIRECT
    }

    private fun recognizeTextTiled(
        path: String,
        imageWidth: Int,
        imageHeight: Int,
    ): List<MappedTextLine> {
        val decoder = openRegionDecoder(path)
        val collected = mutableListOf<MappedTextLine>()
        try {
            val tiles = computeTiles(imageWidth, imageHeight)
            for (tileRect in tiles) {
                val decoded = decoder.decodeRegion(tileRect, BitmapFactory.Options()) ?: continue
                var working = decoded
                var scale = 1f
                try {
                    val tileShort = min(decoded.width, decoded.height)
                    val tileLong = max(decoded.width, decoded.height)
                    if (tileShort in 1 until 720 && tileLong < 1600) {
                        val candidateScale = min(2f, 1080f / tileShort)
                        val scaledW = (decoded.width * candidateScale).roundToInt().coerceAtLeast(1)
                        val scaledH = (decoded.height * candidateScale).roundToInt().coerceAtLeast(1)
                        if (max(scaledW, scaledH) <= 2048) {
                            working = Bitmap.createScaledBitmap(decoded, scaledW, scaledH, true)
                            scale = scaledW.toFloat() / decoded.width.toFloat()
                        }
                    }
                    val input = InputImage.fromBitmap(working, 0)
                    val chinese = Tasks.await(chineseRecognizer.process(input))
                    val latin = Tasks.await(latinRecognizer.process(input))
                    collected += buildTextLines(
                        listOf(
                            RecognizedText("chinese", chinese),
                            RecognizedText("latin", latin),
                        ),
                        offsetX = tileRect.left,
                        offsetY = tileRect.top,
                        scale = scale,
                        imageWidth = imageWidth,
                        imageHeight = imageHeight,
                    )
                } finally {
                    if (working !== decoded) working.recycle()
                    decoded.recycle()
                }
            }
        } finally {
            decoder.recycle()
        }
        return deduplicateTileLines(collected)
    }

    private fun recognizeTextUpscaled(
        path: String,
        imageWidth: Int,
        imageHeight: Int,
    ): List<MappedTextLine> {
        val decoded = BitmapFactory.decodeFile(path) ?: return emptyList()
        val shortSide = min(decoded.width, decoded.height)
        val longSide = max(decoded.width, decoded.height)
        val targetScale = min(2f, min(1440f / shortSide, 2400f / longSide))
        val scaledW = (decoded.width * targetScale).roundToInt().coerceAtLeast(1)
        val scaledH = (decoded.height * targetScale).roundToInt().coerceAtLeast(1)
        val scaled = Bitmap.createScaledBitmap(decoded, scaledW, scaledH, true)
        val actualScale = scaledW.toFloat() / decoded.width.toFloat()
        try {
            val input = InputImage.fromBitmap(scaled, 0)
            val chinese = Tasks.await(chineseRecognizer.process(input))
            val latin = Tasks.await(latinRecognizer.process(input))
            return buildTextLines(
                listOf(
                    RecognizedText("chinese", chinese),
                    RecognizedText("latin", latin),
                ),
                offsetX = 0,
                offsetY = 0,
                scale = actualScale,
                imageWidth = imageWidth,
                imageHeight = imageHeight,
            )
        } finally {
            if (scaled !== decoded) scaled.recycle()
            decoded.recycle()
        }
    }

    private fun openRegionDecoder(path: String): BitmapRegionDecoder {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            BitmapRegionDecoder.newInstance(path)
        } else {
            @Suppress("DEPRECATION")
            BitmapRegionDecoder.newInstance(path, false)
        }
    }

    private fun computeTiles(width: Int, height: Int): List<Rect> {
        val tileW = if (width > TILE_TRIGGER_SIDE) TILE_SIZE else width
        var tileH = if (height > TILE_TRIGGER_SIDE || height > width * 2.2) TILE_SIZE else height
        val overlap = TILE_OVERLAP
        val cols = if (tileW >= width) 1 else ceil((width - overlap).toDouble() / (tileW - overlap)).toInt().coerceAtLeast(1)
        var rows = if (tileH >= height) 1 else ceil((height - overlap).toDouble() / (tileH - overlap)).toInt().coerceAtLeast(1)
        if (cols * rows > MAX_TILES) {
            rows = (MAX_TILES / cols).coerceAtLeast(1)
            tileH = ceil(height.toDouble() / rows).toInt() + overlap
        }
        val xs = tileStarts(width, tileW, overlap)
        val ys = tileStarts(height, tileH, overlap)
        val result = ArrayList<Rect>(xs.size * ys.size)
        for (top in ys) {
            val bottom = min(top + tileH, height)
            for (left in xs) {
                val right = min(left + tileW, width)
                result += Rect(left, top, right, bottom)
            }
        }
        return result
    }

    private fun tileStarts(total: Int, tileSize: Int, overlap: Int): List<Int> {
        if (tileSize >= total) return listOf(0)
        val step = (tileSize - overlap).coerceAtLeast(1)
        val starts = mutableListOf<Int>()
        var pos = 0
        while (pos < total) {
            val clamped = min(pos, total - tileSize).coerceAtLeast(0)
            if (starts.isEmpty() || starts.last() != clamped) {
                starts += clamped
            }
            if (clamped + tileSize >= total) break
            pos += step
        }
        return starts
    }

    private fun deduplicateTileLines(lines: List<MappedTextLine>): List<MappedTextLine> {
        if (lines.size <= 1) return lines
        val sorted = lines.sortedWith(
            compareByDescending<MappedTextLine> { it.text.trim().length }
                .thenByDescending { it.confidence },
        )
        val kept = mutableListOf<MappedTextLine>()
        for (candidate in sorted) {
            val duplicated = kept.any { existing ->
                existing.recognizer == candidate.recognizer &&
                    rectOverlapScore(existing.bounds, candidate.bounds) >= 0.55
            }
            if (!duplicated) kept += candidate
        }
        return kept
    }

    private fun rectOverlapScore(a: Rect, b: Rect): Double {
        val left = max(a.left, b.left)
        val top = max(a.top, b.top)
        val right = min(a.right, b.right)
        val bottom = min(a.bottom, b.bottom)
        if (right <= left || bottom <= top) return 0.0
        val intersection = (right - left).toDouble() * (bottom - top).toDouble()
        val areaA = a.width().toDouble() * a.height().toDouble()
        val areaB = b.width().toDouble() * b.height().toDouble()
        val minArea = min(areaA, areaB)
        if (minArea <= 0.0) return 0.0
        val union = areaA + areaB - intersection
        val iou = if (union > 0.0) intersection / union else 0.0
        val containment = intersection / minArea
        return max(iou, containment * 0.8)
    }

    private fun buildTextLines(
        textResults: List<RecognizedText>,
        offsetX: Int,
        offsetY: Int,
        scale: Float,
        imageWidth: Int,
        imageHeight: Int,
    ): List<MappedTextLine> {
        val lines = mutableListOf<MappedTextLine>()
        for (recognized in textResults) {
            for (block in recognized.text.textBlocks) {
                for (line in block.lines) {
                    val rawBounds = line.boundingBox ?: continue
                    val mappedBounds = mapRect(rawBounds, offsetX, offsetY, scale, imageWidth, imageHeight)
                    if (mappedBounds.width() <= 0 || mappedBounds.height() <= 0) continue
                    val fragments = line.elements.mapNotNull { element ->
                        val elementBounds = element.boundingBox ?: return@mapNotNull null
                        val mappedElement = mapRect(elementBounds, offsetX, offsetY, scale, imageWidth, imageHeight)
                        mapOf(
                            "text" to element.text,
                            "rect" to rect(mappedElement),
                            "symbols" to element.symbols.mapNotNull { symbol ->
                                val symbolBounds = symbol.boundingBox ?: return@mapNotNull null
                                val mappedSymbol = mapRect(symbolBounds, offsetX, offsetY, scale, imageWidth, imageHeight)
                                mapOf(
                                    "text" to symbol.text,
                                    "rect" to rect(mappedSymbol),
                                )
                            },
                        )
                    }
                    lines += MappedTextLine(
                        recognizer = recognized.name,
                        text = line.text,
                        bounds = mappedBounds,
                        confidence = line.confidence.toDouble(),
                        fragments = fragments,
                    )
                }
            }
        }
        return lines
    }

    private fun mapRect(
        source: Rect,
        offsetX: Int,
        offsetY: Int,
        scale: Float,
        imageWidth: Int,
        imageHeight: Int,
    ): Rect {
        val left = ((source.left / scale).roundToInt() + offsetX).coerceIn(0, imageWidth)
        val top = ((source.top / scale).roundToInt() + offsetY).coerceIn(0, imageHeight)
        val right = ((source.right / scale).roundToInt() + offsetX).coerceIn(left, imageWidth)
        val bottom = ((source.bottom / scale).roundToInt() + offsetY).coerceIn(top, imageHeight)
        return Rect(left, top, right, bottom)
    }

    private fun buildResponse(
        imageWidth: Int,
        imageHeight: Int,
        textLines: List<MappedTextLine>,
        barcodes: List<*>,
        faces: List<*>,
        sourcePath: String,
    ): Map<String, Any?> = mapOf(
        "width" to imageWidth,
        "height" to imageHeight,
        "detections" to buildDetections(
            textLines,
            barcodes,
            faces,
            sourcePath,
            imageWidth,
            imageHeight,
        ),
    )

    private fun postSuccess(result: MethodChannel.Result, value: Any) {
        mainHandler.post { result.success(value) }
    }

    private fun postError(result: MethodChannel.Result, code: String, message: String) {
        mainHandler.post { result.error(code, message, null) }
    }

    private fun buildDetections(
        textLines: List<MappedTextLine>,
        barcodes: List<*>,
        faces: List<*>,
        sourcePath: String,
        imageWidth: Int,
        imageHeight: Int,
    ): List<Map<String, Any?>> {
        val detections = mutableListOf<Map<String, Any?>>()
        for (line in textLines) {
            detections += detection(
                "textLine",
                line.bounds,
                line.text,
                line.confidence,
                line.recognizer,
                line.fragments,
            )
        }
        for (item in barcodes) {
            val barcode = item as Barcode
            if (barcode.format == Barcode.FORMAT_QR_CODE) {
                val bounds = barcode.boundingBox ?: continue
                detections += detection("qrCode", bounds, null, 0.98)
            }
        }
        val existingBarcodeRects = barcodes.mapNotNull { item ->
            val barcode = item as Barcode
            val bounds = barcode.boundingBox
            if (barcode.format == Barcode.FORMAT_QR_CODE || bounds == null) {
                null
            } else if (bounds.left >= 0 && bounds.top >= 0 &&
                bounds.right <= imageWidth && bounds.bottom <= imageHeight
            ) {
                bounds
            } else {
                null
            }
        }
        val refinedBarcodeRects = BarcodeRegionDetector.detect(
            path = sourcePath,
            width = imageWidth,
            height = imageHeight,
        )
        for (bounds in BarcodeRegionDetector.merge(existingBarcodeRects, refinedBarcodeRects)) {
            detections += detection("barcode", bounds, null, 0.97)
        }
        for (item in faces) {
            val bounds = (item as com.google.mlkit.vision.face.Face).boundingBox
            detections += detection("face", bounds, null, 0.98)
        }
        return detections
    }

    private fun detection(
        kind: String,
        bounds: Rect,
        text: String?,
        confidence: Double,
        recognizer: String? = null,
        fragments: List<Map<String, Any?>> = emptyList(),
    ): Map<String, Any?> = mapOf(
        "kind" to kind,
        "text" to text,
        "confidence" to confidence,
        "recognizer" to recognizer,
        "rect" to rect(bounds),
        "fragments" to fragments,
    )

    private fun rect(bounds: Rect): Map<String, Int> = mapOf(
        "x" to bounds.left,
        "y" to bounds.top,
        "w" to bounds.width(),
        "h" to bounds.height(),
    )

    private enum class TextRecognitionMode { DIRECT, TILED, UPSCALED }

    private data class RecognizedText(
        val name: String,
        val text: Text,
    )

    private data class MappedTextLine(
        val recognizer: String,
        val text: String,
        val bounds: Rect,
        val confidence: Double,
        val fragments: List<Map<String, Any?>>,
    )

    companion object {
        private const val TILE_TRIGGER_SIDE = 2048
        private const val TILE_SIZE = 1600
        private const val TILE_OVERLAP = 240
        private const val MAX_TILES = 24
        private const val UPSCALE_TRIGGER_SHORT_SIDE = 900
    }
}
