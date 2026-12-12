package com.limelight.kdesk;

import android.app.Activity;
import android.content.Intent;

/**
 * Leaving the app stops the stream (Android takes the video surface away). This remembers the session
 * and starts it again, on the same PC screen, as soon as the user comes back.
 */
public final class Resume {
    private static Intent session;

    /** PC screen chosen in the menu (0 = the first one) */
    public static int screen;
    /** The stream being started is that remembered session */
    public static boolean resuming;

    public static void leaving(Intent intent) {
        session = intent;
    }

    public static void check(Activity activity) {
        Intent intent = session;
        session = null;
        if (intent != null) {
            resuming = true;
            activity.startActivity(intent);
        }
    }
}
