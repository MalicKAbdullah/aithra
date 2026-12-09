package dev.abdullah.aithra

import android.service.notification.NotificationListenerService

/**
 * Reads no notification. It exists because Android lets an app list the
 * active media sessions (what is playing, where, and control it) only if the
 * app has an enabled notification listener.
 * https://developer.android.com/reference/android/media/session/MediaSessionManager#getActiveSessions(android.content.ComponentName)
 */
class MediaAccessService : NotificationListenerService()
