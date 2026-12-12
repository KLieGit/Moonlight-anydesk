package com.limelight;

import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Context;
import android.graphics.Rect;
import android.graphics.drawable.GradientDrawable;
import android.os.Build;
import android.view.Gravity;
import android.view.InputDevice;
import android.view.KeyCharacterMap;
import android.view.KeyEvent;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewConfiguration;
import android.view.ViewGroup;
import android.view.WindowInsets;
import android.view.inputmethod.InputMethodManager;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.TextView;
import android.widget.Toast;

import com.limelight.kdesk.Keys;
import com.limelight.kdesk.Resume;
import com.limelight.kdesk.RadialMenuView;
import com.limelight.kdesk.RadialMenuView.Item;
import com.limelight.kdesk.Zoom;
import com.limelight.nvstream.input.KeyboardPacket;
import com.limelight.nvstream.jni.MoonBridge;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashSet;
import java.util.List;
import java.util.Set;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/**
 * Everything KDesk adds on top of a running stream: the radial menu (swipe from either side edge),
 * the bar and special keys above the keyboard, pinch zoom, and sliding the video while the keyboard is open.
 */
class KDeskOverlay {
    private static final int EDGE_DP = 28;
    private static final int PANEL_DP = 186;
    private static final int BAR_DP = 40;

    /** Normal delivery of a touch to the stream (java.util.function needs Android 7) */
    interface TouchTarget {
        boolean deliver(MotionEvent event);
    }

    private final Game game;
    private final View streamView;
    private final FrameLayout root;
    private final float dp;
    private final int slop;
    private final Keys keys = new Keys();
    private final ExecutorService sender = Executors.newSingleThreadExecutor();

    // Side-edge swipe
    private boolean fromEdge, fromLeft;
    private float edgeX, edgeY;
    private RadialMenuView menu;
    private boolean swallowGesture;

    // Keyboard
    private LinearLayout keyboard;      // bar + special keys panel, glued to the bottom
    private LinearLayout panel;
    private TextView comboButton, comboLabel;
    private final List<TextView> panelKeys = new ArrayList<>();
    private int imeHeight;
    private int maxShift;
    private final Set<Integer> swallowedKeys = new HashSet<>();

    // Two-finger slide of the video while the keyboard is open
    private float panStartY, panStartShift;
    private boolean panning;

    // Pinch zoom; "shift" is how far the keyboard pushed the video up (negative)
    private final Zoom zoom = new Zoom();
    private float shift;
    private float pinchStart = Float.NaN, pinchDistance, pinchX, pinchY, pinchStartX, pinchStartY;
    private boolean zooming;

    KDeskOverlay(Game game, View streamView) {
        this.game = game;
        this.streamView = streamView;
        this.root = (FrameLayout) streamView.getParent();
        this.dp = game.getResources().getDisplayMetrics().density;
        this.slop = ViewConfiguration.get(game).getScaledTouchSlop();
        streamView.setPivotX(0);
        streamView.setPivotY(0);
        watchKeyboard();
        excludeSystemBackGesture();
        // Turning the phone starts again from the whole screen
        root.addOnLayoutChangeListener((v, l, t, r, b, ol, ot, or, ob) -> {
            if (r - l != or - ol) {
                zoom.reset();
                v.post(this::layoutKeyboard);
            }
        });
    }

    private int px(float value) {
        return (int) (value * dp + 0.5f);
    }

    //region Radial menu and gestures

    // Otherwise Android's own "back" gesture would steal the swipes from the side edges
    private void excludeSystemBackGesture() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            root.addOnLayoutChangeListener((v, l, t, r, b, ol, ot, or, ob) ->
                    v.setSystemGestureExclusionRects(Arrays.asList(
                            new Rect(0, 0, px(EDGE_DP), v.getHeight()),
                            new Rect(v.getWidth() - px(EDGE_DP), 0, v.getWidth(), v.getHeight()))));
        }
    }

    // Touch coordinates are relative to the window, views to the root
    private float[] inRoot(MotionEvent event, int pointer) {
        int[] origin = new int[2];
        root.getLocationInWindow(origin);
        return new float[] {event.getX(pointer) - origin[0], event.getY(pointer) - origin[1]};
    }

    private boolean onKeyboardArea(float y) {
        return keyboard != null && keyboard.getVisibility() == View.VISIBLE && y >= keyboard.getY();
    }

    /** Called from Game.dispatchTouchEvent */
    boolean dispatchTouch(MotionEvent event, TouchTarget next) {
        if ((event.getSource() & InputDevice.SOURCE_TOUCHSCREEN) != InputDevice.SOURCE_TOUCHSCREEN) {
            return next.deliver(event);
        }
        int action = event.getActionMasked();
        boolean last = action == MotionEvent.ACTION_UP || action == MotionEvent.ACTION_CANCEL;
        float[] at = inRoot(event, 0);

        if (action == MotionEvent.ACTION_DOWN) {
            closeMenu();
            swallowGesture = false;
            panning = false;
            panStartY = Float.NaN;
            zooming = false;
            pinchStart = Float.NaN;
            fromLeft = at[0] <= px(EDGE_DP);
            fromEdge = (fromLeft || at[0] >= root.getWidth() - px(EDGE_DP)) && !onKeyboardArea(at[1]);
            edgeX = at[0];
            edgeY = at[1];
            return next.deliver(event);
        }

        if (menu != null) {
            if (action == MotionEvent.ACTION_UP) {
                Runnable picked = menu.picked();
                closeMenu();
                if (picked != null) {
                    picked.run();
                }
            } else if (action == MotionEvent.ACTION_CANCEL) {
                closeMenu();
                swallowGesture = true;
            } else {
                menu.track(at[0], at[1]);
            }
            return true;
        }

        if (fromEdge && action == MotionEvent.ACTION_MOVE && event.getPointerCount() == 1) {
            float inwards = fromLeft ? at[0] - edgeX : edgeX - at[0];
            if (inwards > slop && inwards > Math.abs(at[1] - edgeY)) {
                fromEdge = false;
                cancel(event, next);
                openMenu(at[1]);
                return true;
            }
        } else if (action != MotionEvent.ACTION_MOVE) {
            fromEdge = false;
        }

        if (swallowGesture) {
            return true;
        }
        if (pinch(event, next)) {
            return true;
        }
        if (maxShift > 0 && pan(event, next)) {
            return true;
        }
        if (last) {
            panning = false;
        }
        return next.deliver(event);
    }

    // Tells the stream to forget the gesture it has been receiving (no click, no scroll)
    private static void cancel(MotionEvent event, TouchTarget next) {
        MotionEvent cancel = MotionEvent.obtain(event);
        cancel.setAction(MotionEvent.ACTION_CANCEL);
        next.deliver(cancel);
        cancel.recycle();
    }

    private void openMenu(float y) {
        menu = new RadialMenuView(game, menuItems());
        root.addView(menu, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT));
        menu.showAt(y, root.getWidth(), root.getHeight(), fromLeft);
    }

    private void closeMenu() {
        if (menu != null) {
            root.removeView(menu);
            menu = null;
        }
    }

    private Item[] menuItems() {
        final boolean stats = game.isStatsShown();
        final boolean gamepad = game.isGamepadShown();
        final boolean confined = game.isMouseConfined();
        // The protocol doesn't tell us how many screens the PC has, so offer 3
        Item[] screens = new Item[3];
        for (int i = 0; i < screens.length; i++) {
            final int index = i;
            screens[i] = Item.number(String.valueOf(i + 1), "Écran " + (i + 1), () -> {
                Resume.screen = index;
                send(Keys.screen(index), (byte) 0);
            });
        }
        return new Item[] {
                Item.menu(R.drawable.kd_settings, "Paramètres de session",
                        Item.action(R.drawable.kd_stats, stats ? "Masquer les statistiques" : "Afficher les statistiques",
                                () -> game.setStatsShown(!stats)),
                        Item.action(R.drawable.kd_desktop,
                                confined ? "Souris libre (pour les jeux)" : "Souris limitée à cet écran",
                                () -> game.setMouseConfined(!confined))),
                Item.menu(R.drawable.kd_screen, "Sélectionner le moniteur distant", screens),
                Item.menu(R.drawable.kd_keyboard, "Clavier et manette",
                        Item.action(R.drawable.kd_keyboard, "Clavier", this::toggleKeyboard),
                        Item.action(R.drawable.kd_paste, "Coller le texte du téléphone", this::paste),
                        Item.action(R.drawable.kd_gamepad, gamepad ? "Masquer la manette" : "Afficher la manette",
                                () -> {
                                    resetZoom(); // the buttons sit on the video's edges
                                    game.setGamepadShown(!gamepad);
                                    bringKeyboardToFront();
                                })),
                Item.menu(R.drawable.kd_bolt, "Actions",
                        key(R.drawable.kd_tasks, "Gestionnaire des tâches", Keys.CTRL, Keys.SHIFT, Keys.ESC),
                        key(R.drawable.kd_switch, "Alt+Tab", Keys.ALT, Keys.TAB),
                        key(R.drawable.kd_start, "Menu Démarrer", Keys.WIN),
                        key(R.drawable.kd_folder, "Explorateur de fichiers", Keys.WIN, 'E'),
                        key(R.drawable.kd_desktop, "Afficher le bureau", Keys.WIN, 'D'),
                        key(R.drawable.kd_lock, "Verrouiller la session", Keys.WIN, 'L'),
                        key(R.drawable.kd_close_window, "Fermer la fenêtre", Keys.ALT, Keys.F4)),
                Item.action(R.drawable.kd_close, "Fermer la session", game::finish),
        };
    }

    // The phone's clipboard, typed on the PC (\r is the Enter key there)
    private void paste() {
        ClipboardManager clipboard = (ClipboardManager) game.getSystemService(Context.CLIPBOARD_SERVICE);
        ClipData clip = clipboard.getPrimaryClip();
        CharSequence text = clip == null || clip.getItemCount() == 0 ? null : clip.getItemAt(0).coerceToText(game);
        if (text == null || text.length() == 0) {
            Toast.makeText(game, "Rien à coller : copie d'abord du texte sur le téléphone", Toast.LENGTH_SHORT).show();
            return;
        }
        game.sendText(text.toString().replace("\r\n", "\r").replace('\n', '\r'));
    }

    /** The stream just started: put back the PC screen of the session being resumed */
    void connected() {
        if (Resume.resuming && Resume.screen > 0) {
            send(Keys.screen(Resume.screen), (byte) 0);
        } else if (!Resume.resuming) {
            Resume.screen = 0;
        }
        Resume.resuming = false;
    }

    private Item key(int icon, String title, final int... combo) {
        return Item.action(icon, title, () -> send(Keys.combo(combo), (byte) 0));
    }

    //endregion
    //region Sending keys

    /** A character typed on the phone keyboard that must reach the PC as text */
    boolean typesText(KeyEvent event) {
        return Keys.typesText(event.getUnicodeChar(), event.getDeviceId() == KeyCharacterMap.VIRTUAL_KEYBOARD,
                event.isCtrlPressed() || event.isAltPressed() || event.isMetaPressed() || keys.hasHeld());
    }

    // One thread so that sequences never interleave; the pauses let Windows register each key
    private void send(final Keys.Sequence sequence, final byte lastKeyFlags) {
        if (sequence.isEmpty() || sender.isShutdown()) {
            return;
        }
        sender.execute(() -> {
            // The flags apply to the last key pressed
            int target = -1;
            for (Keys.Event e : sequence) {
                if (e.down) {
                    target = e.vk;
                }
            }
            for (Keys.Event e : sequence) {
                game.sendKey((short) (0x8000 | e.vk),
                        e.down ? KeyboardPacket.KEY_DOWN : KeyboardPacket.KEY_UP,
                        e.vk == target ? lastKeyFlags : (byte) 0);
                try {
                    Thread.sleep(30);
                } catch (InterruptedException ex) {
                    return;
                }
            }
        });
    }

    /**
     * In "+" mode, the next key typed on the phone keyboard completes the combination.
     * @return true if the event was used here
     */
    boolean interceptKey(KeyEvent event, boolean down, short translated) {
        int code = event.getKeyCode();
        if (!down) {
            return swallowedKeys.remove(code);
        }
        if (!keys.comboMode() || code == KeyEvent.KEYCODE_BACK) {
            return false;
        }
        if (KeyEvent.isModifierKey(code)) {
            // The auto-capital of the phone keyboard must not turn Ctrl+Z into Ctrl+Shift+Z
            swallowedKeys.add(code);
            return true;
        }
        if (translated == 0) {
            return false;
        }
        swallowedKeys.add(code);
        // NON_NORMALIZED: let the PC apply its own layout (AZERTY)
        send(keys.tap(translated & 0xFF), MoonBridge.SS_KBE_FLAG_NON_NORMALIZED);
        refreshKeys();
        return true;
    }

    //endregion
    //region Keyboard

    private InputMethodManager inputMethods() {
        return (InputMethodManager) game.getSystemService(Context.INPUT_METHOD_SERVICE);
    }

    private boolean panelShown() {
        return panel != null && panel.getVisibility() == View.VISIBLE;
    }

    void toggleKeyboard() {
        if (imeHeight > 0 || panelShown()) {
            closeKeyboard();
        } else {
            streamView.requestFocus();
            inputMethods().toggleSoftInput(0, 0);
        }
    }

    private void closeKeyboard() {
        if (panel != null) {
            panel.setVisibility(View.GONE);
        }
        inputMethods().hideSoftInputFromWindow(streamView.getWindowToken(), 0);
        layoutKeyboard();
    }

    /** Back button: closes the special keys panel first */
    boolean closePanel() {
        if (!panelShown()) {
            return false;
        }
        closeKeyboard();
        return true;
    }

    // The activity is full screen, so Android doesn't resize it for us: we follow the keyboard ourselves
    private void watchKeyboard() {
        final View decor = game.getWindow().getDecorView();
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            decor.setOnApplyWindowInsetsListener((v, insets) -> {
                setImeHeight(insets.getInsets(WindowInsets.Type.ime()).bottom);
                return v.onApplyWindowInsets(insets);
            });
        } else {
            decor.getViewTreeObserver().addOnGlobalLayoutListener(() -> {
                Rect visible = new Rect();
                decor.getWindowVisibleDisplayFrame(visible);
                int covered = decor.getHeight() - visible.bottom;
                setImeHeight(covered > px(100) ? covered : 0);
            });
        }
        // Some versions do shrink the content: place the bar again when that happens
        root.addOnLayoutChangeListener((v, l, t, r, b, ol, ot, or, ob) -> {
            if (b - t != ob - ot && imeHeight > 0) {
                v.post(this::layoutKeyboard);
            }
        });
    }

    // How much of the stream's container the phone keyboard hides
    private int hiddenByIme() {
        if (imeHeight == 0) {
            return 0;
        }
        int[] origin = new int[2];
        root.getLocationInWindow(origin);
        int imeTop = game.getWindow().getDecorView().getHeight() - imeHeight;
        return Math.max(0, origin[1] + root.getHeight() - imeTop);
    }

    private void setImeHeight(int height) {
        if (height == imeHeight) {
            return;
        }
        boolean appeared = imeHeight == 0;
        imeHeight = height;
        if (appeared && height > 0 && panel != null) {
            panel.setVisibility(View.GONE);
        }
        // Not from inside a layout pass
        root.post(this::layoutKeyboard);
    }

    // Shows or hides the bar, places it above the phone keyboard and slides the video
    private void layoutKeyboard() {
        boolean open = imeHeight > 0 || panelShown();
        if (open && keyboard == null) {
            buildKeyboard();
        }
        int covered = 0;
        if (keyboard != null) {
            keyboard.setVisibility(open ? View.VISIBLE : View.GONE);
            if (open) {
                FrameLayout.LayoutParams params = (FrameLayout.LayoutParams) keyboard.getLayoutParams();
                params.bottomMargin = panelShown() ? 0 : hiddenByIme();
                keyboard.setLayoutParams(params);
                covered = params.bottomMargin + px(BAR_DP) + (panelShown() ? px(PANEL_DP) : 0);
                bringKeyboardToFront();
            } else {
                // Nothing may stay stuck down on the PC once the keyboard is gone
                send(keys.releaseHeld(), (byte) 0);
                if (keys.comboMode()) {
                    keys.toggleCombo();
                }
                refreshKeys();
            }
        }
        maxShift = Keys.keyboardShift(root.getHeight(), streamView.getBottom(), covered);
        slide(-maxShift);
    }

    private void bringKeyboardToFront() {
        if (keyboard != null) {
            keyboard.bringToFront();
        }
    }

    private void slide(float y) {
        shift = y;
        place();
    }

    private void place() {
        streamView.setScaleX(zoom.scale);
        streamView.setScaleY(zoom.scale);
        streamView.setTranslationX(zoom.x);
        streamView.setTranslationY(shift + zoom.y);
    }

    void resetZoom() {
        zoom.reset();
        place();
    }

    // Two fingers: spreading them zooms; once zoomed, dragging them moves the picture.
    // Not zoomed, a plain two-finger drag still scrolls on the PC.
    private boolean pinch(MotionEvent event, TouchTarget next) {
        int action = event.getActionMasked();
        if (event.getPointerCount() != 2 || game.isGamepadShown() || onKeyboardArea(inRoot(event, 0)[1])) {
            return zooming;
        }
        float[] a = inRoot(event, 0), b = inRoot(event, 1);
        float distance = (float) Math.hypot(a[0] - b[0], a[1] - b[1]);
        float x = (a[0] + b[0]) / 2, y = (a[1] + b[1]) / 2;
        if (action == MotionEvent.ACTION_POINTER_DOWN) {
            pinchStart = pinchDistance = distance;
            pinchStartX = pinchX = x;
            pinchStartY = pinchY = y;
        } else if (action == MotionEvent.ACTION_MOVE && !Float.isNaN(pinchStart)) {
            if (!zooming && !panning) {
                int what = Zoom.gesture(Math.abs(distance - pinchStart),
                        (float) Math.hypot(x - pinchStartX, y - pinchStartY), slop);
                if (what == Zoom.PINCH || what == Zoom.DRAG && zoom.scale > 1) {
                    zooming = true;
                    cancel(event, next);
                } else if (what == Zoom.DRAG) {
                    // Scrolling the PC (or sliding above the keyboard): no zoom until the fingers lift
                    pinchStart = Float.NaN;
                }
            }
            if (zooming && pinchDistance > 0) {
                int width = streamView.getWidth(), height = streamView.getHeight();
                zoom.pinch(distance / pinchDistance, x - streamView.getLeft(), y - streamView.getTop() - shift,
                        width, height);
                float before = zoom.y;
                zoom.move(x - pinchX, y - pinchY, width, height);
                // What the zoom can't absorb slides the video above the keyboard
                shift = Math.max(-maxShift, Math.min(0, shift + (y - pinchY) - (zoom.y - before)));
                place();
            }
            pinchDistance = distance;
            pinchX = x;
            pinchY = y;
        }
        return zooming;
    }

    // Two-finger vertical drag while the keyboard is open (like AnyDesk)
    private boolean pan(MotionEvent event, TouchTarget next) {
        int action = event.getActionMasked();
        if (event.getPointerCount() >= 3 && panning) {
            // A third finger while sliding is not a middle click
            swallowGesture = true;
            return true;
        }
        if (event.getPointerCount() != 2 || onKeyboardArea(inRoot(event, 0)[1])) {
            return panning;
        }
        float y = (event.getY(0) + event.getY(1)) / 2;
        if (action == MotionEvent.ACTION_POINTER_DOWN) {
            panStartY = y;
            panStartShift = shift;
        } else if (action == MotionEvent.ACTION_MOVE && !Float.isNaN(panStartY)) {
            // While the pinch has not made up its mind, wait
            if (!panning && Float.isNaN(pinchStart) && Math.abs(y - panStartY) > slop) {
                panning = true;
                cancel(event, next);
            }
            if (panning) {
                slide(Math.max(-maxShift, Math.min(0, panStartShift + y - panStartY)));
            }
        }
        return panning;
    }

    private TextView keyView(String text, int color, View.OnClickListener onClick) {
        TextView key = new TextView(game);
        key.setText(text);
        key.setTextSize(14);
        key.setGravity(Gravity.CENTER);
        key.setSingleLine();
        key.setTextColor(0xFF000000);
        GradientDrawable background = new GradientDrawable();
        background.setColor(color);
        background.setCornerRadius(px(6));
        key.setBackground(background);
        // Clickable but not focusable: the focus stays on the stream, or the phone keyboard would close
        key.setOnClickListener(onClick);
        key.setFocusable(false);
        return key;
    }

    private void buildKeyboard() {
        keyboard = new LinearLayout(game);
        keyboard.setOrientation(LinearLayout.VERTICAL);
        keyboard.setBackgroundColor(0xFFD1D1D6);
        keyboard.setClickable(true); // taps between keys must not click on the PC

        LinearLayout bar = new LinearLayout(game);
        bar.setPadding(px(8), px(3), px(8), px(3));
        TextView specialButton = keyView("⌘", 0, v -> togglePanel());
        specialButton.setContentDescription("Touches spéciales");
        specialButton.setTextSize(18);
        comboButton = keyView("+", 0, v -> {
            keys.toggleCombo();
            refreshKeys();
        });
        comboButton.setContentDescription("Combinaison de touches");
        comboButton.setTextSize(22);
        comboLabel = new TextView(game);
        comboLabel.setTextColor(0xFF000000);
        comboLabel.setGravity(Gravity.CENTER_VERTICAL);
        comboLabel.setPadding(px(8), 0, 0, 0);
        TextView hide = keyView("⌨ ▾", 0, v -> closeKeyboard());
        hide.setContentDescription("Fermer le clavier");
        bar.addView(specialButton, new LinearLayout.LayoutParams(px(48), ViewGroup.LayoutParams.MATCH_PARENT));
        bar.addView(comboButton, new LinearLayout.LayoutParams(px(48), ViewGroup.LayoutParams.MATCH_PARENT));
        bar.addView(comboLabel, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1));
        bar.addView(hide, new LinearLayout.LayoutParams(px(64), ViewGroup.LayoutParams.MATCH_PARENT));
        keyboard.addView(bar, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, px(BAR_DP)));

        // Label and Windows virtual-key code, 9 columns
        Object[][] rows = {
                {"Esc", 0x1B, "F1", 0x70, "F2", 0x71, "F3", 0x72, "F4", 0x73, "⌫", 0x08, "Ins", 0x2D, "Home", 0x24, "PgUp", 0x21},
                {"Tab", 0x09, "F5", 0x74, "F6", 0x75, "F7", 0x76, "F8", 0x77, "⏎", 0x0D, "Del", 0x2E, "End", 0x23, "PgDn", 0x22},
                {"Caps", 0x14, "F9", 0x78, "F10", 0x79, "F11", 0x7A, "F12", 0x7B, "↑", 0x26, "PrtSc", 0x2C, "ScrLk", 0x91, "NumLk", 0x90},
                {"⇧", 0xA0, "Ctrl", 0xA2, "Alt", 0xA4, "Win", 0x5B, "←", 0x25, "↓", 0x28, "→", 0x27, "AltGr", 0xA5, "", 0},
        };
        panel = new LinearLayout(game);
        panel.setOrientation(LinearLayout.VERTICAL);
        panel.setPadding(px(4), 0, px(4), px(4));
        panel.setVisibility(View.GONE);
        panelKeys.clear();
        for (Object[] row : rows) {
            LinearLayout line = new LinearLayout(game);
            for (int i = 0; i + 1 < row.length; i += 2) {
                final int vk = (Integer) row[i + 1];
                TextView key = keyView((String) row[i], keyColor(vk), v -> {
                    send(keys.tap(vk), (byte) 0);
                    refreshKeys();
                });
                key.setTag(vk);
                key.setVisibility(vk == 0 ? View.INVISIBLE : View.VISIBLE); // keeps the columns aligned
                LinearLayout.LayoutParams cell = new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1);
                cell.setMargins(px(2.5f), px(2.5f), px(2.5f), px(2.5f));
                line.addView(key, cell);
                panelKeys.add(key);
            }
            panel.addView(line, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1));
        }
        keyboard.addView(panel, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, px(PANEL_DP)));

        root.addView(keyboard, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.BOTTOM));
    }

    // Swaps the phone keyboard with the F-keys / arrows / modifiers panel
    private void togglePanel() {
        if (panelShown()) {
            panel.setVisibility(View.GONE);
            inputMethods().toggleSoftInput(0, 0);
        } else {
            panel.setVisibility(View.VISIBLE);
            inputMethods().hideSoftInputFromWindow(streamView.getWindowToken(), 0);
            layoutKeyboard();
        }
    }

    // The AnyDesk colors
    private static int keyColor(int vk) {
        if (vk >= 0x70 && vk <= 0x7B) {
            return 0xFF789DCB; // F1-F12
        }
        if (vk >= 0x25 && vk <= 0x28) {
            return 0xFFFF6962; // arrows
        }
        if (vk == Keys.TAB || vk == Keys.SHIFT || vk == Keys.ENTER || vk == Keys.BACKSPACE) {
            return 0xFF77BF77;
        }
        if (vk == Keys.CAPS) {
            return 0xFFAAF0AA;
        }
        if ((vk >= 0x21 && vk <= 0x24) || vk == 0x2C || vk == 0x2D || vk == 0x2E || vk == 0x90 || vk == 0x91) {
            return 0xFFFCFD96; // navigation block
        }
        return 0xFFFFFFFF; // Esc, Ctrl, Alt, Win, AltGr
    }

    // Lights the held and queued keys, lists the queue next to "+"
    private void refreshKeys() {
        if (keyboard == null) {
            return;
        }
        comboLabel.setText(keys.queuedText());
        ((GradientDrawable) comboButton.getBackground()).setColor(keys.comboMode() ? 0xFF8E8E93 : 0);
        for (TextView key : panelKeys) {
            int vk = (Integer) key.getTag();
            boolean active = keys.isActive(vk);
            ((GradientDrawable) key.getBackground()).setColor(active ? 0xFF555555 : keyColor(vk));
            key.setTextColor(active ? 0xFFFFFFFF : 0xFF000000);
        }
    }

    //endregion

    void destroy() {
        sender.shutdown();
    }
}
