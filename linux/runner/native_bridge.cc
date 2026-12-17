#include "native_bridge.h"

#include <X11/Xlib.h>
#include <X11/extensions/XTest.h>
#include <X11/keysym.h>

#include <glib.h>

#include <cmath>
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

namespace {

int MapMouseButton(const char* button) {
  if (button == nullptr) return 1;
  if (std::strcmp(button, "right") == 0) return 3;
  if (std::strcmp(button, "middle") == 0) return 2;
  return 1;
}

KeySym MapModifierKeySym(const char* mod) {
  if (mod == nullptr) return NoSymbol;
  if (std::strcmp(mod, "ctrl") == 0) return XK_Control_L;
  if (std::strcmp(mod, "alt") == 0) return XK_Alt_L;
  if (std::strcmp(mod, "shift") == 0) return XK_Shift_L;
  if (std::strcmp(mod, "meta") == 0) return XK_Super_L;
  return NoSymbol;
}

KeySym MapMediaKeySym(const char* action) {
  if (action == nullptr) return NoSymbol;
  if (std::strcmp(action, "playPause") == 0) return XStringToKeysym("XF86AudioPlay");
  if (std::strcmp(action, "next") == 0) return XStringToKeysym("XF86AudioNext");
  if (std::strcmp(action, "previous") == 0) return XStringToKeysym("XF86AudioPrev");
  if (std::strcmp(action, "stop") == 0) return XStringToKeysym("XF86AudioStop");
  if (std::strcmp(action, "mute") == 0) return XStringToKeysym("XF86AudioMute");
  if (std::strcmp(action, "volumeUp") == 0) return XStringToKeysym("XF86AudioRaiseVolume");
  if (std::strcmp(action, "volumeDown") == 0) return XStringToKeysym("XF86AudioLowerVolume");
  return NoSymbol;
}

void SendX11KeySym(Display* display, KeySym sym, bool press, bool release) {
  if (display == nullptr || sym == NoSymbol) return;
  const KeyCode code = XKeysymToKeycode(display, sym);
  if (code == 0) return;
  if (press) XTestFakeKeyEvent(display, code, True, CurrentTime);
  if (release) XTestFakeKeyEvent(display, code, False, CurrentTime);
}

struct NativeBridgeState {
  Display* display = nullptr;
};

void DestroyBridgeState(gpointer data) {
  auto* state = static_cast<NativeBridgeState*>(data);
  if (state != nullptr) {
    if (state->display != nullptr) {
      XCloseDisplay(state->display);
      state->display = nullptr;
    }
    delete state;
  }
}

Display* EnsureX11Display(NativeBridgeState* state) {
  if (state == nullptr) return XOpenDisplay(nullptr);
  if (state->display == nullptr) {
    state->display = XOpenDisplay(nullptr);
  }
  return state->display;
}

void HandleMethodCall(FlMethodChannel* /*channel*/,
                      FlMethodCall* method_call,
                      gpointer user_data) {
  auto* state = static_cast<NativeBridgeState*>(user_data);
  const gchar* method = fl_method_call_get_name(method_call);
  FlValue* args = fl_method_call_get_args(method_call);

  if (std::strcmp(method, "checkPermissions") == 0) {
    Display* dpy = EnsureX11Display(state);
    const bool has_x11 = dpy != nullptr;

    g_autoptr(FlValue) result = fl_value_new_map();
    fl_value_set_string_take(result, "localNetwork", fl_value_new_bool(TRUE));
    fl_value_set_string_take(result, "accessibility", fl_value_new_bool(has_x11));
    fl_value_set_string_take(result, "notifications", fl_value_new_bool(TRUE));
    fl_value_set_string_take(result, "screenCapture", fl_value_new_bool(has_x11));
    fl_method_call_respond_success(method_call, result, nullptr);
    return;
  }

  Display* display = EnsureX11Display(state);
  if (display == nullptr) {
    fl_method_call_respond_success(method_call, nullptr, nullptr);
    return;
  }

  if (std::strcmp(method, "input.pointerMove") == 0 &&
      args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
    FlValue* dx_val = fl_value_lookup_string(args, "dx");
    FlValue* dy_val = fl_value_lookup_string(args, "dy");
    const int dx = dx_val != nullptr ? static_cast<int>(std::lround(fl_value_get_float(dx_val))) : 0;
    const int dy = dy_val != nullptr ? static_cast<int>(std::lround(fl_value_get_float(dy_val))) : 0;
    XTestFakeRelativeMotionEvent(display, dx, dy, CurrentTime);
  } else if (std::strcmp(method, "input.pointerClick") == 0 &&
             args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
    FlValue* btn_val = fl_value_lookup_string(args, "button");
    FlValue* act_val = fl_value_lookup_string(args, "action");
    const int btn = MapMouseButton(btn_val ? fl_value_get_string(btn_val) : nullptr);
    const char* action = act_val ? fl_value_get_string(act_val) : "tap";
    if (std::strcmp(action, "down") == 0) {
      XTestFakeButtonEvent(display, btn, True, CurrentTime);
    } else if (std::strcmp(action, "up") == 0) {
      XTestFakeButtonEvent(display, btn, False, CurrentTime);
    } else {
      XTestFakeButtonEvent(display, btn, True, CurrentTime);
      XTestFakeButtonEvent(display, btn, False, CurrentTime);
    }
  } else if (std::strcmp(method, "input.scroll") == 0 &&
             args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
    FlValue* dy_val = fl_value_lookup_string(args, "dy");
    const double dy = dy_val != nullptr ? fl_value_get_float(dy_val) : 0.0;
    if (dy != 0.0) {
      const int scroll_btn = dy > 0 ? 4 : 5;
      XTestFakeButtonEvent(display, scroll_btn, True, CurrentTime);
      XTestFakeButtonEvent(display, scroll_btn, False, CurrentTime);
    }
  } else if (std::strcmp(method, "input.keyEvent") == 0 &&
             args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
    FlValue* key_val = fl_value_lookup_string(args, "key");
    FlValue* act_val = fl_value_lookup_string(args, "action");
    FlValue* mods_val = fl_value_lookup_string(args, "modifiers");
    const char* key_str = key_val ? fl_value_get_string(key_val) : nullptr;
    const char* action = act_val ? fl_value_get_string(act_val) : "press";

    std::vector<KeySym> mod_syms;
    if (mods_val != nullptr && fl_value_get_type(mods_val) == FL_VALUE_TYPE_LIST) {
      for (size_t i = 0; i < fl_value_get_length(mods_val); ++i) {
        FlValue* item = fl_value_get_list_value(mods_val, i);
        if (item != nullptr && fl_value_get_type(item) == FL_VALUE_TYPE_STRING) {
          KeySym ms = MapModifierKeySym(fl_value_get_string(item));
          if (ms != NoSymbol) mod_syms.push_back(ms);
        }
      }
    }

    for (KeySym ms : mod_syms) SendX11KeySym(display, ms, true, false);
    if (key_str != nullptr) {
      const KeySym sym = XStringToKeysym(key_str);
      const bool down = std::strcmp(action, "up") != 0;
      const bool up = std::strcmp(action, "down") != 0;
      SendX11KeySym(display, sym, down, up);
    }
    for (auto it = mod_syms.rbegin(); it != mod_syms.rend(); ++it) {
      SendX11KeySym(display, *it, false, true);
    }
  } else if (std::strcmp(method, "input.text") == 0 &&
             args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
    FlValue* text_val = fl_value_lookup_string(args, "text");
    const char* text = text_val ? fl_value_get_string(text_val) : nullptr;
    if (text != nullptr) {
      for (const char* p = text; *p != '\0'; ++p) {
        const char ch = *p;
        if (ch == '\n') {
          SendX11KeySym(display, XK_Return, true, true);
          continue;
        }
        const KeySym sym = static_cast<KeySym>(static_cast<unsigned char>(ch));
        const bool needs_shift = (ch >= 'A' && ch <= 'Z');
        if (needs_shift) SendX11KeySym(display, XK_Shift_L, true, false);
        SendX11KeySym(display, sym, true, true);
        if (needs_shift) SendX11KeySym(display, XK_Shift_L, false, true);
      }
    }
  } else if (std::strcmp(method, "media.command") == 0 &&
             args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
    FlValue* act_val = fl_value_lookup_string(args, "action");
    const KeySym sym = MapMediaKeySym(act_val ? fl_value_get_string(act_val) : nullptr);
    SendX11KeySym(display, sym, true, true);
  } else if (std::strcmp(method, "device.volume") == 0 &&
             args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
    FlValue* level_val = fl_value_lookup_string(args, "level");
    if (level_val != nullptr && fl_value_get_type(level_val) == FL_VALUE_TYPE_FLOAT) {
      const double clamped = std::fmax(0.0, std::fmin(1.0, fl_value_get_float(level_val)));
      const int pct = static_cast<int>(std::lround(clamped * 100.0));
      char pct_arg[16];
      std::snprintf(pct_arg, sizeof(pct_arg), "%d%%", pct);

      gchar* wpctl_argv[] = {
          const_cast<gchar*>("wpctl"),
          const_cast<gchar*>("set-volume"),
          const_cast<gchar*>("@DEFAULT_AUDIO_SINK@"),
          pct_arg,
          nullptr,
      };
      if (!g_spawn_async(nullptr, wpctl_argv, nullptr, G_SPAWN_SEARCH_PATH,
                         nullptr, nullptr, nullptr, nullptr)) {
        gchar* pactl_argv[] = {
            const_cast<gchar*>("pactl"),
            const_cast<gchar*>("set-sink-volume"),
            const_cast<gchar*>("@DEFAULT_SINK@"),
            pct_arg,
            nullptr,
        };
        g_spawn_async(nullptr, pactl_argv, nullptr, G_SPAWN_SEARCH_PATH,
                      nullptr, nullptr, nullptr, nullptr);
      }
    }
  }

  XFlush(display);
  if (state == nullptr) {
    XCloseDisplay(display);
  }
  fl_method_call_respond_success(method_call, nullptr, nullptr);
}

}  // namespace

void register_control_native_bridge(FlView* view) {
  FlEngine* engine = fl_view_get_engine(view);
  FlBinaryMessenger* messenger = fl_engine_get_binary_messenger(engine);
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  FlMethodChannel* channel = fl_method_channel_new(
      messenger, "control.bridge/native", FL_METHOD_CODEC(codec));
  auto* state = new NativeBridgeState();
  fl_method_channel_set_method_call_handler(channel, HandleMethodCall, state,
                                            DestroyBridgeState);
}
