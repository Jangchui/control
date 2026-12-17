#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FLUTTER_BIN="${FLUTTER_BIN:-/home/jpan/flutter/bin/flutter}"
ANDROID_SDK_DIR="${ANDROID_HOME:-/home/jpan/Android/Sdk}"
JAVA_HOME_DIR="${JAVA_HOME:-/home/jpan/Android/jdk}"

LINUX_BIN="$ROOT_DIR/build/linux/x64/release/bundle/control"
LINUX_LIB_DIR="$ROOT_DIR/build/linux/x64/release/bundle/lib"
APK_PATH="$ROOT_DIR/build/app/outputs/flutter-apk/app-release.apk"

REBUILD=false
SKIP_GUI=false
EMULATE=false
LIVE=false
FRESH=false
SKIP_CHECKS=false
AVD_NAME="${AVD_NAME:-control_pixel}"
SYS_IMG="system-images;android-34;default;x86_64"
ORIG_ARGS=("$@")

while [[ $# -gt 0 ]]; do
  case "$1" in
    --rebuild) REBUILD=true ;;
    --skip-gui) SKIP_GUI=true ;;
    --emulate) EMULATE=true ;;
    --live) LIVE=true ;;
    --fresh) FRESH=true ;;
    --skip-checks) SKIP_CHECKS=true ;;
    --avd)
      shift
      [[ $# -gt 0 ]] || { echo "Missing value for --avd" >&2; exit 2; }
      AVD_NAME="$1"
      ;;
    -h|--help)
      cat <<'EOF'
Usage: ./scripts/test_builds.sh [OPTIONS]

Verifies the Control project and optionally launches interactive test sessions:
  --live         Launch two native Linux debug windows (Receiver + Controller)
                 with auto hot-reload on file save (no Android emulator needed)
  --fresh        With --live, clear cached live-session pairing/identity state
  --emulate      Launch Linux Receiver + Android Emulator Controller
  --avd NAME     AVD name for --emulate (default: control_pixel)
  --rebuild      Rebuild Linux and Android release artifacts
  --skip-checks  Skip `flutter analyze` and `flutter test`
  --skip-gui     Skip the 3s Linux GUI smoke launch
EOF
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      exit 2
      ;;
  esac
  shift
done

export JAVA_HOME="$JAVA_HOME_DIR"
export ANDROID_HOME="$ANDROID_SDK_DIR"
export PATH="$JAVA_HOME_DIR/bin:$ANDROID_SDK_DIR/platform-tools:$(dirname "$FLUTTER_BIN"):$PATH"

pass() { printf '  [PASS] %s\n' "$1"; }
fail() { printf '  [FAIL] %s\n' "$1" >&2; exit 1; }
info() { printf '  [INFO] %s\n' "$1"; }

if $EMULATE && [[ ! -r /dev/kvm || ! -w /dev/kvm ]] && [[ -z "${CONTROL_KVM_REEXEC:-}" ]]; then
  if command -v sg >/dev/null 2>&1 && sg kvm -c 'test -r /dev/kvm && test -w /dev/kvm' 2>/dev/null; then
    info "Activating kvm group membership for this session..."
    printf -v REEXEC_CMD '%q ' "$0" "${ORIG_ARGS[@]}"
    export CONTROL_KVM_REEXEC=1
    exec sg kvm -c "$REEXEC_CMD"
  fi
fi

cd "$ROOT_DIR"

if ! $SKIP_CHECKS; then
  echo "==> 1. Static analysis & automated test suite"
  "$FLUTTER_BIN" analyze
  "$FLUTTER_BIN" test -j "${CONTROL_TEST_JOBS:-2}"
  pass "flutter analyze and all tests passed"
fi

if $LIVE; then
  echo "==> 2. Building Linux debug binary & launching Live Receiver + Controller"
  if $SKIP_GUI || [[ -z "${DISPLAY:-}" && -z "${WAYLAND_DISPLAY:-}" ]]; then
    fail "--live requires an active GUI display (DISPLAY or WAYLAND_DISPLAY) and cannot be combined with --skip-gui"
  fi

  "$FLUTTER_BIN" build linux --debug
  LIVE_BIN="$ROOT_DIR/build/linux/x64/debug/bundle/control"
  [[ -x "$LIVE_BIN" ]] || fail "Missing debug Linux binary: $LIVE_BIN"

  LIVE_DATA_ROOT="${XDG_CACHE_HOME:-$HOME/.cache}/control-live"
  if $FRESH; then
    rm -rf "$LIVE_DATA_ROOT"
  fi
  mkdir -p "$LIVE_DATA_ROOT/receiver" "$LIVE_DATA_ROOT/controller"

  LIVE_TMP="$(mktemp -d)"
  RECV_FIFO="$LIVE_TMP/recv.in"
  CTRL_FIFO="$LIVE_TMP/ctrl.in"
  RECV_LOG="/tmp/control_live_receiver.log"
  CTRL_LOG="/tmp/control_live_controller.log"
  mkfifo "$RECV_FIFO" "$CTRL_FIFO"
  : >"$RECV_LOG"
  : >"$CTRL_LOG"

  RECV_PID=""
  CTRL_PID=""
  RECV_ATTACH_PID=""
  CTRL_ATTACH_PID=""

  cleanup_live() {
    set +e
    exec 3>&- 2>/dev/null || true
    exec 4>&- 2>/dev/null || true
    for pid in "$RECV_ATTACH_PID" "$CTRL_ATTACH_PID" "$RECV_PID" "$CTRL_PID"; do
      if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
        kill "$pid" 2>/dev/null || true
        wait "$pid" 2>/dev/null || true
      fi
    done
    rm -rf "$LIVE_TMP"
  }
  trap cleanup_live EXIT INT TERM

  info "Starting Live Linux Receiver window (ports: TLS 45821, UDP 45820 -> 45823)..."
  XDG_DATA_HOME="$LIVE_DATA_ROOT/receiver" \
    CONTROL_PLATFORM=linux \
    CONTROL_DEVICE_NAME="Linux Receiver (Live)" \
    CONTROL_TRANSPORT_PORT=45821 \
    CONTROL_DISCOVERY_PORT=45820 \
    CONTROL_DISCOVERY_PEER_PORT=45823 \
    "$LIVE_BIN" >"$RECV_LOG" 2>&1 &
  RECV_PID=$!

  info "Starting Live Controller window (ports: TLS 45822, UDP 45823 -> 45820)..."
  XDG_DATA_HOME="$LIVE_DATA_ROOT/controller" \
    CONTROL_PLATFORM=android \
    CONTROL_DEVICE_NAME="Controller (Live)" \
    CONTROL_TRANSPORT_PORT=45822 \
    CONTROL_DISCOVERY_PORT=45823 \
    CONTROL_DISCOVERY_PEER_PORT=45820 \
    "$LIVE_BIN" >"$CTRL_LOG" 2>&1 &
  CTRL_PID=$!

  wait_vm_url() {
    local pid="$1"
    local log_file="$2"
    local label="$3"
    local url=""
    for _ in $(seq 1 60); do
      if ! kill -0 "$pid" 2>/dev/null; then
        cat "$log_file" >&2 || true
        fail "$label exited prematurely (check $log_file)"
      fi
      url="$(sed -n 's/.*Dart VM service is listening on \(http:\/\/[^ ]*\).*/\1/p' "$log_file" | head -n 1)"
      if [[ -n "$url" ]]; then
        printf '%s' "$url"
        return 0
      fi
      sleep 0.5
    done
    cat "$log_file" >&2 || true
    fail "Timed out waiting for $label Dart VM Service URL"
  }

  RECV_VM_URL="$(wait_vm_url "$RECV_PID" "$RECV_LOG" "Live Receiver")"
  CTRL_VM_URL="$(wait_vm_url "$CTRL_PID" "$CTRL_LOG" "Live Controller")"
  pass "Receiver running (PID $RECV_PID) | Controller running (PID $CTRL_PID)"

  exec 3<>"$RECV_FIFO"
  exec 4<>"$CTRL_FIFO"

  info "Attaching Flutter hot-reload watchers to both windows..."
  "$FLUTTER_BIN" attach -d linux --debug-url="$RECV_VM_URL" <&3 >/tmp/control_attach_receiver.log 2>&1 &
  RECV_ATTACH_PID=$!
  "$FLUTTER_BIN" attach -d linux --debug-url="$CTRL_VM_URL" <&4 >/tmp/control_attach_controller.log 2>&1 &
  CTRL_ATTACH_PID=$!

  # Wait briefly until flutter attach prints its interactive prompt or stays alive.
  sleep 3
  if ! kill -0 "$RECV_ATTACH_PID" 2>/dev/null || ! kill -0 "$CTRL_ATTACH_PID" 2>/dev/null; then
    cat /tmp/control_attach_receiver.log /tmp/control_attach_controller.log >&2 || true
    fail "flutter attach failed to connect to one of the live windows"
  fi
  pass "Auto hot-reload attached to both windows"

  cat <<EOF

========================================================================
Live Two-Device Dev Session Ready (Auto Hot-Reload Active)
========================================================================
  Window 1 (Receiver)  : Linux Receiver (Live) -> 127.0.0.1:45821
  Window 2 (Controller): Controller (Live)     -> 127.0.0.1:45822

How to test connectivity & live edits:
  1. In "Controller (Live)" -> Receivers tab, "Linux Receiver (Live)"
     auto-appears under Nearby Receivers (or use Pair by IP: 127.0.0.1).
  2. Tap "Pair" and enter the 6-digit Pairing PIN shown on the Receiver window.
  3. Test Control (trackpad/keyboard), Files, Sync (clipboard/media), and Mirror.
  4. Edit any file in lib/ and save -> BOTH windows hot-reload automatically!

Keys here: [r] hot reload both  |  [R] hot restart both  |  [q] quit
========================================================================
EOF

  snapshot_dart_tree() {
    find "$ROOT_DIR/lib" -type f -name '*.dart' -printf '%T@ %s %p\n' | sort | sha256sum
  }

  LAST_SNAPSHOT="$(snapshot_dart_tree)"
  while kill -0 "$RECV_PID" 2>/dev/null && kill -0 "$CTRL_PID" 2>/dev/null; do
    CUR_SNAPSHOT="$(snapshot_dart_tree)"
    if [[ "$CUR_SNAPSHOT" != "$LAST_SNAPSHOT" ]]; then
      LAST_SNAPSHOT="$CUR_SNAPSHOT"
      info "Detected change in lib/ -> hot reloading both windows..."
      printf 'r\n' >&3
      printf 'r\n' >&4
    fi

    if [[ -t 0 ]] && IFS= read -rsn1 -t 1 KEY; then
      case "$KEY" in
        r)
          info "Manual hot reload -> both windows..."
          printf 'r\n' >&3
          printf 'r\n' >&4
          ;;
        R)
          info "Manual hot restart -> both windows..."
          printf 'R\n' >&3
          printf 'R\n' >&4
          ;;
        q|Q)
          info "Quitting live dev session..."
          printf 'q\n' >&3 2>/dev/null || true
          printf 'q\n' >&4 2>/dev/null || true
          break
          ;;
      esac
    else
      sleep 1
    fi
  done

  exit 0
fi

if $REBUILD; then
  echo "==> 2. Rebuilding Linux & Android release artifacts"
  "$FLUTTER_BIN" build linux --release
  "$FLUTTER_BIN" build apk --release
  pass "Rebuilt Linux and Android release artifacts"
fi

echo "==> 3. Verifying Linux release bundle (no install)"
[[ -x "$LINUX_BIN" ]] || fail "Missing executable Linux binary: $LINUX_BIN (run with --rebuild)"
[[ -f "$ROOT_DIR/build/linux/x64/release/bundle/data/flutter_assets/kernel_blob.bin" || -f "$LINUX_LIB_DIR/libapp.so" ]] || \
  fail "Missing Linux release Flutter bundle assets/libapp.so"

LDD_OUT="$(LD_LIBRARY_PATH="$LINUX_LIB_DIR${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" ldd "$LINUX_BIN")"
if grep -q "not found" <<<"$LDD_OUT"; then
  echo "$LDD_OUT" >&2
  fail "Missing shared library dependencies in Linux binary"
fi
grep -q "libflutter_linux_gtk.so" <<<"$LDD_OUT" || fail "libflutter_linux_gtk.so not linked"
grep -q "libXtst.so" <<<"$LDD_OUT" || fail "libXtst.so not linked"
pass "Linux binary & shared libraries (including libflutter_linux_gtk and libXtst) verified"

if $EMULATE; then
  info "Deferring Linux GUI launch to interactive --emulate session"
elif ! $SKIP_GUI && [[ -n "${DISPLAY:-}" || -n "${WAYLAND_DISPLAY:-}" ]]; then
  TMP_HOME="$(mktemp -d)"
  cleanup_gui() {
    rm -rf "$TMP_HOME"
  }
  trap cleanup_gui EXIT

  info "Running 3s isolated GUI smoke launch (XDG_DATA_HOME=$TMP_HOME)..."
  HOME="$TMP_HOME" XDG_DATA_HOME="$TMP_HOME" "$LINUX_BIN" >/tmp/control_linux_smoke.log 2>&1 &
  APP_PID=$!
  sleep 3
  if kill -0 "$APP_PID" 2>/dev/null; then
    kill "$APP_PID" 2>/dev/null || true
    wait "$APP_PID" 2>/dev/null || true
    pass "Linux GUI app stayed alive cleanly for 3s smoke test"
  else
    cat /tmp/control_linux_smoke.log >&2 || true
    fail "Linux GUI app exited prematurely during smoke test"
  fi
  rm -rf "$TMP_HOME"
  trap - EXIT
else
  info "Skipping Linux GUI smoke launch (no display or --skip-gui)"
fi

echo "==> 4. Verifying Android release APK (no device install)"
[[ -f "$APK_PATH" ]] || fail "Missing Android APK: $APK_PATH (run with --rebuild)"

unzip -tq "$APK_PATH" >/dev/null || fail "APK zip integrity check failed"
APK_LIST="$(unzip -Z1 "$APK_PATH")"
for required in \
  "classes.dex" \
  "lib/arm64-v8a/libapp.so" \
  "lib/arm64-v8a/libflutter.so" \
  "lib/armeabi-v7a/libapp.so" \
  "lib/x86_64/libapp.so"; do
  grep -qx "$required" <<<"$APK_LIST" || fail "APK missing expected entry: $required"
done
pass "APK archive integrity & arm64/armv7/x86_64 native libraries verified"

BUILD_TOOLS_DIR="$(ls -d "$ANDROID_SDK_DIR"/build-tools/* 2>/dev/null | sort -V | tail -n 1 || true)"
[[ -n "$BUILD_TOOLS_DIR" ]] || fail "Android build-tools not found in $ANDROID_SDK_DIR"

AAPT2="$BUILD_TOOLS_DIR/aapt2"
APKSIGNER="$BUILD_TOOLS_DIR/apksigner"

BADGING="$("$AAPT2" dump badging "$APK_PATH")"
grep -q "package: name='dev.jpan.control'" <<<"$BADGING" || fail "Unexpected Android applicationId in APK"
grep -q "application-label:'Control'" <<<"$BADGING" || fail "Unexpected application label in APK"

PERMS="$("$AAPT2" dump permissions "$APK_PATH")"
for required_perm in \
  "android.permission.INTERNET" \
  "android.permission.ACCESS_NETWORK_STATE" \
  "android.permission.ACCESS_WIFI_STATE" \
  "android.permission.CHANGE_WIFI_MULTICAST_STATE" \
  "android.permission.POST_NOTIFICATIONS" \
  "android.permission.CAMERA"; do
  grep -q "$required_perm" <<<"$PERMS" || fail "APK missing permission: $required_perm"
done

XML_DUMP="$("$AAPT2" dump xmltree "$APK_PATH" --file AndroidManifest.xml)"
if grep -qE "BIND_ACCESSIBILITY_SERVICE|BIND_NOTIFICATION_LISTENER_SERVICE" <<<"$XML_DUMP"; then
  fail "APK still declares restricted Accessibility or NotificationListener service"
fi
pass "APK package ID (dev.jpan.control), runtime permissions, and Play-Protect-safe manifest verified"

CERT_OUT="$("$APKSIGNER" verify --print-certs "$APK_PATH")"
grep -q "CN=Control App" <<<"$CERT_OUT" || fail "APK is not signed with Control release certificate"
if grep -q "CN=Android Debug" <<<"$CERT_OUT"; then
  fail "APK is still signed with the Android Debug key"
fi
pass "APK cryptographic signature verified (release keystore)"

echo "All Linux & Android build verification checks passed."

if ! $EMULATE; then
  exit 0
fi

echo "==> 5. Launching interactive Linux Receiver + Android Emulator Controller"
if $SKIP_GUI || [[ -z "${DISPLAY:-}" && -z "${WAYLAND_DISPLAY:-}" ]]; then
  fail "--emulate requires an active GUI display (DISPLAY or WAYLAND_DISPLAY) and cannot be combined with --skip-gui"
fi

ADB_BIN="$ANDROID_SDK_DIR/platform-tools/adb"
EMULATOR_BIN="$ANDROID_SDK_DIR/emulator/emulator"
AVDMANAGER_BIN="$ANDROID_SDK_DIR/cmdline-tools/latest/bin/avdmanager"
SDKMANAGER_BIN="$ANDROID_SDK_DIR/cmdline-tools/latest/bin/sdkmanager"

[[ -x "$ADB_BIN" ]] || fail "Missing adb at $ADB_BIN"

if [[ ! -x "$EMULATOR_BIN" || ! -d "$ANDROID_SDK_DIR/system-images/android-34/default/x86_64" ]]; then
  [[ -x "$SDKMANAGER_BIN" ]] || fail "Missing sdkmanager at $SDKMANAGER_BIN"
  info "Installing Android emulator and $SYS_IMG..."
  yes | "$SDKMANAGER_BIN" --sdk_root="$ANDROID_SDK_DIR" --licenses >/dev/null || true
  "$SDKMANAGER_BIN" --sdk_root="$ANDROID_SDK_DIR" "emulator" "$SYS_IMG"
fi

if ! "$EMULATOR_BIN" -list-avds | grep -qx "$AVD_NAME"; then
  [[ -x "$AVDMANAGER_BIN" ]] || fail "Missing avdmanager at $AVDMANAGER_BIN"
  info "Creating AVD '$AVD_NAME' ($SYS_IMG)..."
  echo "no" | "$AVDMANAGER_BIN" create avd -n "$AVD_NAME" -k "$SYS_IMG" --device "pixel_6" --force
fi

AVD_CFG="${HOME}/.android/avd/${AVD_NAME}.avd/config.ini"
if [[ -f "$AVD_CFG" ]]; then
  if grep -q '^hw\.keyboard=' "$AVD_CFG"; then
    sed -i 's/^hw\.keyboard=.*/hw.keyboard=yes/' "$AVD_CFG"
  else
    echo "hw.keyboard=yes" >> "$AVD_CFG"
  fi
fi

if [[ ! -r /dev/kvm || ! -w /dev/kvm ]]; then
  fail "Android x86_64 emulator requires read/write access to /dev/kvm. Grant permission with: sudo gpasswd -a \"\$USER\" kvm (then re-login or run 'newgrp kvm' / 'wsl --shutdown')."
fi

RECEIVER_PID=""
EMU_PID=""
STARTED_EMU=false
EMU_SERIAL=""

cleanup_emulate() {
  if [[ -n "$RECEIVER_PID" ]] && kill -0 "$RECEIVER_PID" 2>/dev/null; then
    kill "$RECEIVER_PID" 2>/dev/null || true
    wait "$RECEIVER_PID" 2>/dev/null || true
  fi
  if $STARTED_EMU; then
    if [[ -n "$EMU_SERIAL" ]]; then
      "$ADB_BIN" -s "$EMU_SERIAL" emu kill >/dev/null 2>&1 || true
    fi
    if [[ -n "$EMU_PID" ]] && kill -0 "$EMU_PID" 2>/dev/null; then
      kill "$EMU_PID" 2>/dev/null || true
      wait "$EMU_PID" 2>/dev/null || true
    fi
  fi
}
trap cleanup_emulate EXIT INT TERM

info "Starting Linux Receiver ($LINUX_BIN)..."
"$LINUX_BIN" >/tmp/control_linux_receiver.log 2>&1 &
RECEIVER_PID=$!
sleep 2
if ! kill -0 "$RECEIVER_PID" 2>/dev/null; then
  cat /tmp/control_linux_receiver.log >&2 || true
  fail "Linux Receiver failed to start (check /tmp/control_linux_receiver.log)"
fi
pass "Linux Receiver running (PID $RECEIVER_PID)"

"$ADB_BIN" start-server >/dev/null
EMU_SERIAL="$("$ADB_BIN" devices | awk '/^emulator-[0-9]+[[:space:]]+device$/ {print $1; exit}')"

if [[ -z "$EMU_SERIAL" ]]; then
  info "Booting Android Emulator AVD '$AVD_NAME'..."
  "$EMULATOR_BIN" -avd "$AVD_NAME" -no-snapshot-load -no-boot-anim -gpu swiftshader_indirect >/tmp/control_android_emulator.log 2>&1 &
  EMU_PID=$!
  STARTED_EMU=true

  for _ in $(seq 1 90); do
    if ! kill -0 "$EMU_PID" 2>/dev/null; then
      cat /tmp/control_android_emulator.log >&2 || true
      fail "Android Emulator exited prematurely (check /tmp/control_android_emulator.log)"
    fi
    EMU_SERIAL="$("$ADB_BIN" devices | awk '/^emulator-[0-9]+[[:space:]]+(device|offline)$/ {print $1; exit}')"
    if [[ -n "$EMU_SERIAL" ]]; then
      break
    fi
    sleep 1
  done
  [[ -n "$EMU_SERIAL" ]] || fail "Timed out waiting for Android Emulator to appear in adb devices"
else
  info "Reusing running Android Emulator: $EMU_SERIAL"
fi

info "Waiting for $EMU_SERIAL to finish booting Android..."
"$ADB_BIN" -s "$EMU_SERIAL" wait-for-device
BOOT_OK=false
for _ in $(seq 1 120); do
  if [[ "$("$ADB_BIN" -s "$EMU_SERIAL" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" == "1" ]]; then
    BOOT_OK=true
    break
  fi
  if $STARTED_EMU && ! kill -0 "$EMU_PID" 2>/dev/null; then
    cat /tmp/control_android_emulator.log >&2 || true
    fail "Android Emulator exited while booting"
  fi
  sleep 2
done
$BOOT_OK || fail "Timed out waiting for Android Emulator boot completion"
pass "Android Emulator ready ($EMU_SERIAL)"

"$ADB_BIN" -s "$EMU_SERIAL" reverse tcp:45821 tcp:45821
pass "ADB reverse tunnel ready (emulator 127.0.0.1:45821 -> host 127.0.0.1:45821)"

info "Installing and launching Control Android APK..."
"$ADB_BIN" -s "$EMU_SERIAL" install -r "$APK_PATH"
"$ADB_BIN" -s "$EMU_SERIAL" shell am start -W -n dev.jpan.control/.MainActivity >/dev/null
pass "Control Controller launched on $EMU_SERIAL"

cat <<EOF

========================================================================
Interactive Controller & Receiver Ready
========================================================================
  Linux Receiver : running (PID $RECEIVER_PID, log: /tmp/control_linux_receiver.log)
  Android App    : running on $EMU_SERIAL (AVD: $AVD_NAME)

How to pair and interact:
  1. Look at the 6-digit Pairing PIN in the Linux "Control Receiver" window.
  2. In the Android "Control" app, tap "Pair by IP / QR JSON".
  3. Enter Receiver IP: 10.0.2.2  (or 127.0.0.1 via adb reverse)
     TLS Port:          45821
     Pairing PIN:       <6-digit PIN from Linux window>
  4. Tap "Pair", then test Control (trackpad/keyboard), Files, Sync, and Mirror.

Close the Linux Receiver window or press Ctrl+C here to stop.
========================================================================
EOF

wait "$RECEIVER_PID" || true
