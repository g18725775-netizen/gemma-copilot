package com.gemmakitt.butler

import android.accessibilityservice.AccessibilityService
import android.view.KeyEvent

/**
 * Global hardware-key capture (accessibility key filtering) used for
 * push-to-talk. Volume-down is enabled by default as a reliable PTT key on
 * Android phones; you can add device-specific hardware keycodes to
 * TRIGGER_KEYCODES after checking the keycode logs on your device.
 */
class TriggerKeyService : AccessibilityService() {

    companion object {
        // TODO(device): optionally append device-specific hardware PTT
        // keycodes here.
        val TRIGGER_KEYCODES = setOf(KeyEvent.KEYCODE_VOLUME_DOWN)
    }

    override fun onKeyEvent(event: KeyEvent): Boolean {
        if (event.action == KeyEvent.ACTION_DOWN && event.keyCode in TRIGGER_KEYCODES) {
            VoiceBus.push(mapOf("event" to "ptt", "keyCode" to event.keyCode))
            return true
        }
        return false
    }

    override fun onAccessibilityEvent(event: android.view.accessibility.AccessibilityEvent?) {}

    override fun onInterrupt() {}
}
