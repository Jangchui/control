#include "native_bridge.h"

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>

#include <cmath>
#include <string>
#include <vector>

namespace {

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) return L"";
  const int size = MultiByteToWideChar(CP_UTF8, 0, utf8.data(),
                                       static_cast<int>(utf8.size()), nullptr, 0);
  if (size <= 0) return L"";
  std::wstring wide(static_cast<size_t>(size), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                      wide.data(), size);
  return wide;
}

WORD MapVirtualKeyCode(const std::string& key) {
  if (key == "Escape") return VK_ESCAPE;
  if (key == "Tab") return VK_TAB;
  if (key == "BackSpace") return VK_BACK;
  if (key == "Return") return VK_RETURN;
  if (key == "space") return VK_SPACE;
  if (key == "Left") return VK_LEFT;
  if (key == "Right") return VK_RIGHT;
  if (key == "Up") return VK_UP;
  if (key == "Down") return VK_DOWN;
  if (key == "ctrl") return VK_CONTROL;
  if (key == "alt") return VK_MENU;
  if (key == "shift") return VK_SHIFT;
  if (key == "meta") return VK_LWIN;
  if (key.size() == 1) {
    const SHORT vk = VkKeyScanA(key[0]);
    if (vk != -1) return static_cast<WORD>(vk & 0xFF);
  }
  return 0;
}

WORD MapMediaKeyCode(const std::string& action) {
  if (action == "playPause") return VK_MEDIA_PLAY_PAUSE;
  if (action == "next") return VK_MEDIA_NEXT_TRACK;
  if (action == "previous") return VK_MEDIA_PREV_TRACK;
  if (action == "stop") return VK_MEDIA_STOP;
  if (action == "mute") return VK_VOLUME_MUTE;
  if (action == "volumeUp") return VK_VOLUME_UP;
  if (action == "volumeDown") return VK_VOLUME_DOWN;
  return 0;
}

void SendKeyInput(WORD vk, bool down, bool up) {
  if (vk == 0) return;
  std::vector<INPUT> inputs;
  if (down) {
    INPUT in{};
    in.type = INPUT_KEYBOARD;
    in.ki.wVk = vk;
    inputs.push_back(in);
  }
  if (up) {
    INPUT in{};
    in.type = INPUT_KEYBOARD;
    in.ki.wVk = vk;
    in.ki.dwFlags = KEYEVENTF_KEYUP;
    inputs.push_back(in);
  }
  if (!inputs.empty()) {
    SendInput(static_cast<UINT>(inputs.size()), inputs.data(), sizeof(INPUT));
  }
}

double ReadDoubleArg(const flutter::EncodableMap& map, const char* key) {
  auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) return 0.0;
  if (const auto* d = std::get_if<double>(&it->second)) return *d;
  if (const auto* i = std::get_if<int32_t>(&it->second)) return static_cast<double>(*i);
  if (const auto* i64 = std::get_if<int64_t>(&it->second)) return static_cast<double>(*i64);
  return 0.0;
}

std::string ReadStringArg(const flutter::EncodableMap& map, const char* key) {
  auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) return "";
  if (const auto* s = std::get_if<std::string>(&it->second)) return *s;
  return "";
}

}  // namespace

void RegisterControlNativeBridge(flutter::FlutterEngine* engine) {
  auto channel = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      engine->messenger(), "control.bridge/native",
      &flutter::StandardMethodCodec::GetInstance());

  channel->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
        const std::string& method = call.method_name();
        const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());

        if (method == "checkPermissions") {
          flutter::EncodableMap status;
          status[flutter::EncodableValue("localNetwork")] = flutter::EncodableValue(true);
          status[flutter::EncodableValue("accessibility")] = flutter::EncodableValue(true);
          status[flutter::EncodableValue("notifications")] = flutter::EncodableValue(true);
          status[flutter::EncodableValue("screenCapture")] = flutter::EncodableValue(true);
          result->Success(flutter::EncodableValue(status));
          return;
        }

        if (args != nullptr) {
          if (method == "input.pointerMove") {
            INPUT input{};
            input.type = INPUT_MOUSE;
            input.mi.dx = static_cast<LONG>(std::lround(ReadDoubleArg(*args, "dx")));
            input.mi.dy = static_cast<LONG>(std::lround(ReadDoubleArg(*args, "dy")));
            input.mi.dwFlags = MOUSEEVENTF_MOVE;
            SendInput(1, &input, sizeof(INPUT));
          } else if (method == "input.pointerClick") {
            const std::string button = ReadStringArg(*args, "button");
            const std::string action = ReadStringArg(*args, "action");
            DWORD down_flag = MOUSEEVENTF_LEFTDOWN;
            DWORD up_flag = MOUSEEVENTF_LEFTUP;
            if (button == "right") {
              down_flag = MOUSEEVENTF_RIGHTDOWN;
              up_flag = MOUSEEVENTF_RIGHTUP;
            } else if (button == "middle") {
              down_flag = MOUSEEVENTF_MIDDLEDOWN;
              up_flag = MOUSEEVENTF_MIDDLEUP;
            }
            std::vector<INPUT> inputs;
            if (action != "up") {
              INPUT in{};
              in.type = INPUT_MOUSE;
              in.mi.dwFlags = down_flag;
              inputs.push_back(in);
            }
            if (action != "down") {
              INPUT in{};
              in.type = INPUT_MOUSE;
              in.mi.dwFlags = up_flag;
              inputs.push_back(in);
            }
            if (!inputs.empty()) {
              SendInput(static_cast<UINT>(inputs.size()), inputs.data(), sizeof(INPUT));
            }
          } else if (method == "input.scroll") {
            const double dy = ReadDoubleArg(*args, "dy");
            if (dy != 0.0) {
              INPUT input{};
              input.type = INPUT_MOUSE;
              input.mi.dwFlags = MOUSEEVENTF_WHEEL;
              input.mi.mouseData = static_cast<DWORD>(std::lround(dy * 20.0));
              SendInput(1, &input, sizeof(INPUT));
            }
          } else if (method == "input.keyEvent") {
            const std::string key = ReadStringArg(*args, "key");
            const std::string action = ReadStringArg(*args, "action");
            std::vector<WORD> mod_vks;
            auto it = args->find(flutter::EncodableValue("modifiers"));
            if (it != args->end()) {
              if (const auto* list = std::get_if<flutter::EncodableList>(&it->second)) {
                for (const auto& entry : *list) {
                  if (const auto* m = std::get_if<std::string>(&entry)) {
                    const WORD vk = MapVirtualKeyCode(*m);
                    if (vk != 0) mod_vks.push_back(vk);
                  }
                }
              }
            }
            for (WORD vk : mod_vks) SendKeyInput(vk, true, false);
            SendKeyInput(MapVirtualKeyCode(key), action != "up", action != "down");
            for (auto rit = mod_vks.rbegin(); rit != mod_vks.rend(); ++rit) {
              SendKeyInput(*rit, false, true);
            }
          } else if (method == "input.text") {
            const std::wstring wide = Utf8ToWide(ReadStringArg(*args, "text"));
            std::vector<INPUT> inputs;
            inputs.reserve(wide.size() * 2);
            for (wchar_t ch : wide) {
              INPUT down{};
              down.type = INPUT_KEYBOARD;
              down.ki.wScan = ch;
              down.ki.dwFlags = KEYEVENTF_UNICODE;
              inputs.push_back(down);

              INPUT up = down;
              up.ki.dwFlags = KEYEVENTF_UNICODE | KEYEVENTF_KEYUP;
              inputs.push_back(up);
            }
            if (!inputs.empty()) {
              SendInput(static_cast<UINT>(inputs.size()), inputs.data(), sizeof(INPUT));
            }
          } else if (method == "media.command") {
            SendKeyInput(MapMediaKeyCode(ReadStringArg(*args, "action")), true, true);
          }
        }

        result->Success();
      });

  // Keep channel registered for the lifetime of the FlutterEngine.
  channel.release();
}
