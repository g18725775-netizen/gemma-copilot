package com.gemmakitt.butler

import android.accessibilityservice.AccessibilityService
import android.view.KeyEvent

/**
 * Global hardware-key capture (accessibility key filtering) used for
 * push-to-talk. The Black Shark 4's magnetic pop-up shoulder triggers report
 * as key events; verify their exact keycodes on-device (log below) and add
 * them to TRIGGER_KEYCODES. Volume-down is enabled by default as a reliable
 * fallback PTT key.
 */
class TriggerKeyService : AccessibilityService() {

    companion object {
        // TODO(device): run M0 harness, read logged keycodes from the
        // shoulder triggers, append them here.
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
