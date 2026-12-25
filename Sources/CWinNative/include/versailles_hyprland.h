// What a program asks of Hyprland through Wayland itself: the mouse, the keys, the picture of a screen, what was copied, and
// who locks it. Windows and programs are asked for through its own socket (`Hyprland.swift`).
//
// One connection for the whole program. Every function may be called from any thread and waits for Hyprland, for two seconds
// at most. The ones that give an int give 0 when it was not done.
#ifndef VERSAILLES_HYPRLAND_H
#define VERSAILLES_HYPRLAND_H

#ifdef __linux__
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

enum {
    VERSAILLES_HYPRLAND_KEY = 1 << 0,
    VERSAILLES_HYPRLAND_ESCAPE = 1 << 1,
    VERSAILLES_HYPRLAND_CLICK = 1 << 2,
    VERSAILLES_HYPRLAND_TALK = 1 << 3,
    VERSAILLES_HYPRLAND_RELOADED = 1 << 4,
    VERSAILLES_HYPRLAND_LOCKED = 1 << 5,
    VERSAILLES_HYPRLAND_UNLOCKED = 1 << 6,
};

/// `heard` gets one or more of the above, from a thread of this layer, and never for what this program itself pressed.
/// `application` names the shortcuts, `<application>:key` and so on, that the binds of Hyprland call.
int versailles_hyprland_open(const char *application, void (*heard)(int what));

/// A place in points from the corner of the area all the screens make.
int versailles_hyprland_move(double x, double y, double width, double height);
/// `button`: 1 left, 2 middle, 3 right.
int versailles_hyprland_button(int button, int down);
/// 10 for each click of the wheel, positive towards the end.
int versailles_hyprland_scroll(double dx, double dy);

/// The person's keyboard, by the names XKB gives it. Keys are pressed on one just like it.
int versailles_hyprland_keyboard(const char *rules, const char *model, const char *layout, const char *variant, const char *options);
/// Symbols of X11, pressed in order and let go of backwards. 0 also when the keyboard has no such key: nothing is pressed then.
int versailles_hyprland_keys(const uint32_t *symbols, size_t count);
/// Any text, in any language. `shift_lines`: a new line goes with Shift, which starts one where Enter alone would send.
int versailles_hyprland_type(const char *text, int shift_lines);
/// The bytes that wait to be read by a program, on whichever of its connections has the most. 0 when it cannot be known.
uint32_t versailles_hyprland_unread(int pid);
/// The name XKB gives the key of a symbol, or of a character when there is no symbol. 0 when it has none.
int versailles_hyprland_key_name(uint32_t symbol, uint32_t character, char *name, size_t size);

/// The picture of a screen as the person sees it, four bytes a pixel: red, green, blue and 255. Release it with free.
int versailles_hyprland_picture(const char *screen, int cursor, uint8_t **pixels, int *width, int *height);

/// How many times something was copied.
unsigned versailles_hyprland_copies(void);
/// 1 and the text, to release with free; 0 for nothing copied; -1 for something else than text.
int versailles_hyprland_copied(char **text);

#ifdef __cplusplus
}
#endif
#endif
#endif
