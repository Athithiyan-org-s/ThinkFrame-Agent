package com.thinkframe.mobile

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Column
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.platform.LocalContext

// Generic local-only alert for an observed transition; no push or background task.
object RunNotifications {
    private const val CHANNEL = "thinkframe_run_updates"
    private const val NOTIFICATION = 701
    fun allowed(context:Context):Boolean {
        val manager=context.getSystemService(NotificationManager::class.java) ?: return false
        return manager.areNotificationsEnabled() &&
            (Build.VERSION.SDK_INT<33 || context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)==PackageManager.PERMISSION_GRANTED)
    }
    fun post(context:Context) {
        if(!allowed(context))return
        try {
            val manager=context.getSystemService(NotificationManager::class.java) ?: return
            manager.createNotificationChannel(NotificationChannel(CHANNEL,"Saved run updates",NotificationManager.IMPORTANCE_DEFAULT))
            if(manager.getNotificationChannel(CHANNEL)?.importance==NotificationManager.IMPORTANCE_NONE)return
            val notification=Notification.Builder(context,CHANNEL)
                .setSmallIcon(android.R.drawable.ic_dialog_info)
                .setContentTitle("ThinkFrame")
                .setContentText("A saved run has an update. Open ThinkFrame to view it.")
                .setVisibility(Notification.VISIBILITY_PRIVATE)
                .setAutoCancel(true)
                .build()
            manager.notify(NOTIFICATION,notification)
        } catch(_:SecurityException) { /* Permission can be revoked between checks. */ }
    }
    fun clear(context:Context) {
        context.getSystemService(NotificationManager::class.java)?.cancel(NOTIFICATION)
    }
}

@Composable
fun RunNotificationControl(enabled:Boolean,onChange:(Boolean)->Unit) {
    val context=LocalContext.current
    var notice by remember { mutableStateOf("") }
    val permission=rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        val allowed=granted&&RunNotifications.allowed(context)
        onChange(allowed)
        notice=if(allowed)"Alerts enabled for this open run screen." else "Notification permission unavailable."
    }
    Column {
        OutlinedButton({
            if(enabled){onChange(false);RunNotifications.clear(context);notice="Run alerts disabled."}
            else if(RunNotifications.allowed(context)){onChange(true);notice="Alerts enabled for this open run screen."}
            else if(Build.VERSION.SDK_INT>=33 && context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)!=PackageManager.PERMISSION_GRANTED){
                permission.launch(Manifest.permission.POST_NOTIFICATIONS)
            }else notice="Notifications are disabled in device settings."
        }) { Text(if(enabled)"Disable local run alerts" else "Enable local run alerts") }
        Text("Device-only alerts for runs followed here. No private content or background notifications.")
        if(notice.isNotEmpty())Text(notice)
    }
}
