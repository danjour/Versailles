// See versailles_hyprland.h.
#define _GNU_SOURCE
#include "versailles_hyprland.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/input-event-codes.h>
#include <linux/netlink.h>
#include <linux/rtnetlink.h>
#include <linux/sock_diag.h>
#include <linux/unix_diag.h>
#include <math.h>
#include <poll.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#include <wayland-client.h>
#include <xkbcommon/xkbcommon.h>

// -------------------------------------------------------------- protocols ----
// The part of each protocol up to the last thing used here, as `wayland-scanner` would write it: no package has them compiled.

static const struct wl_interface shortcut_interface, lock_interface, pointer_interface, keyboard_interface, offer_interface, device_interface,
    source_interface, session_interface, frame_interface;
static const struct wl_interface *const plain[8];
#define COUNT(list) (int)(sizeof(list) / sizeof *(list))

static const struct wl_message pointer_manager_requests[] = {
    {"create_virtual_pointer", "?on", (const struct wl_interface *[]){&wl_seat_interface, &pointer_interface}},
};
static const struct wl_interface pointer_manager_interface = {"zwlr_virtual_pointer_manager_v1", 1, COUNT(pointer_manager_requests), pointer_manager_requests, 0, NULL};

enum { POINTER_MOTION_ABSOLUTE = 1, POINTER_BUTTON, POINTER_AXIS, POINTER_FRAME, POINTER_AXIS_SOURCE };
static const struct wl_message pointer_requests[] = {
    {"motion", "uff", (const struct wl_interface **)plain}, {"motion_absolute", "uuuuu", (const struct wl_interface **)plain},
    {"button", "uuu", (const struct wl_interface **)plain}, {"axis", "uuf", (const struct wl_interface **)plain},
    {"frame", "", (const struct wl_interface **)plain}, {"axis_source", "u", (const struct wl_interface **)plain},
};
static const struct wl_interface pointer_interface = {"zwlr_virtual_pointer_v1", 1, COUNT(pointer_requests), pointer_requests, 0, NULL};

static const struct wl_message keyboard_manager_requests[] = {
    {"create_virtual_keyboard", "on", (const struct wl_interface *[]){&wl_seat_interface, &keyboard_interface}},
};
static const struct wl_interface keyboard_manager_interface = {"zwp_virtual_keyboard_manager_v1", 1, COUNT(keyboard_manager_requests), keyboard_manager_requests, 0, NULL};

enum { KEYBOARD_KEYMAP, KEYBOARD_KEY, KEYBOARD_MODIFIERS, KEYBOARD_DESTROY };
static const struct wl_message keyboard_requests[] = {
    {"keymap", "uhu", (const struct wl_interface **)plain}, {"key", "uuu", (const struct wl_interface **)plain},
    {"modifiers", "uuuu", (const struct wl_interface **)plain}, {"destroy", "", (const struct wl_interface **)plain},
};
static const struct wl_interface keyboard_interface = {"zwp_virtual_keyboard_v1", 1, COUNT(keyboard_requests), keyboard_requests, 0, NULL};

// A screen, as a source of pictures; a session, which tells how large and in which formats they are; and each picture.
static const struct wl_message sources_requests[] = {
    {"create_source", "no", (const struct wl_interface *[]){&source_interface, &wl_output_interface}},
};
static const struct wl_interface sources_interface = {"ext_output_image_capture_source_manager_v1", 1, COUNT(sources_requests), sources_requests, 0, NULL};

static const struct wl_message source_requests[] = {{"destroy", "", (const struct wl_interface **)plain}};
static const struct wl_interface source_interface = {"ext_image_capture_source_v1", 1, COUNT(source_requests), source_requests, 0, NULL};

static const struct wl_message camera_requests[] = {
    {"create_session", "nou", (const struct wl_interface *[]){&session_interface, &source_interface, NULL}},
};
static const struct wl_interface camera_interface = {"ext_image_copy_capture_manager_v1", 1, COUNT(camera_requests), camera_requests, 0, NULL};

enum { SESSION_CREATE_FRAME, SESSION_DESTROY };
static const struct wl_message session_requests[] = {
    {"create_frame", "n", (const struct wl_interface *[]){&frame_interface}}, {"destroy", "", (const struct wl_interface **)plain},
};
static const struct wl_message session_events[] = {
    {"buffer_size", "uu", (const struct wl_interface **)plain}, {"shm_format", "u", (const struct wl_interface **)plain},
    {"dmabuf_device", "a", (const struct wl_interface **)plain}, {"dmabuf_format", "ua", (const struct wl_interface **)plain},
    {"done", "", (const struct wl_interface **)plain}, {"stopped", "", (const struct wl_interface **)plain},
};
static const struct wl_interface session_interface = {"ext_image_copy_capture_session_v1", 1, COUNT(session_requests), session_requests, COUNT(session_events), session_events};

enum { FRAME_DESTROY, FRAME_ATTACH_BUFFER, FRAME_DAMAGE_BUFFER, FRAME_CAPTURE };
static const struct wl_message frame_requests[] = {
    {"destroy", "", (const struct wl_interface **)plain}, {"attach_buffer", "o", (const struct wl_interface *[]){&wl_buffer_interface}},
    {"damage_buffer", "iiii", (const struct wl_interface **)plain}, {"capture", "", (const struct wl_interface **)plain},
};
static const struct wl_message frame_events[] = {
    {"transform", "u", (const struct wl_interface **)plain}, {"damage", "iiii", (const struct wl_interface **)plain},
    {"presentation_time", "uuu", (const struct wl_interface **)plain}, {"ready", "", (const struct wl_interface **)plain},
    {"failed", "u", (const struct wl_interface **)plain},
};
static const struct wl_interface frame_interface = {"ext_image_copy_capture_frame_v1", 1, COUNT(frame_requests), frame_requests, COUNT(frame_events), frame_events};

static const struct wl_message clipboard_requests[] = {
    // What it makes is never made here.
    {"create_data_source", "n", (const struct wl_interface *[]){NULL}},
    {"get_data_device", "no", (const struct wl_interface *[]){&device_interface, &wl_seat_interface}},
};
static const struct wl_interface clipboard_interface = {"ext_data_control_manager_v1", 1, COUNT(clipboard_requests), clipboard_requests, 0, NULL};

static const struct wl_message device_events[] = {
    {"data_offer", "n", (const struct wl_interface *[]){&offer_interface}}, {"selection", "?o", (const struct wl_interface *[]){&offer_interface}},
    {"finished", "", (const struct wl_interface **)plain}, {"primary_selection", "?o", (const struct wl_interface *[]){&offer_interface}},
};
static const struct wl_interface device_interface = {"ext_data_control_device_v1", 1, 0, NULL, COUNT(device_events), device_events};

enum { OFFER_RECEIVE, OFFER_DESTROY };
static const struct wl_message offer_requests[] = {
    {"receive", "sh", (const struct wl_interface **)plain}, {"destroy", "", (const struct wl_interface **)plain},
};
static const struct wl_message offer_events[] = {{"offer", "s", (const struct wl_interface **)plain}};
static const struct wl_interface offer_interface = {"ext_data_control_offer_v1", 1, COUNT(offer_requests), offer_requests, COUNT(offer_events), offer_events};

static const struct wl_message shortcuts_requests[] = {
    {"register_shortcut", "nssss", (const struct wl_interface *[]){&shortcut_interface, NULL, NULL, NULL, NULL}},
};
static const struct wl_interface shortcuts_interface = {"hyprland_global_shortcuts_manager_v1", 1, COUNT(shortcuts_requests), shortcuts_requests, 0, NULL};

static const struct wl_message shortcut_events[] = {
    {"pressed", "uuu", (const struct wl_interface **)plain}, {"released", "uuu", (const struct wl_interface **)plain},
};
static const struct wl_interface shortcut_interface = {"hyprland_global_shortcut_v1", 1, 0, NULL, COUNT(shortcut_events), shortcut_events};

enum { LOCKS_GET_NOTIFICATION = 1 };
static const struct wl_message locks_requests[] = {
    {"destroy", "", (const struct wl_interface **)plain}, {"get_lock_notification", "n", (const struct wl_interface *[]){&lock_interface}},
};
static const struct wl_interface locks_interface = {"hyprland_lock_notifier_v1", 1, COUNT(locks_requests), locks_requests, 0, NULL};

static const struct wl_message lock_events[] = {
    {"locked", "", (const struct wl_interface **)plain}, {"unlocked", "", (const struct wl_interface **)plain},
};
static const struct wl_interface lock_interface = {"hyprland_lock_notification_v1", 1, 0, NULL, COUNT(lock_events), lock_events};

// ------------------------------------------------------------- connection ----

typedef struct Screen {
    struct Screen *next;
    struct wl_proxy *output;
    uint32_t global;
    char *name;
} Screen;

typedef struct {
    struct wl_proxy *proxy;
    struct xkb_keymap *map;
} Keyboard;

// Everything below, and all that is sent and read, is of who holds `mutex`.
static pthread_mutex_t mutex = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t changed;
static struct wl_display *display;
static struct wl_proxy *seat, *shm, *pointer_manager, *keyboard_manager, *sources, *camera, *clipboard, *shortcuts, *locks, *pointer;
static Screen *screens;
static struct xkb_context *xkb;
static Keyboard keyboard;
static char *layout_now;
static void (*tell)(int what);
static int told;
// How many of each kind this program is about to cause. Hyprland says them before it answers `settle`.
static int own_keys, own_escapes, own_clicks;
static uintptr_t asked, answered;
static struct wl_proxy *copied;
static int copied_is_text;
static unsigned copies;

static struct wl_proxy *make(struct wl_proxy *from, uint32_t request, const struct wl_interface *interface, void *first, void *second, void *third) {
    union wl_argument arguments[3] = {{.o = first}, {.o = second}, {.o = third}};
    return wl_proxy_marshal_array_flags(from, request, interface, wl_proxy_get_version(from), 0, arguments);
}
#define SEND(proxy, request, flags, ...) wl_proxy_marshal_flags(proxy, request, NULL, wl_proxy_get_version(proxy), flags, ##__VA_ARGS__)

static uint32_t now(void) {
    struct timespec time;
    clock_gettime(CLOCK_MONOTONIC, &time);
    return (uint32_t)(time.tv_sec * 1000 + time.tv_nsec / 1000000);
}

static struct timespec in_seconds(int seconds) {
    struct timespec time;
    clock_gettime(CLOCK_MONOTONIC, &time);
    time.tv_sec += seconds;
    return time;
}

static void settled(void *data, struct wl_callback *callback, uint32_t serial) {
    (void)serial;
    answered = (uintptr_t)data;
    wl_callback_destroy(callback);
    pthread_cond_broadcast(&changed);
}
static const struct wl_callback_listener settled_listener = {settled};

/// Until Hyprland has done all that was asked of it.
static int settle(void) {
    if (!display) return 0;
    const uintptr_t mine = ++asked;
    struct wl_callback *callback = wl_display_sync(display);
    if (!callback) return 0;
    wl_callback_add_listener(callback, &settled_listener, (void *)mine);
    wl_display_flush(display);
    const struct timespec end = in_seconds(2);
    while (display && answered < mine && pthread_cond_timedwait(&changed, &mutex, &end) == 0) {}
    // What did not come by now never will.
    own_keys = own_escapes = own_clicks = 0;
    return display && answered >= mine;
}

static void pressed(void *data, struct wl_proxy *shortcut, uint32_t high, uint32_t low, uint32_t nanoseconds) {
    (void)shortcut, (void)high, (void)low, (void)nanoseconds;
    const int what = (int)(intptr_t)data;
    int *own = what == VERSAILLES_HYPRLAND_KEY ? &own_keys : what == VERSAILLES_HYPRLAND_ESCAPE ? &own_escapes : what == VERSAILLES_HYPRLAND_CLICK ? &own_clicks : NULL;
    if (own && *own > 0) --*own;
    else told |= what;
}
static void released(void *data, struct wl_proxy *shortcut, uint32_t high, uint32_t low, uint32_t nanoseconds) {
    (void)data, (void)shortcut, (void)high, (void)low, (void)nanoseconds;
}
static const struct { void (*pressed)(void *, struct wl_proxy *, uint32_t, uint32_t, uint32_t), (*released)(void *, struct wl_proxy *, uint32_t, uint32_t, uint32_t); }
    shortcut_listener = {pressed, released};

static void locked(void *data, struct wl_proxy *lock) { (void)data, (void)lock; told |= VERSAILLES_HYPRLAND_LOCKED; }
static void unlocked(void *data, struct wl_proxy *lock) { (void)data, (void)lock; told |= VERSAILLES_HYPRLAND_UNLOCKED; }
static const struct { void (*locked)(void *, struct wl_proxy *), (*unlocked)(void *, struct wl_proxy *); } lock_listener = {locked, unlocked};

// ---------------------------------------------------------------- screens ----

static void screen_geometry(void *data, struct wl_output *output, int32_t x, int32_t y, int32_t width, int32_t height, int32_t subpixel,
                            const char *make, const char *model, int32_t transform) {
    (void)data, (void)output, (void)x, (void)y, (void)width, (void)height, (void)subpixel, (void)make, (void)model, (void)transform;
}
static void screen_mode(void *data, struct wl_output *output, uint32_t flags, int32_t width, int32_t height, int32_t refresh) {
    (void)data, (void)output, (void)flags, (void)width, (void)height, (void)refresh;
}
static void screen_done(void *data, struct wl_output *output) { (void)data, (void)output; }
static void screen_scale(void *data, struct wl_output *output, int32_t scale) { (void)data, (void)output, (void)scale; }
static void screen_name(void *data, struct wl_output *output, const char *name) {
    (void)output;
    Screen *screen = data;
    free(screen->name);
    screen->name = strdup(name);
}
static void screen_description(void *data, struct wl_output *output, const char *description) { (void)data, (void)output, (void)description; }
static const struct wl_output_listener screen_listener = {screen_geometry, screen_mode, screen_done, screen_scale, screen_name, screen_description};

// -------------------------------------------------------------- clipboard ----

static void offered(void *data, struct wl_proxy *offer, const char *type) {
    (void)data;
    // GTK, Qt, the browsers and the old programs name it in different ways.
    const int is_text = strncmp(type, "text/plain", 10) == 0 || strcmp(type, "UTF8_STRING") == 0;
    if (is_text && !wl_proxy_get_user_data(offer)) wl_proxy_set_user_data(offer, strdup(type));
}
static const struct { void (*offer)(void *, struct wl_proxy *, const char *); } offer_listener = {offered};

static void forget(struct wl_proxy *offer) {
    if (!offer) return;
    free(wl_proxy_get_user_data(offer));
    SEND(offer, OFFER_DESTROY, WL_MARSHAL_FLAG_DESTROY);
}
static void new_offer(void *data, struct wl_proxy *device, struct wl_proxy *offer) {
    (void)data, (void)device;
    wl_proxy_add_listener(offer, (void (**)(void))&offer_listener, NULL);
}
static void selected(void *data, struct wl_proxy *device, struct wl_proxy *offer) {
    (void)data, (void)device;
    forget(copied);
    copied = offer;
    copied_is_text = offer && wl_proxy_get_user_data(offer);
    ++copies;
}
static void finished(void *data, struct wl_proxy *device) { (void)data, (void)device; }
static void selected_by_mouse(void *data, struct wl_proxy *device, struct wl_proxy *offer) { (void)data, (void)device; forget(offer); }
static const struct {
    void (*offer)(void *, struct wl_proxy *, struct wl_proxy *), (*selection)(void *, struct wl_proxy *, struct wl_proxy *);
    void (*finished)(void *, struct wl_proxy *), (*primary)(void *, struct wl_proxy *, struct wl_proxy *);
} device_listener = {new_offer, selected, finished, selected_by_mouse};

unsigned versailles_hyprland_copies(void) {
    pthread_mutex_lock(&mutex);
    const unsigned count = copies;
    pthread_mutex_unlock(&mutex);
    return count;
}

int versailles_hyprland_copied(char **text) {
    int ends[2];
    pthread_mutex_lock(&mutex);
    if (!copied || !copied_is_text || pipe2(ends, O_CLOEXEC) != 0) {
        const int answer = copied ? -1 : 0;
        pthread_mutex_unlock(&mutex);
        return answer;
    }
    SEND(copied, OFFER_RECEIVE, 0, (const char *)wl_proxy_get_user_data(copied), ends[1]);
    wl_display_flush(display);
    pthread_mutex_unlock(&mutex);
    close(ends[1]);
    // The program it was copied from writes it, and may be busy or gone.
    enum { MOST = 1 << 20 };
    char *whole = malloc(MOST + 1);
    size_t size = 0;
    struct pollfd wait = {ends[0], POLLIN, 0};
    ssize_t count = -1;
    while (whole && size < MOST && poll(&wait, 1, 800) > 0 && (count = read(ends[0], whole + size, MOST - size)) > 0) size += (size_t)count;
    close(ends[0]);
    if (!whole || count < 0) {
        free(whole);
        return -1;
    }
    whole[size] = 0;
    *text = whole;
    return 1;
}

// ------------------------------------------------------------------ mouse ----

int versailles_hyprland_move(double x, double y, double width, double height) {
    if (!(width > 0 && height > 0)) return 0;
    // In hundredths, for a screen that shows everything a quarter larger has places between two points.
    const double scale = 100;
    x = fmin(fmax(x, 0), width);
    y = fmin(fmax(y, 0), height);
    pthread_mutex_lock(&mutex);
    int done = 0;
    if (pointer) {
        // Hyprland only looks again at what is under the mouse when it moves. Resting there already, it would still be on
        // what has just let it through, and a click of the program would answer the program's own question.
        for (int beside = 1; beside >= 0; --beside) {
            SEND(pointer, POINTER_MOTION_ABSOLUTE, 0, now(), (uint32_t)lround((x >= 1 ? x - beside : x + beside) * scale), (uint32_t)lround(y * scale),
                 (uint32_t)lround(width * scale), (uint32_t)lround(height * scale));
            SEND(pointer, POINTER_FRAME, 0);
        }
        done = settle();
    }
    pthread_mutex_unlock(&mutex);
    return done;
}

int versailles_hyprland_button(int button, int down) {
    pthread_mutex_lock(&mutex);
    int done = 0;
    if (pointer) {
        if (down) ++own_clicks;
        SEND(pointer, POINTER_BUTTON, 0, now(), (uint32_t)(button == 3 ? BTN_RIGHT : button == 2 ? BTN_MIDDLE : BTN_LEFT), (uint32_t)(down ? 1 : 0));
        SEND(pointer, POINTER_FRAME, 0);
        done = settle();
    }
    pthread_mutex_unlock(&mutex);
    return done;
}

int versailles_hyprland_scroll(double dx, double dy) {
    pthread_mutex_lock(&mutex);
    int done = 0;
    if (pointer) {
        const double way[2] = {dy, dx};
        SEND(pointer, POINTER_AXIS_SOURCE, 0, (uint32_t)WL_POINTER_AXIS_SOURCE_WHEEL);
        // A click of the wheel is 15 for Hyprland, which works out the clicks by itself.
        for (uint32_t axis = 0; axis < 2; ++axis) if (way[axis] != 0) SEND(pointer, POINTER_AXIS, 0, now(), axis, wl_fixed_from_double(way[axis] * 1.5));
        SEND(pointer, POINTER_FRAME, 0);
        done = settle();
    }
    pthread_mutex_unlock(&mutex);
    return done;
}

// ------------------------------------------------------------------- keys ----

typedef struct {
    uint32_t code; // As the kernel counts them, 8 below XKB.
    uint32_t held, group;
} Key;

static int bits(uint32_t mask) { return __builtin_popcount(mask); }
static int is_keypad(xkb_keysym_t symbol) { return symbol >= XKB_KEY_KP_Space && symbol <= XKB_KEY_KP_Equal; }

/// The key that gives a symbol, or a character, with the fewest others held: the first layout before the others, and the main
/// keys before the ones beside them.
static int find(struct xkb_keymap *map, xkb_keysym_t symbol, uint32_t character, Key *key) {
    int best = -1;
    // Programs do not get the codes above 255.
    const xkb_keycode_t last = xkb_keymap_max_keycode(map) < 255 ? xkb_keymap_max_keycode(map) : 255;
    for (xkb_keycode_t code = xkb_keymap_min_keycode(map); code <= last; ++code) {
        for (xkb_layout_index_t group = 0; group < xkb_keymap_num_layouts_for_key(map, code); ++group) {
            for (xkb_level_index_t level = 0; level < xkb_keymap_num_levels_for_key(map, code, group); ++level) {
                const xkb_keysym_t *symbols;
                if (xkb_keymap_key_get_syms_by_level(map, code, group, level, &symbols) != 1) continue;
                if (symbols[0] != symbol && !(character && xkb_keysym_to_utf32(symbols[0]) == character)) continue;
                xkb_mod_mask_t masks[8];
                const size_t count = xkb_keymap_key_get_mods_for_level(map, code, group, level, masks, 8);
                for (size_t i = 0; i < count; ++i) {
                    const int cost = (int)group * 100 + is_keypad(symbols[0]) * 50 + bits(masks[i]);
                    if (best >= 0 && cost >= best) continue;
                    best = cost;
                    *key = (Key){code - 8, masks[i], group};
                }
            }
        }
    }
    return best >= 0;
}

static uint32_t modifier(struct xkb_keymap *map, xkb_keysym_t symbol) {
    const char *name = symbol == XKB_KEY_Control_L || symbol == XKB_KEY_Control_R ? XKB_MOD_NAME_CTRL
        : symbol == XKB_KEY_Shift_L || symbol == XKB_KEY_Shift_R ? XKB_MOD_NAME_SHIFT
        : symbol == XKB_KEY_Alt_L ? XKB_MOD_NAME_ALT
        : symbol == XKB_KEY_Super_L || symbol == XKB_KEY_Super_R ? XKB_MOD_NAME_LOGO : NULL;
    const xkb_mod_index_t index = name ? xkb_keymap_mod_get_index(map, name) : XKB_MOD_INVALID;
    return index == XKB_MOD_INVALID ? 0 : 1u << index;
}

/// Takes over the keymap.
static Keyboard new_keyboard(struct xkb_keymap *map) {
    Keyboard made = {NULL, map};
    char *text = map ? xkb_keymap_get_as_string(map, XKB_KEYMAP_FORMAT_TEXT_V1) : NULL;
    const size_t size = text ? strlen(text) + 1 : 0;
    const int file = text ? memfd_create("versailles-keys", MFD_CLOEXEC) : -1;
    if (file >= 0 && write(file, text, size) == (ssize_t)size) {
        made.proxy = make(keyboard_manager, 0, &keyboard_interface, seat, NULL, NULL);
        if (made.proxy) SEND(made.proxy, KEYBOARD_KEYMAP, 0, (uint32_t)WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1, file, (uint32_t)size);
        // The file goes with the message.
        wl_display_flush(display);
    }
    if (file >= 0) close(file);
    free(text);
    return made;
}

static void drop(Keyboard *old) {
    if (old->proxy) SEND(old->proxy, KEYBOARD_DESTROY, WL_MARSHAL_FLAG_DESTROY);
    xkb_keymap_unref(old->map);
    *old = (Keyboard){NULL, NULL};
}

int versailles_hyprland_keyboard(const char *rules, const char *model, const char *layout, const char *variant, const char *options) {
    pthread_mutex_lock(&mutex);
    char *names = NULL;
    if (!display || asprintf(&names, "%s|%s|%s|%s|%s", rules, model, layout, variant, options) < 0) {
        pthread_mutex_unlock(&mutex);
        return 0;
    }
    if (!keyboard.proxy || !layout_now || strcmp(names, layout_now) != 0) {
        const struct xkb_rule_names wanted = {rules, model, layout, variant, options};
        drop(&keyboard);
        keyboard = new_keyboard(xkb_keymap_new_from_names(xkb, &wanted, XKB_KEYMAP_COMPILE_NO_FLAGS));
        free(layout_now);
        layout_now = names;
        names = NULL;
    }
    free(names);
    const int done = keyboard.proxy != NULL;
    pthread_mutex_unlock(&mutex);
    return done;
}

static int tap(const Keyboard *board, Key key, uint32_t held) {
    SEND(board->proxy, KEYBOARD_MODIFIERS, 0, key.held | held, 0u, 0u, key.group);
    ++own_keys;
    const xkb_keysym_t *symbols;
    if (xkb_keymap_key_get_syms_by_level(board->map, key.code + 8, key.group, 0, &symbols) == 1 && symbols[0] == XKB_KEY_Escape) ++own_escapes;
    SEND(board->proxy, KEYBOARD_KEY, 0, now(), key.code, 1u);
    SEND(board->proxy, KEYBOARD_KEY, 0, now(), key.code, 0u);
    // Let go of before anything else is pressed, by this program or by the person.
    SEND(board->proxy, KEYBOARD_MODIFIERS, 0, 0u, 0u, 0u, key.group);
    return settle();
}

int versailles_hyprland_keys(const uint32_t *symbols, size_t count) {
    pthread_mutex_lock(&mutex);
    int done = keyboard.proxy != NULL;
    uint32_t held = 0;
    Key keys[8];
    size_t taps = 0;
    for (size_t i = 0; done && i < count; ++i) {
        const uint32_t mask = modifier(keyboard.map, symbols[i]);
        held |= mask;
        if (!mask) done = taps < 8 && find(keyboard.map, symbols[i], 0, &keys[taps++]);
    }
    if (taps == 0) done = 0;
    for (size_t i = 0; done && i < taps; ++i) done = tap(&keyboard, keys[i], held);
    pthread_mutex_unlock(&mutex);
    return done;
}

// Letters the person's keyboard does not have go on the letter and number keys of another one, for programs also look at the
// place of a key: a letter on the place of Esc would be Esc.
static const uint8_t places[] = {16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 30, 31, 32, 33, 34, 35, 36, 37, 38, 44, 45, 46, 47, 48, 49, 50, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11};
enum { PLACES = sizeof places };

static struct xkb_keymap *keymap_of(const uint32_t *letters, size_t count) {
    char *text = NULL;
    size_t size = 0;
    FILE *out = open_memstream(&text, &size);
    if (!out) return NULL;
    fputs("xkb_keymap { xkb_keycodes { minimum = 8; maximum = 255;", out);
    for (size_t i = 0; i < count; ++i) fprintf(out, " <V%d> = %d;", places[i], places[i] + 8);
    fputs(" }; xkb_types { include \"complete\" }; xkb_compatibility { include \"complete\" }; xkb_symbols {", out);
    for (size_t i = 0; i < count; ++i) fprintf(out, " key <V%d> { [ U%04X ] };", places[i], letters[i]);
    fputs(" }; };", out);
    fclose(out);
    struct xkb_keymap *map = text ? xkb_keymap_new_from_string(xkb, text, XKB_KEYMAP_FORMAT_TEXT_V1, XKB_KEYMAP_COMPILE_NO_FLAGS) : NULL;
    free(text);
    return map;
}

static const char *next_letter(const char *text, uint32_t *letter) {
    const unsigned char first = (unsigned char)*text;
    const int more = first >= 0xF0 ? 3 : first >= 0xE0 ? 2 : first >= 0xC0 ? 1 : 0;
    *letter = more ? first & (0x3F >> more) : first;
    ++text;
    for (int i = 0; i < more && *text; ++i, ++text) *letter = *letter << 6 | ((unsigned char)*text & 0x3F);
    return text;
}

int versailles_hyprland_type(const char *text, int shift_lines) {
    pthread_mutex_lock(&mutex);
    int done = keyboard.proxy != NULL;
    Keyboard extra = {NULL, NULL};
    const char *covered = text; // Up to where the letters of `extra` go.
    while (done && *text) {
        uint32_t letter;
        const char *rest = next_letter(text, &letter);
        Key key;
        if (letter == '\r' && *rest == '\n') {
            text = rest;
            continue;
        }
        if (letter == '\n' || letter == '\r') {
            done = find(keyboard.map, XKB_KEY_Return, 0, &key) && tap(&keyboard, key, shift_lines ? modifier(keyboard.map, XKB_KEY_Shift_L) : 0);
        } else if (letter == '\t') {
            done = find(keyboard.map, XKB_KEY_Tab, 0, &key) && tap(&keyboard, key, 0);
        } else if (letter < 0x20 || letter == 0x7F) {
            done = 0;
        } else if (find(keyboard.map, xkb_utf32_to_keysym(letter), letter, &key)) {
            done = tap(&keyboard, key, 0);
        } else {
            if (text >= covered) {
                // As many of the missing ones that come next as there are places for. A new keyboard for each lot: a
                // program is told of new keys when the keyboard is another, not when the same one changes.
                uint32_t letters[PLACES];
                size_t count = 0;
                for (covered = text; *covered;) {
                    uint32_t each;
                    const char *after = next_letter(covered, &each);
                    Key known;
                    size_t at = 0;
                    if (each >= 0x20 && each != 0x7F && !find(keyboard.map, xkb_utf32_to_keysym(each), each, &known)) {
                        while (at < count && letters[at] != each) ++at;
                        if (at == PLACES) break;
                        if (at == count) letters[count++] = each;
                    }
                    covered = after;
                }
                drop(&extra);
                extra = new_keyboard(keymap_of(letters, count));
            }
            done = extra.proxy && find(extra.map, xkb_utf32_to_keysym(letter), letter, &key) && tap(&extra, key, 0);
        }
        text = rest;
    }
    if (extra.proxy) {
        // The last keyboard used is the one input methods copy: it must be the person's.
        SEND(keyboard.proxy, KEYBOARD_MODIFIERS, 0, 1u, 0u, 0u, 0u);
        SEND(keyboard.proxy, KEYBOARD_MODIFIERS, 0, 0u, 0u, 0u, 0u);
        settle();
    }
    drop(&extra);
    pthread_mutex_unlock(&mutex);
    return done;
}

static uint32_t unread_in(int kernel, uint32_t socket) {
    struct {
        struct nlmsghdr head;
        struct unix_diag_req body;
    } question = {
        {sizeof question, SOCK_DIAG_BY_FAMILY, NLM_F_REQUEST, 0, 0},
        {.sdiag_family = AF_UNIX, .udiag_states = ~0u, .udiag_ino = socket, .udiag_show = UDIAG_SHOW_RQLEN, .udiag_cookie = {~0u, ~0u}},
    };
    _Alignas(struct nlmsghdr) char answer[1024];
    if (send(kernel, &question, sizeof question, 0) != sizeof question) return 0;
    const ssize_t size = recv(kernel, answer, sizeof answer, 0);
    const struct nlmsghdr *head = (const struct nlmsghdr *)answer;
    if (size <= 0 || !NLMSG_OK(head, size) || head->nlmsg_type != SOCK_DIAG_BY_FAMILY) return 0; // Not a socket of this kind.
    const struct rtattr *part = (const struct rtattr *)((const char *)NLMSG_DATA(head) + NLMSG_ALIGN(sizeof(struct unix_diag_msg)));
    long left = (long)head->nlmsg_len - NLMSG_LENGTH(sizeof(struct unix_diag_msg));
    for (; RTA_OK(part, left); part = RTA_NEXT(part, left)) {
        if (part->rta_type == UNIX_DIAG_RQLEN) return ((const struct unix_diag_rqlen *)RTA_DATA(part))->udiag_rqueue;
    }
    return 0;
}

uint32_t versailles_hyprland_unread(int pid) {
    char path[32];
    snprintf(path, sizeof path, "/proc/%d/fd", pid);
    DIR *files = opendir(path);
    const int kernel = files ? socket(AF_NETLINK, SOCK_DGRAM | SOCK_CLOEXEC, NETLINK_SOCK_DIAG) : -1;
    uint32_t most = 0;
    for (const struct dirent *each; kernel >= 0 && (each = readdir(files));) {
        struct stat file;
        if (each->d_name[0] == '.' || fstatat(dirfd(files), each->d_name, &file, 0) != 0 || !S_ISSOCK(file.st_mode)) continue;
        const uint32_t unread = unread_in(kernel, (uint32_t)file.st_ino);
        if (unread > most) most = unread;
    }
    if (kernel >= 0) close(kernel);
    if (files) closedir(files);
    return most;
}

int versailles_hyprland_key_name(uint32_t symbol, uint32_t character, char *name, size_t size) {
    const xkb_keysym_t found = symbol ? symbol : xkb_utf32_to_keysym(character);
    return found != XKB_KEY_NoSymbol && xkb_keysym_get_name(found, name, size) > 0;
}

// ---------------------------------------------------------------- picture ----

typedef struct {
    uint32_t width, height, format;
    int shifts[3], depth; // Where red, green and blue start in a pixel, and how many bits each has: 0 for no format known here.
    int state; // 1 when the above is known, 2 when the picture is there, -1 when it will not be
} Shot;

static void shot_size(void *data, struct wl_proxy *session, uint32_t width, uint32_t height) {
    (void)session;
    Shot *shot = data;
    shot->width = width;
    shot->height = height;
}
static void shot_format(void *data, struct wl_proxy *session, uint32_t format) {
    (void)session;
    Shot *shot = data;
    const int deep = format == WL_SHM_FORMAT_XRGB2101010 || format == WL_SHM_FORMAT_ARGB2101010 || format == WL_SHM_FORMAT_XBGR2101010 || format == WL_SHM_FORMAT_ABGR2101010;
    const int blue_first = format == WL_SHM_FORMAT_XBGR8888 || format == WL_SHM_FORMAT_ABGR8888 || format == WL_SHM_FORMAT_XBGR2101010 || format == WL_SHM_FORMAT_ABGR2101010;
    if (shot->depth || (!deep && !blue_first && format != WL_SHM_FORMAT_XRGB8888 && format != WL_SHM_FORMAT_ARGB8888)) return;
    shot->format = format;
    shot->depth = deep ? 10 : 8;
    shot->shifts[0] = blue_first ? 0 : 2 * shot->depth;
    shot->shifts[1] = shot->depth;
    shot->shifts[2] = blue_first ? 2 * shot->depth : 0;
}
static void shot_device(void *data, struct wl_proxy *session, struct wl_array *device) { (void)data, (void)session, (void)device; }
static void shot_card_format(void *data, struct wl_proxy *session, uint32_t format, struct wl_array *modifiers) { (void)data, (void)session, (void)format, (void)modifiers; }
static void reached(Shot *shot, int state) {
    if (shot->state >= 0) shot->state = state;
    pthread_cond_broadcast(&changed);
}
static void shot_known(void *data, struct wl_proxy *session) { (void)session; if (((Shot *)data)->state == 0) reached(data, 1); }
static void shot_stopped(void *data, struct wl_proxy *session) { (void)session; reached(data, -1); }
static const struct {
    void (*size)(void *, struct wl_proxy *, uint32_t, uint32_t), (*format)(void *, struct wl_proxy *, uint32_t);
    void (*device)(void *, struct wl_proxy *, struct wl_array *), (*card_format)(void *, struct wl_proxy *, uint32_t, struct wl_array *);
    void (*done)(void *, struct wl_proxy *), (*stopped)(void *, struct wl_proxy *);
} session_listener = {shot_size, shot_format, shot_device, shot_card_format, shot_known, shot_stopped};

// Hyprland always gives it as the person sees it, also from a screen on its side.
static void frame_transform(void *data, struct wl_proxy *frame, uint32_t transform) { (void)data, (void)frame, (void)transform; }
static void frame_damage(void *data, struct wl_proxy *frame, int32_t x, int32_t y, int32_t width, int32_t height) {
    (void)data, (void)frame, (void)x, (void)y, (void)width, (void)height;
}
static void frame_time(void *data, struct wl_proxy *frame, uint32_t high, uint32_t low, uint32_t nanoseconds) {
    (void)data, (void)frame, (void)high, (void)low, (void)nanoseconds;
}
static void frame_ready(void *data, struct wl_proxy *frame) { (void)frame; reached(data, 2); }
static void frame_failed(void *data, struct wl_proxy *frame, uint32_t reason) { (void)frame, (void)reason; reached(data, -1); }
static const struct {
    void (*transform)(void *, struct wl_proxy *, uint32_t), (*damage)(void *, struct wl_proxy *, int32_t, int32_t, int32_t, int32_t);
    void (*time)(void *, struct wl_proxy *, uint32_t, uint32_t, uint32_t), (*ready)(void *, struct wl_proxy *), (*failed)(void *, struct wl_proxy *, uint32_t);
} frame_listener = {frame_transform, frame_damage, frame_time, frame_ready, frame_failed};

static int wait_for(const Shot *shot, int state) {
    const struct timespec end = in_seconds(2);
    wl_display_flush(display);
    while (display && shot->state >= 0 && shot->state < state && pthread_cond_timedwait(&changed, &mutex, &end) == 0) {}
    return display && shot->state >= state;
}

int versailles_hyprland_picture(const char *name, int cursor, uint8_t **pixels, int *width, int *height) {
    *pixels = NULL;
    pthread_mutex_lock(&mutex);
    const Screen *screen = screens;
    while (screen && !(screen->name && strcmp(screen->name, name) == 0)) screen = screen->next;
    if (!display || !screen) {
        pthread_mutex_unlock(&mutex);
        return 0;
    }
    Shot shot = {0};
    struct wl_proxy *source = make(sources, 0, &source_interface, NULL, screen->output, NULL);
    struct wl_proxy *session = wl_proxy_marshal_flags(camera, 0, &session_interface, 1, 0, NULL, source, (uint32_t)(cursor != 0));
    wl_proxy_add_listener(session, (void (**)(void))&session_listener, &shot);
    struct wl_proxy *frame = NULL;
    uint32_t *memory = MAP_FAILED;
    size_t count = 0;
    if (wait_for(&shot, 1) && shot.depth) {
        count = (size_t)shot.width * shot.height;
        const int file = memfd_create("versailles-screen", MFD_CLOEXEC);
        if (count > 0 && count <= INT32_MAX / 4 && file >= 0 && ftruncate(file, (off_t)(count * 4)) == 0) memory = mmap(NULL, count * 4, PROT_READ, MAP_SHARED, file, 0);
        if (memory != MAP_FAILED) {
            struct wl_shm_pool *pool = wl_shm_create_pool((struct wl_shm *)shm, file, (int32_t)(count * 4));
            struct wl_buffer *buffer = wl_shm_pool_create_buffer(pool, 0, (int32_t)shot.width, (int32_t)shot.height, (int32_t)shot.width * 4, shot.format);
            frame = make(session, SESSION_CREATE_FRAME, &frame_interface, NULL, NULL, NULL);
            wl_proxy_add_listener(frame, (void (**)(void))&frame_listener, &shot);
            SEND(frame, FRAME_ATTACH_BUFFER, 0, buffer);
            SEND(frame, FRAME_DAMAGE_BUFFER, 0, 0, 0, (int32_t)shot.width, (int32_t)shot.height);
            SEND(frame, FRAME_CAPTURE, 0);
            if (!wait_for(&shot, 2)) {
                munmap(memory, count * 4);
                memory = MAP_FAILED;
            }
            wl_buffer_destroy(buffer);
            wl_shm_pool_destroy(pool);
        }
        if (file >= 0) close(file);
    }
    if (frame) SEND(frame, FRAME_DESTROY, WL_MARSHAL_FLAG_DESTROY);
    SEND(session, SESSION_DESTROY, WL_MARSHAL_FLAG_DESTROY);
    SEND(source, 0, WL_MARSHAL_FLAG_DESTROY);
    if (display) wl_display_flush(display);
    pthread_mutex_unlock(&mutex);
    if (memory == MAP_FAILED) return 0;
    if ((*pixels = malloc(count * 4))) {
        for (size_t i = 0; i < count; ++i) {
            for (int color = 0; color < 3; ++color) (*pixels)[i * 4 + (size_t)color] = (uint8_t)(memory[i] >> (shot.shifts[color] + shot.depth - 8));
            (*pixels)[i * 4 + 3] = 255;
        }
        *width = (int)shot.width;
        *height = (int)shot.height;
    }
    munmap(memory, count * 4);
    return *pixels != NULL;
}

// ---------------------------------------------------------------- opening ----

static void appeared(void *data, struct wl_registry *registry, uint32_t global, const char *interface, uint32_t version) {
    (void)data;
    static const struct { const struct wl_interface *interface; struct wl_proxy **place; } wanted[] = {
        {&wl_seat_interface, &seat}, {&wl_shm_interface, &shm}, {&pointer_manager_interface, &pointer_manager},
        {&keyboard_manager_interface, &keyboard_manager}, {&sources_interface, &sources}, {&camera_interface, &camera}, {&clipboard_interface, &clipboard},
        {&shortcuts_interface, &shortcuts}, {&locks_interface, &locks},
    };
    for (size_t i = 0; i < sizeof wanted / sizeof *wanted; ++i) {
        if (!*wanted[i].place && strcmp(interface, wanted[i].interface->name) == 0) *wanted[i].place = wl_registry_bind(registry, global, wanted[i].interface, 1);
    }
    // The fourth version is the first that says its name.
    if (strcmp(interface, wl_output_interface.name) != 0 || version < 4) return;
    Screen *screen = calloc(1, sizeof *screen);
    if (!screen) return;
    screen->global = global;
    screen->output = wl_registry_bind(registry, global, &wl_output_interface, 4);
    wl_output_add_listener((struct wl_output *)screen->output, &screen_listener, screen);
    screen->next = screens;
    screens = screen;
}

static void disappeared(void *data, struct wl_registry *registry, uint32_t global) {
    (void)data, (void)registry;
    for (Screen **place = &screens; *place; place = &(*place)->next) {
        Screen *screen = *place;
        if (screen->global != global) continue;
        *place = screen->next;
        wl_output_release((struct wl_output *)screen->output);
        free(screen->name);
        free(screen);
        return;
    }
}
static const struct wl_registry_listener registry_listener = {appeared, disappeared};

/// Asleep until Hyprland says something.
static void *listen_to_hyprland(void *data) {
    struct wl_display *connection = data;
    for (;;) {
        pthread_mutex_lock(&mutex);
        while (wl_display_prepare_read(connection) != 0) wl_display_dispatch_pending(connection);
        wl_display_flush(connection);
        int what = told;
        told = 0;
        pthread_mutex_unlock(&mutex);
        // Esc is a key too, and is said once.
        if (what & VERSAILLES_HYPRLAND_ESCAPE) what &= ~VERSAILLES_HYPRLAND_KEY;
        if (what) tell(what);
        struct pollfd wait = {wl_display_get_fd(connection), POLLIN, 0};
        while (poll(&wait, 1, -1) < 0 && errno == EINTR) {}
        pthread_mutex_lock(&mutex);
        const int alive = wl_display_read_events(connection) >= 0 && wl_display_dispatch_pending(connection) >= 0;
        if (!alive) {
            // The session ended. What still waits is told so; the memory stays, for somebody may be holding a piece of it.
            display = NULL;
            pointer = keyboard.proxy = copied = NULL;
            pthread_cond_broadcast(&changed);
        }
        pthread_mutex_unlock(&mutex);
        if (!alive) return NULL;
    }
}

int versailles_hyprland_open(const char *application, void (*heard)(int what)) {
    pthread_mutex_lock(&mutex);
    if (display) {
        pthread_mutex_unlock(&mutex);
        return 1;
    }
    pthread_condattr_t clock;
    pthread_condattr_init(&clock);
    pthread_condattr_setclock(&clock, CLOCK_MONOTONIC);
    pthread_cond_init(&changed, &clock);
    pthread_condattr_destroy(&clock);
    struct wl_display *connection = wl_display_connect(NULL);
    if (connection) {
        struct wl_registry *registry = wl_display_get_registry(connection);
        wl_registry_add_listener(registry, &registry_listener, NULL);
        // Once for what there is, and once for what each says of itself.
        wl_display_roundtrip(connection);
        wl_display_roundtrip(connection);
    }
    pthread_t thread;
    xkb = xkb_context_new(XKB_CONTEXT_NO_FLAGS);
    if (!connection || !xkb || !seat || !shm || !pointer_manager || !keyboard_manager || !sources || !camera || !clipboard || !shortcuts || !locks) {
        // Another compositor, or a Hyprland that lets nobody do these things.
        if (connection) wl_display_disconnect(connection);
        seat = shm = pointer_manager = keyboard_manager = sources = camera = clipboard = shortcuts = locks = NULL;
        screens = NULL;
        pthread_mutex_unlock(&mutex);
        return 0;
    }
    tell = heard;
    pointer = make(pointer_manager, 0, &pointer_interface, NULL, NULL, NULL);
    wl_proxy_add_listener(make(clipboard, 1, &device_interface, NULL, seat, NULL), (void (**)(void))&device_listener, NULL);
    wl_proxy_add_listener(make(locks, LOCKS_GET_NOTIFICATION, &lock_interface, NULL, NULL, NULL), (void (**)(void))&lock_listener, NULL);
    static const struct { const char *name; int what; } names[] = {
        {"key", VERSAILLES_HYPRLAND_KEY}, {"escape", VERSAILLES_HYPRLAND_ESCAPE}, {"click", VERSAILLES_HYPRLAND_CLICK},
        {"talk", VERSAILLES_HYPRLAND_TALK}, {"reloaded", VERSAILLES_HYPRLAND_RELOADED},
    };
    for (size_t i = 0; i < sizeof names / sizeof *names; ++i) {
        struct wl_proxy *shortcut = wl_proxy_marshal_flags(shortcuts, 0, &shortcut_interface, 1, 0, NULL, names[i].name, application, "Versailles", "");
        wl_proxy_add_listener(shortcut, (void (**)(void))&shortcut_listener, (void *)(intptr_t)names[i].what);
    }
    display = connection;
    if (pthread_create(&thread, NULL, listen_to_hyprland, connection) == 0) pthread_detach(thread);
    else display = NULL;
    const int done = display && settle();
    pthread_mutex_unlock(&mutex);
    return done;
}
