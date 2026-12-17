/// Supported trackpad gestures on the Controller that can trigger macros.
enum ControllerGesture {
  twoFingerTap('2-Finger Tap', 'Tap trackpad with 2 fingers'),
  threeFingerTap('3-Finger Tap', 'Tap trackpad with 3 fingers'),
  threeFingerSwipeUp('3-Finger Swipe Up', 'Swipe up with 3 fingers'),
  threeFingerSwipeDown('3-Finger Swipe Down', 'Swipe down with 3 fingers'),
  threeFingerSwipeLeft('3-Finger Swipe Left', 'Swipe left with 3 fingers'),
  threeFingerSwipeRight('3-Finger Swipe Right', 'Swipe right with 3 fingers'),
  pinchIn('Pinch In', 'Pinch 2 fingers together'),
  pinchOut('Pinch Out', 'Spread 2 fingers apart');

  const ControllerGesture(this.label, this.hint);
  final String label;
  final String hint;

  static ControllerGesture? fromName(String? raw) {
    if (raw == null) return null;
    for (final value in ControllerGesture.values) {
      if (value.name == raw) return value;
    }
    return null;
  }
}

/// Kind of remote action executed by a [GestureMacro].
enum MacroActionKind {
  none('Unassigned'),
  keyCombo('Key Shortcut'),
  mediaCommand('Media / Volume'),
  mouseClick('Mouse Click'),
  textSnippet('Text Macro'),
  macroSequence('Multi-Step Macro');

  const MacroActionKind(this.label);
  final String label;

  static MacroActionKind fromName(String? raw) {
    for (final value in MacroActionKind.values) {
      if (value.name == raw) return value;
    }
    return MacroActionKind.none;
  }
}

/// Configurable action or sequence of actions assigned to a [ControllerGesture].
class GestureMacro {
  const GestureMacro({
    required this.id,
    required this.name,
    required this.kind,
    this.key,
    this.modifiers = const [],
    this.mediaAction,
    this.mouseButton,
    this.text,
    this.steps = const [],
  });

  final String id;
  final String name;
  final MacroActionKind kind;
  final String? key;
  final List<String> modifiers;
  final String? mediaAction;
  final String? mouseButton;
  final String? text;
  final List<GestureMacro> steps;

  bool get isAssigned => kind != MacroActionKind.none;

  String get summary {
    switch (kind) {
      case MacroActionKind.none:
        return 'Not assigned';
      case MacroActionKind.keyCombo:
        final modPrefix = modifiers.isEmpty ? '' : '${modifiers.join('+')}+';
        return '$modPrefix${key ?? ''}';
      case MacroActionKind.mediaCommand:
        return 'Media: ${mediaAction ?? ''}';
      case MacroActionKind.mouseClick:
        return 'Click: ${mouseButton ?? 'left'}';
      case MacroActionKind.textSnippet:
        final preview = text ?? '';
        return preview.length > 24
            ? 'Text: "${preview.substring(0, 24)}..."'
            : 'Text: "$preview"';
      case MacroActionKind.macroSequence:
        return '$name (${steps.length} steps)';
    }
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'kind': kind.name,
        if (key != null) 'key': key,
        if (modifiers.isNotEmpty) 'modifiers': modifiers,
        if (mediaAction != null) 'mediaAction': mediaAction,
        if (mouseButton != null) 'mouseButton': mouseButton,
        if (text != null) 'text': text,
        if (steps.isNotEmpty)
          'steps': [for (final step in steps) step.toJson()],
      };

  static GestureMacro fromJson(Map<String, dynamic> json) {
    final rawMods = json['modifiers'];
    final mods = rawMods is List
        ? rawMods.whereType<String>().toList(growable: false)
        : const <String>[];
    final rawSteps = json['steps'];
    final parsedSteps = rawSteps is List
        ? rawSteps
            .whereType<Map>()
            .map((e) => GestureMacro.fromJson(Map<String, dynamic>.from(e)))
            .toList(growable: false)
        : const <GestureMacro>[];

    return GestureMacro(
      id: (json['id'] as String?) ?? 'macro',
      name: (json['name'] as String?) ?? 'Macro',
      kind: MacroActionKind.fromName(json['kind'] as String?),
      key: json['key'] as String?,
      modifiers: mods,
      mediaAction: json['mediaAction'] as String?,
      mouseButton: json['mouseButton'] as String?,
      text: json['text'] as String?,
      steps: parsedSteps,
    );
  }

  /// Ready-to-use macro presets that users can assign immediately or customize.
  static const List<GestureMacro> builtInPresets = [
    GestureMacro(
      id: 'preset_right_click',
      name: 'Right Click',
      kind: MacroActionKind.mouseClick,
      mouseButton: 'right',
    ),
    GestureMacro(
      id: 'preset_play_pause',
      name: 'Play / Pause',
      kind: MacroActionKind.mediaCommand,
      mediaAction: 'playPause',
    ),
    GestureMacro(
      id: 'preset_next_track',
      name: 'Next Track',
      kind: MacroActionKind.mediaCommand,
      mediaAction: 'next',
    ),
    GestureMacro(
      id: 'preset_prev_track',
      name: 'Previous Track',
      kind: MacroActionKind.mediaCommand,
      mediaAction: 'previous',
    ),
    GestureMacro(
      id: 'preset_mute',
      name: 'Mute Audio',
      kind: MacroActionKind.mediaCommand,
      mediaAction: 'mute',
    ),
    GestureMacro(
      id: 'preset_copy',
      name: 'Copy (Ctrl+C)',
      kind: MacroActionKind.keyCombo,
      key: 'c',
      modifiers: ['ctrl'],
    ),
    GestureMacro(
      id: 'preset_paste',
      name: 'Paste (Ctrl+V)',
      kind: MacroActionKind.keyCombo,
      key: 'v',
      modifiers: ['ctrl'],
    ),
    GestureMacro(
      id: 'preset_switch_window',
      name: 'Switch Window (Alt+Tab)',
      kind: MacroActionKind.keyCombo,
      key: 'Tab',
      modifiers: ['alt'],
    ),
    GestureMacro(
      id: 'preset_close_tab',
      name: 'Close Tab (Ctrl+W)',
      kind: MacroActionKind.keyCombo,
      key: 'w',
      modifiers: ['ctrl'],
    ),
    GestureMacro(
      id: 'preset_zoom_in',
      name: 'Zoom In (Ctrl+=)',
      kind: MacroActionKind.keyCombo,
      key: 'equal',
      modifiers: ['ctrl'],
    ),
    GestureMacro(
      id: 'preset_zoom_out',
      name: 'Zoom Out (Ctrl+-)',
      kind: MacroActionKind.keyCombo,
      key: 'minus',
      modifiers: ['ctrl'],
    ),
  ];
}

/// Curated 1-tap macro profile configuring multiple trackpad gestures at once.
class GestureMacroProfile {
  const GestureMacroProfile({
    required this.id,
    required this.name,
    required this.description,
    required this.assignments,
  });

  final String id;
  final String name;
  final String description;
  final Map<ControllerGesture, GestureMacro> assignments;

  static const List<GestureMacroProfile> builtInProfiles = [
    GestureMacroProfile(
      id: 'profile_desktop',
      name: 'Desktop',
      description: 'Right click, Alt+Tab switching, and zoom',
      assignments: {
        ControllerGesture.twoFingerTap: GestureMacro(
          id: 'preset_right_click',
          name: 'Right Click',
          kind: MacroActionKind.mouseClick,
          mouseButton: 'right',
        ),
        ControllerGesture.threeFingerTap: GestureMacro(
          id: 'preset_middle_click',
          name: 'Middle Click',
          kind: MacroActionKind.mouseClick,
          mouseButton: 'middle',
        ),
        ControllerGesture.threeFingerSwipeLeft: GestureMacro(
          id: 'preset_switch_window',
          name: 'Switch Window (Alt+Tab)',
          kind: MacroActionKind.keyCombo,
          key: 'Tab',
          modifiers: ['alt'],
        ),
        ControllerGesture.threeFingerSwipeRight: GestureMacro(
          id: 'preset_switch_window_back',
          name: 'Prev Window (Alt+Shift+Tab)',
          kind: MacroActionKind.keyCombo,
          key: 'Tab',
          modifiers: ['alt', 'shift'],
        ),
        ControllerGesture.threeFingerSwipeUp: GestureMacro(
          id: 'preset_overview',
          name: 'Super / Overview',
          kind: MacroActionKind.keyCombo,
          key: 'Super_L',
        ),
        ControllerGesture.pinchIn: GestureMacro(
          id: 'preset_zoom_out',
          name: 'Zoom Out (Ctrl+-)',
          kind: MacroActionKind.keyCombo,
          key: 'minus',
          modifiers: ['ctrl'],
        ),
        ControllerGesture.pinchOut: GestureMacro(
          id: 'preset_zoom_in',
          name: 'Zoom In (Ctrl+=)',
          kind: MacroActionKind.keyCombo,
          key: 'equal',
          modifiers: ['ctrl'],
        ),
      },
    ),
    GestureMacroProfile(
      id: 'profile_media',
      name: 'Media',
      description: 'Play/pause, track skip, and volume gestures',
      assignments: {
        ControllerGesture.twoFingerTap: GestureMacro(
          id: 'preset_play_pause',
          name: 'Play / Pause',
          kind: MacroActionKind.mediaCommand,
          mediaAction: 'playPause',
        ),
        ControllerGesture.threeFingerTap: GestureMacro(
          id: 'preset_mute',
          name: 'Mute Audio',
          kind: MacroActionKind.mediaCommand,
          mediaAction: 'mute',
        ),
        ControllerGesture.threeFingerSwipeLeft: GestureMacro(
          id: 'preset_prev_track',
          name: 'Previous Track',
          kind: MacroActionKind.mediaCommand,
          mediaAction: 'previous',
        ),
        ControllerGesture.threeFingerSwipeRight: GestureMacro(
          id: 'preset_next_track',
          name: 'Next Track',
          kind: MacroActionKind.mediaCommand,
          mediaAction: 'next',
        ),
        ControllerGesture.threeFingerSwipeUp: GestureMacro(
          id: 'preset_vol_up',
          name: 'Volume Up',
          kind: MacroActionKind.mediaCommand,
          mediaAction: 'volumeUp',
        ),
        ControllerGesture.threeFingerSwipeDown: GestureMacro(
          id: 'preset_vol_down',
          name: 'Volume Down',
          kind: MacroActionKind.mediaCommand,
          mediaAction: 'volumeDown',
        ),
      },
    ),
    GestureMacroProfile(
      id: 'profile_browser',
      name: 'Browser',
      description: 'Tab switching, close tab, back/forward, and zoom',
      assignments: {
        ControllerGesture.twoFingerTap: GestureMacro(
          id: 'preset_right_click',
          name: 'Right Click',
          kind: MacroActionKind.mouseClick,
          mouseButton: 'right',
        ),
        ControllerGesture.threeFingerTap: GestureMacro(
          id: 'preset_close_tab',
          name: 'Close Tab (Ctrl+W)',
          kind: MacroActionKind.keyCombo,
          key: 'w',
          modifiers: ['ctrl'],
        ),
        ControllerGesture.threeFingerSwipeLeft: GestureMacro(
          id: 'preset_browser_back',
          name: 'Back (Alt+Left)',
          kind: MacroActionKind.keyCombo,
          key: 'Left',
          modifiers: ['alt'],
        ),
        ControllerGesture.threeFingerSwipeRight: GestureMacro(
          id: 'preset_browser_fwd',
          name: 'Forward (Alt+Right)',
          kind: MacroActionKind.keyCombo,
          key: 'Right',
          modifiers: ['alt'],
        ),
        ControllerGesture.threeFingerSwipeUp: GestureMacro(
          id: 'preset_new_tab',
          name: 'New Tab (Ctrl+T)',
          kind: MacroActionKind.keyCombo,
          key: 't',
          modifiers: ['ctrl'],
        ),
        ControllerGesture.pinchIn: GestureMacro(
          id: 'preset_zoom_out',
          name: 'Zoom Out (Ctrl+-)',
          kind: MacroActionKind.keyCombo,
          key: 'minus',
          modifiers: ['ctrl'],
        ),
        ControllerGesture.pinchOut: GestureMacro(
          id: 'preset_zoom_in',
          name: 'Zoom In (Ctrl+=)',
          kind: MacroActionKind.keyCombo,
          key: 'equal',
          modifiers: ['ctrl'],
        ),
      },
    ),
  ];
}
