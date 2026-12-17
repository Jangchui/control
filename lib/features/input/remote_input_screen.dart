import 'package:material_ui/material_ui.dart';

import '../../core/models/gesture_macro.dart';
import '../../core/state/control_controller.dart';

/// Multi-touch trackpad, mouse buttons, shortcut keys, and text input UI.
class RemoteInputScreen extends StatefulWidget {
  const RemoteInputScreen({super.key, required this.controller});

  final ControlController controller;

  @override
  State<RemoteInputScreen> createState() => _RemoteInputScreenState();
}

class _RemoteInputScreenState extends State<RemoteInputScreen> {
  final TextEditingController _textController = TextEditingController();
  final Set<String> _activeModifiers = {};
  Offset? _lastFocalPoint;
  bool _dragLocked = false;
  double _sensitivity = 1.5;

  // Multi-finger gesture stroke tracking.
  final Map<int, Offset> _pointerDownPositions = {};
  int _maxPointersInStroke = 0;
  double _maxPointerTravel = 0;
  DateTime? _strokeStartTime;
  Offset _threeFingerDelta = Offset.zero;
  bool _strokeGestureTriggered = false;

  static const _modifiers = [
    ('ctrl', 'Ctrl'),
    ('alt', 'Alt'),
    ('shift', 'Shift'),
    ('meta', 'Cmd/Win'),
  ];

  static const _quickKeys = [
    ('Escape', 'Esc'),
    ('Tab', 'Tab'),
    ('BackSpace', 'Bksp'),
    ('Return', 'Enter'),
    ('space', 'Space'),
    ('Left', '◀'),
    ('Up', '▲'),
    ('Down', '▼'),
    ('Right', '▶'),
  ];

  @override
  void dispose() {
    _textController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final activePeer = widget.controller.activePeer;
    final scheme = Theme.of(context).colorScheme;
    final targetUnsupported =
        activePeer != null && !activePeer.platform.supportsRemoteControlTarget;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (targetUnsupported) ...[
            Card(
              color: scheme.secondaryContainer,
              child: const Padding(
                padding: EdgeInsets.all(12),
                child: Text(
                  'Remote control into iOS is restricted by iOS. '
                  'Use this device as a trackpad to control a PC instead.',
                ),
              ),
            ),
            const SizedBox(height: 8),
          ],
          Row(
            children: [
              Text(
                'Sensitivity',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
              ),
              Expanded(
                child: Slider(
                  min: 0.5,
                  max: 3.0,
                  divisions: 10,
                  value: _sensitivity,
                  label: '${_sensitivity.toStringAsFixed(1)}x',
                  onChanged: (v) => setState(() => _sensitivity = v),
                ),
              ),
              FilterChip(
                label: const Text('Drag Lock'),
                selected: _dragLocked,
                onSelected: _toggleDragLock,
              ),
              const SizedBox(width: 6),
              OutlinedButton.icon(
                onPressed: () => _showGesturesSheet(context),
                icon: const Icon(Icons.gesture, size: 18),
                label: const Text('Gestures'),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Expanded(
            child: Card(
              clipBehavior: Clip.antiAlias,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: BorderSide(
                  color: widget.controller.isConnected
                      ? scheme.primary.withValues(alpha: 0.45)
                      : scheme.outlineVariant,
                  width: widget.controller.isConnected ? 1.5 : 1,
                ),
              ),
              child: Container(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      scheme.primaryContainer.withValues(alpha: 0.25),
                      scheme.tertiaryContainer.withValues(alpha: 0.18),
                    ],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                ),
                child: Listener(
                  onPointerDown: _handlePointerDown,
                  onPointerMove: _handlePointerMove,
                  onPointerUp: _handlePointerUp,
                  onPointerCancel: _handlePointerCancel,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onScaleStart: (details) {
                      _lastFocalPoint = details.focalPoint;
                      _threeFingerDelta = Offset.zero;
                    },
                    onScaleUpdate: (details) {
                      final prev = _lastFocalPoint ?? details.focalPoint;
                      final delta = details.focalPoint - prev;
                      _lastFocalPoint = details.focalPoint;

                      if (details.pointerCount >= 3) {
                        _threeFingerDelta += delta;
                        if (!_strokeGestureTriggered &&
                            _threeFingerDelta.distance >= 42) {
                          _strokeGestureTriggered = true;
                          final gesture = _classifyThreeFingerSwipe(
                            _threeFingerDelta,
                          );
                          widget.controller.triggerControllerGesture(gesture);
                        }
                        return;
                      }

                      if (details.pointerCount == 2 &&
                          !_strokeGestureTriggered &&
                          (details.scale - 1.0).abs() >= 0.25) {
                        _strokeGestureTriggered = true;
                        final gesture = details.scale > 1.0
                            ? ControllerGesture.pinchOut
                            : ControllerGesture.pinchIn;
                        widget.controller.triggerControllerGesture(gesture);
                        return;
                      }

                      if (delta.dx == 0 && delta.dy == 0) return;

                      if (details.pointerCount == 2 && !_strokeGestureTriggered) {
                        widget.controller.sendScroll(delta.dx, delta.dy);
                      } else if (details.pointerCount == 1) {
                        widget.controller.sendPointerMove(
                          delta.dx * _sensitivity,
                          delta.dy * _sensitivity,
                        );
                      }
                    },
                    onScaleEnd: (_) {
                      _lastFocalPoint = null;
                      _threeFingerDelta = Offset.zero;
                    },
                    onTap: () => widget.controller.sendPointerClick('left'),
                    onDoubleTap: () {
                      widget.controller.sendPointerClick('left');
                      widget.controller.sendPointerClick('left');
                    },
                    onSecondaryTap: () =>
                        widget.controller.sendPointerClick('right'),
                    child: Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: widget.controller.isConnected
                                  ? scheme.primaryContainer
                                  : scheme.surfaceContainerHighest,
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              Icons.touch_app_outlined,
                              size: 28,
                              color: widget.controller.isConnected
                                  ? scheme.onPrimaryContainer
                                  : scheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            widget.controller.isConnected
                                ? (activePeer?.deviceName ?? 'Trackpad')
                                : 'Trackpad',
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '1 finger move · 2 fingers scroll · multi-finger gestures',
                            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                          ),
                          if (widget.controller.lastTriggeredGestureLabel !=
                              null) ...[
                            const SizedBox(height: 10),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: scheme.primaryContainer,
                                borderRadius: BorderRadius.circular(16),
                              ),
                              child: Text(
                                widget.controller.lastTriggeredGestureLabel!,
                                style: Theme.of(context)
                                    .textTheme
                                    .labelSmall
                                    ?.copyWith(
                                      color: scheme.onPrimaryContainer,
                                      fontWeight: FontWeight.w600,
                                    ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () => widget.controller.sendPointerClick('left'),
                  child: const Text('Left'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton(
                  onPressed: () => widget.controller.sendPointerClick('middle'),
                  child: const Text('Middle'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton(
                  onPressed: () => widget.controller.sendPointerClick('right'),
                  child: const Text('Right'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final (wire, label) in _modifiers)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: FilterChip(
                      label: Text(label),
                      selected: _activeModifiers.contains(wire),
                      onSelected: (selected) {
                        setState(() {
                          if (selected) {
                            _activeModifiers.add(wire);
                          } else {
                            _activeModifiers.remove(wire);
                          }
                        });
                      },
                    ),
                  ),
                for (final (keyName, label) in _quickKeys)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ActionChip(
                      label: Text(label),
                      onPressed: () => _sendKey(keyName),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _textController,
                  decoration: const InputDecoration(
                    hintText: 'Type text to send...',
                  ),
                  onSubmitted: _submitText,
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: () => _submitText(_textController.text),
                child: const Text('Send'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  void _handlePointerDown(PointerDownEvent event) {
    if (_pointerDownPositions.isEmpty) {
      _maxPointersInStroke = 0;
      _maxPointerTravel = 0;
      _strokeStartTime = DateTime.now();
      _strokeGestureTriggered = false;
    }
    _pointerDownPositions[event.pointer] = event.localPosition;
    if (_pointerDownPositions.length > _maxPointersInStroke) {
      _maxPointersInStroke = _pointerDownPositions.length;
    }
  }

  void _handlePointerMove(PointerMoveEvent event) {
    final start = _pointerDownPositions[event.pointer];
    if (start == null) return;
    final dist = (event.localPosition - start).distance;
    if (dist > _maxPointerTravel) {
      _maxPointerTravel = dist;
    }
  }

  void _handlePointerUp(PointerUpEvent event) {
    _pointerDownPositions.remove(event.pointer);
    if (_pointerDownPositions.isNotEmpty) return;

    final start = _strokeStartTime;
    final elapsedMs =
        start == null ? 999 : DateTime.now().difference(start).inMilliseconds;
    if (!_strokeGestureTriggered && elapsedMs <= 320 && _maxPointerTravel < 18) {
      if (_maxPointersInStroke == 2) {
        widget.controller.triggerControllerGesture(
          ControllerGesture.twoFingerTap,
        );
      } else if (_maxPointersInStroke >= 3) {
        widget.controller.triggerControllerGesture(
          ControllerGesture.threeFingerTap,
        );
      }
    }
  }

  void _handlePointerCancel(PointerCancelEvent event) {
    _pointerDownPositions.remove(event.pointer);
  }

  ControllerGesture _classifyThreeFingerSwipe(Offset delta) {
    if (delta.dx.abs() >= delta.dy.abs()) {
      return delta.dx < 0
          ? ControllerGesture.threeFingerSwipeLeft
          : ControllerGesture.threeFingerSwipeRight;
    }
    return delta.dy < 0
        ? ControllerGesture.threeFingerSwipeUp
        : ControllerGesture.threeFingerSwipeDown;
  }

  Future<void> _showGesturesSheet(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetCtx) {
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.7,
          maxChildSize: 0.9,
          builder: (_, scrollController) {
            return AnimatedBuilder(
              animation: widget.controller,
              builder: (ctx, _) {
                final scheme = Theme.of(ctx).colorScheme;
                return Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Trackpad Gestures & Macros',
                        style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Assign shortcuts, media controls, text, or multi-step macros.',
                        style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final profile
                              in GestureMacroProfile.builtInProfiles)
                            ActionChip(
                              avatar: const Icon(Icons.auto_awesome, size: 16),
                              label: Text('${profile.name} Profile'),
                              onPressed: () =>
                                  widget.controller.applyGestureProfile(profile),
                            ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Expanded(
                        child: ListView.separated(
                          controller: scrollController,
                          itemCount: ControllerGesture.values.length,
                          separatorBuilder: (_, __) => const SizedBox(height: 8),
                          itemBuilder: (_, index) {
                            final gesture = ControllerGesture.values[index];
                            final assigned =
                                widget.controller.macroForGesture(gesture);
                            return Card(
                              child: ListTile(
                                title: Text(gesture.label),
                                subtitle: Text(
                                  assigned != null
                                      ? '${assigned.name} (${assigned.summary})'
                                      : gesture.hint,
                                ),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (assigned != null)
                                      IconButton(
                                        tooltip: 'Test macro',
                                        onPressed: () => widget.controller
                                            .triggerControllerGesture(gesture),
                                        icon: const Icon(
                                          Icons.play_arrow,
                                          size: 20,
                                        ),
                                      ),
                                    TextButton(
                                      onPressed: () => _showMacroEditorDialog(
                                        ctx,
                                        gesture,
                                      ),
                                      child: Text(
                                        assigned != null ? 'Edit' : 'Assign',
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                );
              },
            );
          },
        );
      },
    );
  }

  Future<void> _showMacroEditorDialog(
    BuildContext context,
    ControllerGesture gesture,
  ) async {
    final current = widget.controller.macroForGesture(gesture);
    final selected = await showDialog<GestureMacro?>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(gesture.label),
        children: [
          if (current != null)
            SimpleDialogOption(
              onPressed: () => Navigator.of(ctx).pop(
                const GestureMacro(
                  id: 'none',
                  name: 'Unassigned',
                  kind: MacroActionKind.none,
                ),
              ),
              child: const Text('Clear assignment'),
            ),
          SimpleDialogOption(
            onPressed: () async {
              Navigator.of(ctx).pop();
              final custom = await _showCustomMacroDialog(context, gesture);
              if (custom != null) {
                await widget.controller.setGestureMacro(gesture, custom);
              }
            },
            child: const Text('Custom Shortcut / Text / Multi-Step Macro...'),
          ),
          const Divider(),
          for (final preset in GestureMacro.builtInPresets)
            SimpleDialogOption(
              onPressed: () => Navigator.of(ctx).pop(preset),
              child: Text('${preset.name} — ${preset.summary}'),
            ),
        ],
      ),
    );
    if (selected != null) {
      await widget.controller.setGestureMacro(
        gesture,
        selected.isAssigned ? selected : null,
      );
    }
  }

  Future<GestureMacro?> _showCustomMacroDialog(
    BuildContext context,
    ControllerGesture gesture,
  ) async {
    final nameController = TextEditingController(text: '${gesture.label} Macro');
    final keyController = TextEditingController(text: 'Return');
    final textController = TextEditingController();
    final selectedMods = <String>{};
    final steps = <GestureMacro>[];
    var kind = MacroActionKind.keyCombo;

    final result = await showDialog<GestureMacro>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text('Custom Macro · ${gesture.label}'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: nameController,
                  decoration: const InputDecoration(labelText: 'Macro name'),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<MacroActionKind>(
                  initialValue: kind,
                  decoration: const InputDecoration(labelText: 'Action type'),
                  items: const [
                    DropdownMenuItem(
                      value: MacroActionKind.keyCombo,
                      child: Text('Key Shortcut'),
                    ),
                    DropdownMenuItem(
                      value: MacroActionKind.textSnippet,
                      child: Text('Text Macro'),
                    ),
                    DropdownMenuItem(
                      value: MacroActionKind.macroSequence,
                      child: Text('Multi-Step Macro'),
                    ),
                  ],
                  onChanged: (v) {
                    if (v != null) setDialogState(() => kind = v);
                  },
                ),
                const SizedBox(height: 10),
                if (kind == MacroActionKind.keyCombo) ...[
                  Wrap(
                    spacing: 6,
                    children: [
                      for (final (wire, label) in _modifiers)
                        FilterChip(
                          label: Text(label),
                          selected: selectedMods.contains(wire),
                          onSelected: (sel) => setDialogState(() {
                            if (sel) {
                              selectedMods.add(wire);
                            } else {
                              selectedMods.remove(wire);
                            }
                          }),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: keyController,
                    decoration: const InputDecoration(
                      labelText: 'Key (e.g. Tab, c, Escape, F5)',
                    ),
                  ),
                ] else if (kind == MacroActionKind.textSnippet) ...[
                  TextField(
                    controller: textController,
                    maxLines: 2,
                    decoration: const InputDecoration(
                      labelText: 'Text to type on receiver',
                    ),
                  ),
                ] else if (kind == MacroActionKind.macroSequence) ...[
                  Text(
                    'Steps (${steps.length}):',
                    style: Theme.of(ctx).textTheme.labelMedium,
                  ),
                  for (var i = 0; i < steps.length; i++)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text('${i + 1}. ${steps[i].name}'),
                      trailing: IconButton(
                        icon: const Icon(Icons.close, size: 16),
                        onPressed: () =>
                            setDialogState(() => steps.removeAt(i)),
                      ),
                    ),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final preset in GestureMacro.builtInPresets.take(6))
                        ActionChip(
                          label: Text('+ ${preset.name}'),
                          onPressed: () =>
                              setDialogState(() => steps.add(preset)),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final id = 'custom_${DateTime.now().millisecondsSinceEpoch}';
                final name = nameController.text.trim().isEmpty
                    ? '${gesture.label} Macro'
                    : nameController.text.trim();
                final macro = switch (kind) {
                  MacroActionKind.keyCombo => GestureMacro(
                      id: id,
                      name: name,
                      kind: MacroActionKind.keyCombo,
                      key: keyController.text.trim(),
                      modifiers: selectedMods.toList(growable: false),
                    ),
                  MacroActionKind.textSnippet => GestureMacro(
                      id: id,
                      name: name,
                      kind: MacroActionKind.textSnippet,
                      text: textController.text,
                    ),
                  MacroActionKind.macroSequence => GestureMacro(
                      id: id,
                      name: name,
                      kind: MacroActionKind.macroSequence,
                      steps: List.unmodifiable(steps),
                    ),
                  _ => null,
                };
                Navigator.of(ctx).pop(macro);
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );

    nameController.dispose();
    keyController.dispose();
    textController.dispose();
    return result;
  }

  void _toggleDragLock(bool enabled) {
    setState(() => _dragLocked = enabled);
    widget.controller.sendPointerClick(
      'left',
      action: enabled ? 'down' : 'up',
    );
  }

  void _sendKey(String key) {
    widget.controller.sendKeyEvent(
      key,
      modifiers: _activeModifiers.toList(growable: false),
    );
  }

  void _submitText(String value) {
    final text = value;
    if (text.isEmpty) return;
    if (_activeModifiers.isNotEmpty && text.length == 1) {
      _sendKey(text);
    } else {
      widget.controller.sendTextInput(text);
    }
    _textController.clear();
  }
}
