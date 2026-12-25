package org.skald;

import android.graphics.Insets;
import android.os.Build;
import android.os.Bundle;
import android.view.View;
import android.view.WindowInsets;
import android.view.WindowInsetsController;

import org.libsdl.app.SDLActivity;

/** The activity of a Skald app: SDL's, and what SDL does not tell native code. */
public class SkaldActivity extends SDLActivity {
    /** The px at the window's edges under the system's bars, the camera and the on-screen keyboard. */
    private static native void nativeEdges(int left, int top, int right, int bottom);

    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        if (mBrokenLibraries) return;
        getWindow().getDecorView().setOnApplyWindowInsetsListener((view, insets) -> {
            if (Build.VERSION.SDK_INT >= 30) {
                Insets i = insets.getInsets(WindowInsets.Type.systemBars() | WindowInsets.Type.displayCutout() | WindowInsets.Type.ime());
                nativeEdges(i.left, i.top, i.right, i.bottom);
            } else {
                nativeEdges(insets.getSystemWindowInsetLeft(), insets.getSystemWindowInsetTop(), insets.getSystemWindowInsetRight(), insets.getSystemWindowInsetBottom());
            }
            return view.onApplyWindowInsets(insets);
        });
    }

    /** Whether the system's bars show dark on what the app draws under them (called by native code). */
    public void setDarkIcons(boolean dark) {
        runOnUiThread(() -> {
            View decor = getWindow().getDecorView();
            if (Build.VERSION.SDK_INT >= 30) {
                int both = WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS | WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS;
                decor.getWindowInsetsController().setSystemBarsAppearance(dark ? both : 0, both);
            } else {
                int both = View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR | View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR;
                decor.setSystemUiVisibility(dark ? decor.getSystemUiVisibility() | both : decor.getSystemUiVisibility() & ~both);
            }
        });
    }

    @Override
    protected void onDestroy() {
        boolean over = isFinishing();
        super.onDestroy();
        // The app's main has returned: the next start is a new process, as on a desktop.
        if (over) System.exit(0);
    }
}
