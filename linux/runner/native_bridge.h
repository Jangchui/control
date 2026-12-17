#ifndef RUNNER_NATIVE_BRIDGE_H_
#define RUNNER_NATIVE_BRIDGE_H_

#include <flutter_linux/flutter_linux.h>

// Registers the `control.bridge/native` method channel on Linux desktop.
void register_control_native_bridge(FlView* view);

#endif  // RUNNER_NATIVE_BRIDGE_H_
