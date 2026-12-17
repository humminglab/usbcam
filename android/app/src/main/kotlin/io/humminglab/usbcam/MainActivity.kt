package io.humminglab.usbcam

import android.content.ContentValues
import android.hardware.usb.UsbManager
import android.util.Log
import android.os.Environment
import android.provider.MediaStore
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "usbcam").setMethodCallHandler { call, result ->
            when (call.method) {
                "keepScreenOn" -> {
                    if (call.arguments as Boolean) window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    else window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    result.success(null)
                }
                "saveJpeg" -> {
                    try {
                        saveJpeg(call.argument<ByteArray>("bytes")!!, call.argument<String>("name")!!)
                        result.success(null)
                    } catch (e: Exception) {
                        result.error("save_failed", e.message, null)
                    }
                }
                // Every attached USB device, for explaining why no UVC camera was found.
                "usbDevices" -> result.success(usbDevices())
                else -> result.notImplemented()
            }
        }
    }

    private fun usbDevices(): List<String> {
        val usb = getSystemService(USB_SERVICE) as UsbManager
        return usb.deviceList.values.map { d ->
            val ifaces = (0 until d.interfaceCount).map { "0x%02X".format(d.getInterface(it).interfaceClass) }.distinct()
            "VID_%04X&PID_%04X %s (장치 클래스 0x%02X, 인터페이스 클래스 %s)".format(
                d.vendorId, d.productId, d.productName ?: d.deviceName, d.deviceClass, ifaces.joinToString(","),
            ).also { Log.i("usbcam", "USB device: $it") }
        }
    }

    // MediaStore insert into Pictures/UsbCam: no storage permission needed on Android 10+.
    private fun saveJpeg(bytes: ByteArray, name: String) {
        val values = ContentValues().apply {
            put(MediaStore.Images.Media.DISPLAY_NAME, name)
            put(MediaStore.Images.Media.MIME_TYPE, "image/jpeg")
            put(MediaStore.Images.Media.RELATIVE_PATH, Environment.DIRECTORY_PICTURES + "/UsbCam")
            put(MediaStore.Images.Media.IS_PENDING, 1)
        }
        val resolver = contentResolver
        val uri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
            ?: throw IllegalStateException("MediaStore insert failed")
        try {
            resolver.openOutputStream(uri)!!.use { it.write(bytes) }
            values.clear()
            values.put(MediaStore.Images.Media.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
        } catch (e: Exception) {
            resolver.delete(uri, null, null)
            throw e
        }
    }
}
