#ifndef RUNNER_NATIVE_BRIDGE_H_
#define RUNNER_NATIVE_BRIDGE_H_

#include <flutter/flutter_engine.h>

// Registers the `control.bridge/native` method channel on Windows using Win32 SendInput.
void RegisterControlNativeBridge(flutter::FlutterEngine* engine);

#endif  // RUNNER_NATIVE_BRIDGE_H_
