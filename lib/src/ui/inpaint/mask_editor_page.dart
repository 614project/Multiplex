import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;

import '../theme.dart';

/// What the mask editor produced: a new mask, or null [png] when everything was erased.
class MaskEditResult {
  const MaskEditResult(this.png);

  /// Black and white PNG the size of the source image, white where it is repainted.
  final Uint8List? png;
}

/// Opens the mask editor for the image at [sourcePath], starting from the mask at [maskPath].
/// Returns null when the editor was closed without saving. Throws when the images can't be read.
Future<MaskEditResult?> openMaskEditor(
  BuildContext context, {
  required String sourcePath,
  String? maskPath,
  String? subtitle,
}) async {
  final images = await MaskEditorImages.load(sourcePath, maskPath);
  if (!context.mounted) {
    return null;
  }

  return Navigator.of(context).push<MaskEditResult>(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => MaskEditorPage(images: images, subtitle: subtitle),
    ),
  );
}

/// The decoded source image and, in the editor's form, the existing mask.
class MaskEditorImages {
  const MaskEditorImages(this.source, this.mask);

  final ui.Image source;

  /// White, opaque where masked; null without a mask.
  final ui.Image? mask;

  static Future<MaskEditorImages> load(String sourcePath, String? maskPath) async {
    final source = await _decode(await File(sourcePath).readAsBytes());
    if (maskPath == null) {
      return MaskEditorImages(source, null);
    }

    final maskBytes = await File(maskPath).readAsBytes();
    final (width, height) = (source.width, source.height);
    final alpha = await Isolate.run(() => _alphaMask(maskBytes, width, height));
    return MaskEditorImages(source, await _fromPixels(alpha, width, height));
  }

  static Future<ui.Image> _decode(Uint8List bytes) async {
    final codec = await ui.instantiateImageCodec(bytes);
    try {
      return (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
  }

  static Future<ui.Image> _fromPixels(Uint8List rgba, int width, int height) {
    final completer = Completer<ui.Image>();
    ui.decodeImageFromPixels(rgba, width, height, ui.PixelFormat.rgba8888, completer.complete);
    return completer.future;
  }

  /// Turns a stored black and white mask into the editor's form: white, opaque where masked.
  static Uint8List _alphaMask(Uint8List png, int width, int height) {
    var decoded = img.decodeImage(png);
    if (decoded == null) {
      throw const FormatException('The mask could not be read.');
    }

    if (decoded.width != width || decoded.height != height) {
      decoded = img.copyResize(decoded, width: width, height: height);
    }

    final rgba = Uint8List(width * height * 4);
    var index = 0;
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final pixel = decoded.getPixel(x, y);
        final value = (pixel.luminanceNormalized * pixel.aNormalized * 255).round().clamp(0, 255);
        rgba[index++] = value;
        rgba[index++] = value;
        rgba[index++] = value;
        rgba[index++] = value;
      }
    }

    return rgba;
  }
}

enum MaskTool { brush, eraser }

/// Paints an inpainting mask over a source image: brush and eraser with undo/redo, invert and
/// clear. One finger or the left mouse button paints; two fingers, the right or middle mouse
/// button and trackpads move the view; pinching, scrolling and trackpads zoom.
class MaskEditorPage extends StatefulWidget {
  const MaskEditorPage({super.key, required this.images, this.subtitle});

  final MaskEditorImages images;
  final String? subtitle;

  static const canvasKey = ValueKey('mask-editor-canvas');

  @override
  State<MaskEditorPage> createState() => _MaskEditorPageState();
}

/// A painted or erased line in image pixels.
class _Stroke {
  _Stroke(this.tool, this.width, Offset start) : points = [start];

  final MaskTool tool;
  final double width;
  final List<Offset> points;

  void paint(Canvas canvas) {
    final paint = Paint()
      ..color = const Color(0xFFFFFFFF)
      ..isAntiAlias = true
      ..blendMode = tool == MaskTool.eraser ? BlendMode.clear : BlendMode.srcOver;
    if (points.length == 1) {
      canvas.drawCircle(points.single, width / 2, paint);
      return;
    }

    final path = Path()..moveTo(points.first.dx, points.first.dy);
    for (final point in points.skip(1)) {
      path.lineTo(point.dx, point.dy);
    }

    canvas.drawPath(
      path,
      paint
        ..style = PaintingStyle.stroke
        ..strokeWidth = width
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }
}

/// The mask at one point in the edit history: a raster [base] (white with alpha where masked) and
/// the strokes drawn on top of it.
@immutable
class _MaskState {
  const _MaskState(this.base, this.strokes);

  final ui.Image? base;
  final List<_Stroke> strokes;

  bool get isEmpty => base == null && strokes.isEmpty;
}

class _MaskEditorPageState extends State<MaskEditorPage> {
  static const _historyLimit = 40;

  /// Strokes are merged into the base image every so often so painting stays fast.
  static const _flattenAfter = 24;

  late final ui.Image _source = widget.images.source;
  late _MaskState _state = _MaskState(widget.images.mask, const []);
  final List<_MaskState> _undo = [];
  final List<_MaskState> _redo = [];
  bool _dirty = false;
  bool _saving = false;

  MaskTool _tool = MaskTool.brush;
  double _brushSize = 48;

  // View transform: screen = image * _scale + _offset.
  double _scale = 1;
  Offset _offset = Offset.zero;
  Size? _viewport;
  bool _userMovedView = false;

  // Pointer tracking.
  final Map<int, Offset> _pointers = {};
  _Stroke? _active;
  int? _strokePointer;
  int? _panPointer;
  ({Offset focal, double distance, double scale, Offset offset})? _pinch;
  ({double scale, Offset offset})? _trackpad;
  Offset? _hover;

  final FocusNode _focus = FocusNode(debugLabel: 'Mask editor');

  @override
  void initState() {
    super.initState();
    _brushSize = (math.max(_width, _height) / 16).roundToDouble().clamp(8, 400);
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  int get _width => _source.width;
  int get _height => _source.height;

  // ---------------------------------------------------------------------------------------------
  // Mask rendering
  // ---------------------------------------------------------------------------------------------

  Rect get _bounds => Rect.fromLTWH(0, 0, _width.toDouble(), _height.toDouble());

  void _paintMask(Canvas canvas, _MaskState state, {_Stroke? extra}) {
    canvas.saveLayer(_bounds, Paint());
    final base = state.base;
    if (base != null) {
      canvas.drawImage(base, Offset.zero, Paint());
    }

    for (final stroke in state.strokes) {
      stroke.paint(canvas);
    }

    extra?.paint(canvas);
    canvas.restore();
  }

  /// Renders [state] at the source size, optionally inverted.
  Future<ui.Image> _rasterize(_MaskState state, {bool invert = false}) {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, _bounds);
    if (invert) {
      canvas
        ..saveLayer(_bounds, Paint())
        ..drawRect(_bounds, Paint()..color = const Color(0xFFFFFFFF))
        ..saveLayer(_bounds, Paint()..blendMode = BlendMode.dstOut);
      _paintMask(canvas, state);
      canvas
        ..restore()
        ..restore();
    } else {
      _paintMask(canvas, state);
    }

    final picture = recorder.endRecording();
    try {
      return picture.toImage(_width, _height);
    } finally {
      picture.dispose();
    }
  }

  Future<Uint8List?> _exportPng() async {
    final masked = await _rasterize(_state);
    final pixels = await masked.toByteData();
    final hasMask = pixels != null && _anyAlpha(pixels);
    if (!hasMask) {
      return null;
    }

    final recorder = ui.PictureRecorder();
    Canvas(recorder, _bounds)
      ..drawRect(_bounds, Paint()..color = const Color(0xFF000000))
      ..drawImage(masked, Offset.zero, Paint());
    final picture = recorder.endRecording();
    final image = await picture.toImage(_width, _height);
    picture.dispose();
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return png?.buffer.asUint8List();
  }

  static bool _anyAlpha(ByteData rgba) {
    for (var index = 3; index < rgba.lengthInBytes; index += 4) {
      if (rgba.getUint8(index) > 4) {
        return true;
      }
    }

    return false;
  }

  // ---------------------------------------------------------------------------------------------
  // History
  // ---------------------------------------------------------------------------------------------

  void _push(_MaskState next) {
    _undo.add(_state);
    if (_undo.length > _historyLimit) {
      _undo.removeAt(0);
    }

    _redo.clear();
    _state = next;
    _dirty = true;
  }

  void _undoStep() {
    if (_undo.isEmpty || _active != null) {
      return;
    }

    setState(() {
      _redo.add(_state);
      _state = _undo.removeLast();
      _dirty = true;
    });
  }

  void _redoStep() {
    if (_redo.isEmpty || _active != null) {
      return;
    }

    setState(() {
      _undo.add(_state);
      _state = _redo.removeLast();
      _dirty = true;
    });
  }

  Future<void> _invert() async {
    final inverted = await _rasterize(_state, invert: true);
    if (mounted) {
      setState(() => _push(_MaskState(inverted, const [])));
    }
  }

  void _clear() {
    if (_state.isEmpty) {
      return;
    }

    setState(() => _push(const _MaskState(null, [])));
  }

  Future<void> _fillAll() async {
    final filled = await _rasterize(const _MaskState(null, []), invert: true);
    if (mounted) {
      setState(() => _push(_MaskState(filled, const [])));
    }
  }

  Future<void> _flattenIfNeeded() async {
    final state = _state;
    if (state.strokes.length < _flattenAfter) {
      return;
    }

    final flattened = await _rasterize(state);
    // Only swap when nothing changed meanwhile; the history keeps the unflattened states.
    if (mounted && identical(_state, state)) {
      setState(() => _state = _MaskState(flattened, const []));
    }
  }

  // ---------------------------------------------------------------------------------------------
  // View transform
  // ---------------------------------------------------------------------------------------------

  void _fit(Size viewport) {
    if (viewport.isEmpty) {
      return;
    }

    _scale = math.min(viewport.width / _width, viewport.height / _height) * 0.94;
    _offset = Offset((viewport.width - _width * _scale) / 2, (viewport.height - _height * _scale) / 2);
  }

  Offset _toImage(Offset screen) => (screen - _offset) / _scale;

  void _zoomAt(Offset focal, double factor) {
    final scale = (_scale * factor).clamp(_minScale, 32.0);
    final image = _toImage(focal);
    setState(() {
      _scale = scale;
      _offset = focal - image * scale;
      _userMovedView = true;
    });
  }

  double get _minScale {
    final viewport = _viewport;
    if (viewport == null) {
      return 0.05;
    }

    return math.min(viewport.width / _width, viewport.height / _height) * 0.25;
  }

  // ---------------------------------------------------------------------------------------------
  // Pointer handling
  // ---------------------------------------------------------------------------------------------

  void _onPointerDown(PointerDownEvent event) {
    _focus.requestFocus();
    _pointers[event.pointer] = event.localPosition;
    final mouse = event.kind == PointerDeviceKind.mouse;
    if (mouse && event.buttons & (kSecondaryMouseButton | kMiddleMouseButton) != 0) {
      _panPointer = event.pointer;
      return;
    }

    if (_pointers.length == 2) {
      // A second finger turns the gesture into moving and zooming; drop the stroke it started.
      if (_active != null) {
        setState(() {
          _active = null;
          _strokePointer = null;
        });
      }

      final points = _pointers.values.toList();
      _pinch = (
        focal: (points[0] + points[1]) / 2,
        distance: (points[0] - points[1]).distance,
        scale: _scale,
        offset: _offset,
      );
      return;
    }

    if (_pointers.length == 1) {
      setState(() {
        _strokePointer = event.pointer;
        _active = _Stroke(_tool, _brushSize, _toImage(event.localPosition));
      });
    }
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (!_pointers.containsKey(event.pointer)) {
      return;
    }

    _pointers[event.pointer] = event.localPosition;
    _hover = event.localPosition;
    if (event.pointer == _panPointer) {
      setState(() {
        _offset += event.delta;
        _userMovedView = true;
      });
      return;
    }

    final pinch = _pinch;
    if (pinch != null && _pointers.length >= 2) {
      final points = _pointers.values.take(2).toList();
      final focal = (points[0] + points[1]) / 2;
      final distance = (points[0] - points[1]).distance;
      final scale = (pinch.scale * (pinch.distance <= 0 ? 1 : distance / pinch.distance)).clamp(_minScale, 32.0);
      final anchor = (pinch.focal - pinch.offset) / pinch.scale;
      setState(() {
        _scale = scale;
        _offset = focal - anchor * scale;
        _userMovedView = true;
      });
      return;
    }

    final active = _active;
    if (active != null && event.pointer == _strokePointer) {
      final point = _toImage(event.localPosition);
      // Skip points closer than a pixel on screen.
      if ((point - active.points.last).distance * _scale >= 1) {
        setState(() => active.points.add(point));
      }
    }
  }

  void _onPointerEnd(PointerEvent event) {
    _pointers.remove(event.pointer);
    if (event.pointer == _panPointer) {
      _panPointer = null;
    }

    if (_pointers.length < 2) {
      _pinch = null;
    }

    final active = _active;
    if (active != null && event.pointer == _strokePointer) {
      setState(() {
        _active = null;
        _strokePointer = null;
        if (event is! PointerCancelEvent) {
          _push(_MaskState(_state.base, [..._state.strokes, active]));
        }
      });
      unawaited(_flattenIfNeeded());
    }
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is PointerScrollEvent) {
      GestureBinding.instance.pointerSignalResolver.register(event, (event) {
        final scroll = event as PointerScrollEvent;
        _zoomAt(scroll.localPosition, math.exp(-scroll.scrollDelta.dy / 400));
      });
    } else if (event is PointerScaleEvent) {
      _zoomAt(event.localPosition, event.scale);
    }
  }

  // ---------------------------------------------------------------------------------------------
  // Saving
  // ---------------------------------------------------------------------------------------------

  Future<void> _save() async {
    if (_saving) {
      return;
    }

    if (!_dirty) {
      Navigator.of(context).pop();
      return;
    }

    setState(() => _saving = true);
    try {
      final png = await _exportPng();
      if (mounted) {
        _dirty = false;
        Navigator.of(context).pop(MaskEditResult(png));
      }
    } catch (error) {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not save the mask: $error')));
      }
    }
  }

  Future<bool> _confirmDiscard() async {
    final discard = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Discard the mask changes?'),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Keep editing')),
          FilledButton(onPressed: () => Navigator.of(context).pop(true), child: const Text('Discard')),
        ],
      ),
    );
    return discard ?? false;
  }

  void _changeBrush(double factor) =>
      setState(() => _brushSize = (_brushSize * factor).clamp(_minBrush, _maxBrush).roundToDouble());

  double get _minBrush => 2;
  double get _maxBrush => math.max(64, math.max(_width, _height) / 3).roundToDouble();

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final control = Platform.isMacOS ? LogicalKeyboardKey.meta : LogicalKeyboardKey.control;
    return PopScope<MaskEditResult>(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) {
          return;
        }

        if (await _confirmDiscard() && context.mounted) {
          _dirty = false;
          Navigator.of(context).pop();
        }
      },
      child: CallbackShortcuts(
        bindings: {
          SingleActivator(
            LogicalKeyboardKey.keyZ,
            control: control == LogicalKeyboardKey.control,
            meta: control == LogicalKeyboardKey.meta,
          ): _undoStep,
          SingleActivator(
            LogicalKeyboardKey.keyZ,
            control: control == LogicalKeyboardKey.control,
            meta: control == LogicalKeyboardKey.meta,
            shift: true,
          ): _redoStep,
          SingleActivator(
            LogicalKeyboardKey.keyY,
            control: control == LogicalKeyboardKey.control,
            meta: control == LogicalKeyboardKey.meta,
          ): _redoStep,
          const SingleActivator(LogicalKeyboardKey.keyB): () => setState(() => _tool = MaskTool.brush),
          const SingleActivator(LogicalKeyboardKey.keyE): () => setState(() => _tool = MaskTool.eraser),
          const SingleActivator(LogicalKeyboardKey.bracketLeft): () => _changeBrush(1 / 1.2),
          const SingleActivator(LogicalKeyboardKey.bracketRight): () => _changeBrush(1.2),
        },
        child: Focus(
          focusNode: _focus,
          autofocus: true,
          child: Scaffold(
            appBar: AppBar(
              title: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Inpainting mask'),
                  if (widget.subtitle != null)
                    Text(widget.subtitle!, style: context.text.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
                ],
              ),
              actions: [
                IconButton(
                  tooltip: 'Undo',
                  onPressed: _undo.isNotEmpty ? _undoStep : null,
                  icon: const Icon(Icons.undo),
                ),
                IconButton(
                  tooltip: 'Redo',
                  onPressed: _redo.isNotEmpty ? _redoStep : null,
                  icon: const Icon(Icons.redo),
                ),
                PopupMenuButton<String>(
                  tooltip: 'More',
                  onSelected: (action) => switch (action) {
                    'invert' => unawaited(_invert()),
                    'fill' => unawaited(_fillAll()),
                    'clear' => _clear(),
                    _ => setState(() {
                      _userMovedView = false;
                      final viewport = _viewport;
                      if (viewport != null) {
                        _fit(viewport);
                      }
                    }),
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(
                      value: 'invert',
                      child: ListTile(leading: Icon(Icons.flip_outlined), title: Text('Invert mask')),
                    ),
                    PopupMenuItem(
                      value: 'fill',
                      child: ListTile(leading: Icon(Icons.format_color_fill), title: Text('Mask everything')),
                    ),
                    PopupMenuItem(
                      value: 'clear',
                      child: ListTile(leading: Icon(Icons.layers_clear_outlined), title: Text('Clear mask')),
                    ),
                    PopupMenuItem(
                      value: 'fit',
                      child: ListTile(leading: Icon(Icons.fit_screen_outlined), title: Text('Fit to screen')),
                    ),
                  ],
                ),
                Padding(
                  padding: const EdgeInsets.only(left: 4, right: 12),
                  child: FilledButton(
                    onPressed: !_saving ? _save : null,
                    child: _saving
                        ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Text('Save'),
                  ),
                ),
              ],
            ),
            body: Column(
              children: [
                Expanded(child: _buildCanvas(context)),
                _buildToolbar(context),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCanvas(BuildContext context) {
    final colors = context.colors;
    final source = _source;
    return LayoutBuilder(
      builder: (context, constraints) {
        final viewport = constraints.biggest;
        if (_viewport != viewport) {
          final first = _viewport == null;
          _viewport = viewport;
          if (first || !_userMovedView) {
            _fit(viewport);
          }
        }

        return ClipRect(
          child: MouseRegion(
            cursor: SystemMouseCursors.precise,
            onExit: (_) => setState(() => _hover = null),
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: _onPointerDown,
              onPointerMove: _onPointerMove,
              onPointerUp: _onPointerEnd,
              onPointerCancel: _onPointerEnd,
              onPointerHover: (event) => setState(() => _hover = event.localPosition),
              onPointerSignal: _onPointerSignal,
              onPointerPanZoomStart: (_) => _trackpad = (scale: _scale, offset: _offset),
              onPointerPanZoomUpdate: (event) {
                final start = _trackpad;
                if (start == null) {
                  return;
                }

                final scale = (start.scale * event.scale).clamp(_minScale, 32.0);
                final anchor = (event.localPosition - event.localPan - start.offset) / start.scale;
                setState(() {
                  _scale = scale;
                  _offset = event.localPosition - anchor * scale;
                  _userMovedView = true;
                });
              },
              onPointerPanZoomEnd: (_) => _trackpad = null,
              child: CustomPaint(
                key: MaskEditorPage.canvasKey,
                size: Size.infinite,
                painter: _MaskPainter(
                  source: source,
                  state: _state,
                  active: _active,
                  scale: _scale,
                  offset: _offset,
                  overlay: const Color(0x99FF2D55),
                  border: colors.outlineVariant,
                  paintMask: _paintMask,
                  cursor: _hover == null || _pointers.length > 1 ? null : (_hover!, _brushSize * _scale / 2),
                  cursorColor: colors.onSurface,
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildToolbar(BuildContext context) {
    final colors = context.colors;
    final compact = MediaQuery.sizeOf(context).width < 600;
    final tools = SegmentedButton<MaskTool>(
      showSelectedIcon: false,
      segments: [
        ButtonSegment(
          value: MaskTool.brush,
          icon: const Icon(Icons.brush_outlined),
          label: compact ? null : const Text('Brush'),
          tooltip: 'Brush (B)',
        ),
        ButtonSegment(
          value: MaskTool.eraser,
          icon: const Icon(Icons.auto_fix_normal_outlined),
          label: compact ? null : const Text('Eraser'),
          tooltip: 'Eraser (E)',
        ),
      ],
      selected: {_tool},
      onSelectionChanged: (selection) => setState(() => _tool = selection.first),
    );
    final size = Row(
      children: [
        Tooltip(
          message: 'Brush size ([ and ])',
          child: Icon(Icons.circle_outlined, color: colors.onSurfaceVariant),
        ),
        Expanded(
          child: Slider(
            value: _brushSize.clamp(_minBrush, _maxBrush),
            min: _minBrush,
            max: _maxBrush,
            label: '${_brushSize.round()} px',
            onChanged: (value) => setState(() => _brushSize = value.roundToDouble()),
          ),
        ),
        SizedBox(width: 56, child: Text('${_brushSize.round()} px', style: context.text.labelMedium)),
      ],
    );

    return Material(
      color: colors.surfaceContainer,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: compact
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        tools,
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            'Paint what to change · two fingers move',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: context.text.bodySmall?.copyWith(color: colors.onSurfaceVariant),
                          ),
                        ),
                      ],
                    ),
                    size,
                  ],
                )
              : Row(
                  children: [
                    tools,
                    const SizedBox(width: 16),
                    Expanded(child: size),
                    const SizedBox(width: 16),
                    Flexible(
                      child: Text(
                        'Paint what to change. Right-drag moves, scrolling zooms.',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: context.text.bodySmall?.copyWith(color: colors.onSurfaceVariant),
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}

class _MaskPainter extends CustomPainter {
  _MaskPainter({
    required this.source,
    required this.state,
    required this.active,
    required this.scale,
    required this.offset,
    required this.overlay,
    required this.border,
    required this.paintMask,
    required this.cursor,
    required this.cursorColor,
  });

  final ui.Image source;
  final _MaskState state;
  final _Stroke? active;
  final double scale;
  final Offset offset;
  final Color overlay;
  final Color border;
  final void Function(Canvas canvas, _MaskState state, {_Stroke? extra}) paintMask;
  final (Offset, double)? cursor;
  final Color cursorColor;

  // Active strokes grow in place, so every frame repaints.
  final int _frame = _frames++;
  static int _frames = 0;

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Rect.fromLTWH(0, 0, source.width.toDouble(), source.height.toDouble());
    canvas
      ..save()
      ..translate(offset.dx, offset.dy)
      ..scale(scale)
      ..drawImage(source, Offset.zero, Paint()..filterQuality = FilterQuality.medium)
      ..saveLayer(bounds, Paint()..colorFilter = ColorFilter.mode(overlay, BlendMode.srcIn));
    paintMask(canvas, state, extra: active);
    canvas
      ..restore()
      ..drawRect(
        bounds,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1 / scale
          ..color = border,
      )
      ..restore();

    final cursor = this.cursor;
    if (cursor != null) {
      final (position, radius) = cursor;
      canvas
        ..drawCircle(
          position,
          radius,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.5
            ..color = const Color(0x88000000),
        )
        ..drawCircle(
          position,
          radius,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.2
            ..color = cursorColor.withValues(alpha: 0.9),
        );
    }
  }

  @override
  bool shouldRepaint(_MaskPainter oldDelegate) => oldDelegate._frame != _frame;
}
