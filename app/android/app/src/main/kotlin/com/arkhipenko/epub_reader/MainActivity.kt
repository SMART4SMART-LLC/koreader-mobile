package com.arkhipenko.epub_reader

import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var folders: FolderAccess? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Storage calls from the Dart side (lib/library/folder_access.dart).
        val access = FolderAccess(this)
        folders = access
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "epub_reader/storage").setMethodCallHandler(access)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (folders?.onActivityResult(requestCode, resultCode, data) != true) {
            super.onActivityResult(requestCode, resultCode, data)
        }
    }
}
