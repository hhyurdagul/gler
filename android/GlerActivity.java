package org.gler;

import android.content.pm.ApplicationInfo;
import android.graphics.Color;
import android.graphics.Insets;
import android.os.Build;
import android.os.Bundle;
import android.view.View;
import android.view.Window;
import android.view.WindowInsets;
import android.view.WindowInsetsController;
import android.view.inputmethod.InputMethodManager;

import dalvik.system.BaseDexClassLoader;

import org.libsdl.app.SDLActivity;

/** The activity of a Gler app: SDL's, and what SDL does not tell native code. */
@SuppressWarnings("deprecation") // (what Android 10 has instead)
public class GlerActivity extends SDLActivity {
    /** The px at the window's edges under the system's bars, the camera and the on-screen keyboard. */
    private static native void nativeEdges(int left, int top, int right, int bottom);

    /** Android 10: the window lies under the system's bars (later ones are asked otherwise). */
    private static final int UNDER_BARS = View.SYSTEM_UI_FLAG_LAYOUT_STABLE | View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN | View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION;

    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        if (mBrokenLibraries) return;
        // The app draws on the whole screen, whatever the version (from Android
        // 15 on the system insists), and native code keeps clear of the edges.
        Window window = getWindow();
        View decor = window.getDecorView();
        if (Build.VERSION.SDK_INT >= 30) window.setDecorFitsSystemWindows(false);
        else decor.getViewTreeObserver().addOnGlobalLayoutListener(() -> {
            // (Again when it is lost: SDL sets flags of its own as it makes its window.)
            int flags = decor.getSystemUiVisibility();
            if ((flags & UNDER_BARS) != UNDER_BARS) decor.setSystemUiVisibility(flags | UNDER_BARS);
        });
        window.setStatusBarColor(Color.TRANSPARENT);
        window.setNavigationBarColor(Color.TRANSPARENT);
        window.setNavigationBarContrastEnforced(false);
        // With a real keyboard Android lightens the view that has the focus: all of the app.
        mSurface.setDefaultFocusHighlightEnabled(false);
        decor.setOnApplyWindowInsetsListener((view, insets) -> {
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
                decor.setSystemUiVisibility(UNDER_BARS | (dark ? View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR | View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR : 0));
            }
        });
    }

    /** What the keyboard knows of the text before the caret holds no more (called by native code). */
    public void restartInput() {
        runOnUiThread(() -> {
            if (mTextEdit != null) getSystemService(InputMethodManager.class).restartInput(mTextEdit);
        });
    }

    /** A build to try takes the app's options as an app on a desktop does: am start ... --esa args --gpu,off */
    @Override
    protected String[] getArguments() {
        boolean debuggable = (getApplicationInfo().flags & ApplicationInfo.FLAG_DEBUGGABLE) != 0;
        String[] args = debuggable ? getIntent().getStringArrayExtra("args") : null;
        return args != null ? args : new String[0];
    }

    /** SDL is in the app's own library, or beside it. */
    @Override
    protected String[] getLibraries() {
        boolean beside = ((BaseDexClassLoader) getClassLoader()).findLibrary("SDL3") != null;
        return beside ? new String[] {"SDL3", "main"} : new String[] {"main"};
    }

    @Override
    protected void onDestroy() {
        boolean over = isFinishing();
        super.onDestroy();
        // The app's main has returned: the next start is a new process, as on a desktop.
        if (over) System.exit(0);
    }
}
