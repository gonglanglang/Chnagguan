import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import 'board_models.dart';

/// 专业级无限画布多指交互层（基于原始 `Listener` 指针状态机，彻底替代 `GestureDetector.onScaleStart`）：
/// 1. **双指平移缩放零点痕**：触控落笔引入极短缓冲窗口（52ms / 7px），双指落地瞬间直接丢弃未确认缓冲点
///    并无缝切入双指漫游缩放；抬指期强制锁定直至所有手指离开屏幕，彻底杜绝“一移动就画点、抬手多一点”；
/// 2. **触控笔零延迟 + 真实压感**：`PointerDeviceKind.stylus` 0ms 直绘并透传硬件压力值给 `perfect_freehand`；
///    支持笔尾橡皮 (`invertedStylus`) 自动擦除；
/// 3. **桌面/Web 友好**：支持中键/右键拖动画布、滚轮围绕光标缩放、触控板原生双指平移缩放；
/// 4. **无边缘突变跳移**：纯真无限 2D 平面，绝不在写到边缘时强行把画布瞬移跳走导致笔画位移。
class SmartBoardCanvasSurface extends StatefulWidget {
  const SmartBoardCanvasSurface({
    super.key,
    required this.panX,
    required this.panY,
    required this.zoom,
    required this.minZoom,
    required this.maxZoom,
    required this.tool,
    required this.activeColor,
    required this.strokeWidth,
    required this.onViewportChanged,
    required this.onStrokeStart,
    required this.onStrokeUpdate,
    required this.onStrokeEnd,
    required this.onStrokeCancel,
    required this.onShapeStart,
    required this.onShapeUpdate,
    required this.onShapeEnd,
    required this.onShapeCancel,
    required this.onEraseStart,
    required this.onEraseUpdate,
    required this.onEraseEnd,
    required this.child,
    this.onCanvasPointerDown,
  });

  final double panX;
  final double panY;
  final double zoom;
  final double minZoom;
  final double maxZoom;
  final BoardToolMode tool;
  final Color activeColor;
  final double strokeWidth;

  final void Function(double panX, double panY, double zoom) onViewportChanged;
  final void Function(
    List<Offset> worldPoints,
    List<double> pressures, {
    required bool simulatePressure,
    required bool isHighlighter,
  }) onStrokeStart;
  final void Function(Offset worldPoint, double pressure) onStrokeUpdate;
  final VoidCallback onStrokeEnd;
  final VoidCallback onStrokeCancel;

  final void Function(BoardShapeKind kind, Offset worldStart) onShapeStart;
  final void Function(Offset worldEnd) onShapeUpdate;
  final VoidCallback onShapeEnd;
  final VoidCallback onShapeCancel;

  final void Function(Offset worldPoint) onEraseStart;
  final void Function(Offset worldPoint) onEraseUpdate;
  final VoidCallback onEraseEnd;

  final VoidCallback? onCanvasPointerDown;
  final Widget child;

  @override
  State<SmartBoardCanvasSurface> createState() =>
      _SmartBoardCanvasSurfaceState();
}

enum _ActiveOp { none, stroke, shape, eraser }

class _SmartBoardCanvasSurfaceState extends State<SmartBoardCanvasSurface> {
  static const Duration _touchGraceDuration = Duration(milliseconds: 52);
  static const double _touchCommitDistancePx = 7.0;
  static const Duration _retroCancelWindow = Duration(milliseconds: 145);
  static const double _retroCancelMaxScreenDist = 24.0;

  final Map<int, Offset> _pointers = <int, Offset>{};

  // 双指平移缩放 / 鼠标中右键平移状态（采用锚点累计变换，杜绝双指异步事件导致缩放抖动与漂移）
  bool _isNavigating = false;
  bool _suppressDrawUntilAllUp = false;
  int? _mousePanPointerId;
  Offset _navPrevFocal = Offset.zero;
  Offset _navStartAnchorWorld = Offset.zero;
  double _navStartSpan = 0.0;
  double _navStartZoom = 1.0;
  bool _navZoomUnlocked = false;

  // 触控板双指手势状态
  Offset _trackpadAnchorWorld = Offset.zero;
  double _trackpadStartZoom = 1.0;

  // 当前正在进行的绘制状态
  int? _drawingPointerId;
  _ActiveOp _activeOp = _ActiveOp.none;
  DateTime? _drawStartedAt;
  Offset _drawScreenOrigin = Offset.zero;
  double _drawMaxScreenDist = 0.0;

  // 触控单指落笔缓冲（防双指移动首帧落点）
  int? _pendingPointerId;
  Offset _pendingScreenOrigin = Offset.zero;
  DateTime? _pendingDownAt;
  final List<Offset> _pendingWorldPoints = <Offset>[];
  final List<double> _pendingPressures = <double>[];
  bool _pendingSimulatePressure = true;
  bool _pendingIsHighlighter = false;
  bool _pendingForceEraser = false;
  Timer? _touchGraceTimer;

  @override
  void dispose() {
    _touchGraceTimer?.cancel();
    super.dispose();
  }

  Offset _screenToWorld(Offset screen) => Offset(
        (screen.dx - widget.panX) / widget.zoom,
        (screen.dy - widget.panY) / widget.zoom,
      );

  bool get _isShapeTool =>
      widget.tool == BoardToolMode.line ||
      widget.tool == BoardToolMode.dashedLine ||
      widget.tool == BoardToolMode.arrow ||
      widget.tool == BoardToolMode.rect ||
      widget.tool == BoardToolMode.oval ||
      widget.tool == BoardToolMode.axes;

  BoardShapeKind _shapeKindForTool(BoardToolMode t) => switch (t) {
        BoardToolMode.line => BoardShapeKind.line,
        BoardToolMode.dashedLine => BoardShapeKind.dashedLine,
        BoardToolMode.arrow => BoardShapeKind.arrow,
        BoardToolMode.rect => BoardShapeKind.rect,
        BoardToolMode.oval => BoardShapeKind.oval,
        BoardToolMode.axes => BoardShapeKind.axes,
        _ => BoardShapeKind.line,
      };

  double _extractPressure(PointerEvent event) {
    final span = event.pressureMax - event.pressureMin;
    if (span <= 0.0001 || event.pressure <= 0) return 0.5;
    return ((event.pressure - event.pressureMin) / span).clamp(0.1, 1.0);
  }

  bool _isStylus(PointerDeviceKind kind) =>
      kind == PointerDeviceKind.stylus ||
      kind == PointerDeviceKind.invertedStylus;

  void _clearPending() {
    _touchGraceTimer?.cancel();
    _touchGraceTimer = null;
    _pendingPointerId = null;
    _pendingDownAt = null;
    _pendingWorldPoints.clear();
    _pendingPressures.clear();
    _pendingForceEraser = false;
  }

  void _cancelActiveDrawing({bool force = false}) {
    if (_activeOp == _ActiveOp.none) return;
    final op = _activeOp;
    _activeOp = _ActiveOp.none;
    _drawingPointerId = null;
    _drawStartedAt = null;
    _drawMaxScreenDist = 0.0;

    switch (op) {
      case _ActiveOp.stroke:
        widget.onStrokeCancel();
      case _ActiveOp.shape:
        widget.onShapeCancel();
      case _ActiveOp.eraser:
        widget.onEraseEnd();
      case _ActiveOp.none:
        break;
    }
    if (force) {
      _clearPending();
    }
  }

  void _enterTwoFingerNav() {
    // 1. 丢弃所有未确认的缓冲触控点（0 像素落墨）
    _clearPending();

    // 2. 若第一根手指刚刚触发极短笔迹（<145ms 且位移 <24px），回溯撤掉该误触痕迹
    if (_activeOp != _ActiveOp.none) {
      final elapsed = _drawStartedAt == null
          ? Duration.zero
          : DateTime.now().difference(_drawStartedAt!);
      if (_activeOp == _ActiveOp.eraser ||
          elapsed <= _retroCancelWindow &&
              _drawMaxScreenDist <= _retroCancelMaxScreenDist) {
        _cancelActiveDrawing();
      } else {
        // 已是较长的明确书写笔画，先正常落定再切入双指漫游
        _finishActiveDrawing();
      }
    }

    _isNavigating = true;
    _suppressDrawUntilAllUp = true;
    _mousePanPointerId = null;
    _syncTwoFingerAnchor();
  }

  void _syncTwoFingerAnchor() {
    if (_pointers.length < 2) return;
    final it = _pointers.values.iterator;
    it.moveNext();
    final p1 = it.current;
    it.moveNext();
    final p2 = it.current;
    final focal = Offset((p1.dx + p2.dx) * 0.5, (p1.dy + p2.dy) * 0.5);
    _navPrevFocal = focal;
    _navStartSpan = (p1 - p2).distance;
    _navStartZoom = widget.zoom;
    _navStartAnchorWorld = _screenToWorld(focal);
    _navZoomUnlocked = false;
  }

  void _beginOpImmediately({
    required int pointerId,
    required Offset screenPos,
    required List<Offset> worldPoints,
    required List<double> pressures,
    required bool simulatePressure,
    required bool isHighlighter,
    required bool forceEraser,
  }) {
    _drawingPointerId = pointerId;
    _drawStartedAt = DateTime.now();
    _drawScreenOrigin = screenPos;
    _drawMaxScreenDist = 0.0;

    if (forceEraser || widget.tool == BoardToolMode.strokeEraser) {
      _activeOp = _ActiveOp.eraser;
      widget.onEraseStart(worldPoints.first);
      for (var i = 1; i < worldPoints.length; i++) {
        widget.onEraseUpdate(worldPoints[i]);
      }
      return;
    }

    if (_isShapeTool) {
      _activeOp = _ActiveOp.shape;
      widget.onShapeStart(_shapeKindForTool(widget.tool), worldPoints.first);
      if (worldPoints.length > 1) {
        widget.onShapeUpdate(worldPoints.last);
      }
      return;
    }

    _activeOp = _ActiveOp.stroke;
    widget.onStrokeStart(
      List<Offset>.from(worldPoints),
      List<double>.from(pressures),
      simulatePressure: simulatePressure,
      isHighlighter: isHighlighter,
    );
  }

  void _promotePendingToActive() {
    final pid = _pendingPointerId;
    if (pid == null || _pendingWorldPoints.isEmpty || _isNavigating) {
      _clearPending();
      return;
    }
    final worldPts = List<Offset>.from(_pendingWorldPoints);
    final prs = List<double>.from(_pendingPressures);
    final origin = _pendingScreenOrigin;
    final simPressure = _pendingSimulatePressure;
    final isHi = _pendingIsHighlighter;
    final forceEraser = _pendingForceEraser;
    _clearPending();

    _beginOpImmediately(
      pointerId: pid,
      screenPos: origin,
      worldPoints: worldPts,
      pressures: prs,
      simulatePressure: simPressure,
      isHighlighter: isHi,
      forceEraser: forceEraser,
    );
  }

  void _finishActiveDrawing() {
    if (_activeOp == _ActiveOp.none) return;
    final op = _activeOp;
    _activeOp = _ActiveOp.none;
    _drawingPointerId = null;
    _drawStartedAt = null;
    _drawMaxScreenDist = 0.0;

    switch (op) {
      case _ActiveOp.stroke:
        widget.onStrokeEnd();
      case _ActiveOp.shape:
        widget.onShapeEnd();
      case _ActiveOp.eraser:
        widget.onEraseEnd();
      case _ActiveOp.none:
        break;
    }
  }

  void _onPointerDown(PointerDownEvent event) {
    widget.onCanvasPointerDown?.call();
    _pointers[event.pointer] = event.localPosition;

    // 桌面端：鼠标右键或中键按下 -> 直接平移画布，不产生任何笔迹
    if (event.kind == PointerDeviceKind.mouse &&
        (event.buttons == kSecondaryMouseButton ||
            event.buttons == kMiddleMouseButton)) {
      _clearPending();
      _cancelActiveDrawing();
      _isNavigating = true;
      _suppressDrawUntilAllUp = true;
      _mousePanPointerId = event.pointer;
      _navPrevFocal = event.localPosition;
      return;
    }

    // 任意时刻落入第 2 根手指 -> 零误触切入双指平移/缩放
    if (_pointers.length >= 2) {
      _enterTwoFingerNav();
      return;
    }

    // 刚刚结束双指漫游、手指尚未全部离开前，禁止误触起笔
    if (_suppressDrawUntilAllUp) return;

    final worldPt = _screenToWorld(event.localPosition);
    final stylus = _isStylus(event.kind);
    final invertedEraser = event.kind == PointerDeviceKind.invertedStylus;
    final pressure = stylus ? _extractPressure(event) : 0.5;
    final simulatePressure = !stylus;
    final isHighlighter = widget.tool == BoardToolMode.highlighter;

    // 触控笔 / 鼠标：0ms 零延迟直绘（支持真实压感）
    if (stylus || event.kind == PointerDeviceKind.mouse) {
      _beginOpImmediately(
        pointerId: event.pointer,
        screenPos: event.localPosition,
        worldPoints: <Offset>[worldPt],
        pressures: <double>[pressure],
        simulatePressure: simulatePressure,
        isHighlighter: isHighlighter,
        forceEraser: invertedEraser,
      );
      return;
    }

    // 触摸屏单指：进入 52ms / 7px 零误触缓冲期
    _clearPending();
    _pendingPointerId = event.pointer;
    _pendingScreenOrigin = event.localPosition;
    _pendingDownAt = DateTime.now();
    _pendingWorldPoints.add(worldPt);
    _pendingPressures.add(pressure);
    _pendingSimulatePressure = true;
    _pendingIsHighlighter = isHighlighter;
    _pendingForceEraser = false;

    _touchGraceTimer = Timer(_touchGraceDuration, () {
      if (!mounted) return;
      if (_pendingPointerId == event.pointer &&
          _pointers.length == 1 &&
          !_isNavigating &&
          !_suppressDrawUntilAllUp) {
        _promotePendingToActive();
      }
    });
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (!_pointers.containsKey(event.pointer)) return;
    _pointers[event.pointer] = event.localPosition;

    // 1. 鼠标中/右键平移
    if (_isNavigating && _mousePanPointerId == event.pointer) {
      final delta = event.localPosition - _navPrevFocal;
      _navPrevFocal = event.localPosition;
      widget.onViewportChanged(
        widget.panX + delta.dx,
        widget.panY + delta.dy,
        widget.zoom,
      );
      return;
    }

    // 2. 双指自由平移 + 围绕双指中点无漂移平滑缩放
    if (_isNavigating) {
      if (_pointers.length >= 2) {
        final it = _pointers.values.iterator;
        it.moveNext();
        final p1 = it.current;
        it.moveNext();
        final p2 = it.current;
        final focal = Offset((p1.dx + p2.dx) * 0.5, (p1.dy + p2.dy) * 0.5);
        final span = (p1 - p2).distance;

        var nextZoom = _navStartZoom;
        if (_navStartSpan > 16.0 && span > 16.0) {
          final rawScale = span / _navStartSpan;
          if (!_navZoomUnlocked && (rawScale - 1.0).abs() > 0.04) {
            _navZoomUnlocked = true;
          }
          if (_navZoomUnlocked) {
            nextZoom = (_navStartZoom * rawScale)
                .clamp(widget.minZoom, widget.maxZoom);
          }
        }

        final nextPanX = focal.dx - _navStartAnchorWorld.dx * nextZoom;
        final nextPanY = focal.dy - _navStartAnchorWorld.dy * nextZoom;

        _navPrevFocal = focal;
        widget.onViewportChanged(nextPanX, nextPanY, nextZoom);
      }
      return;
    }

    // 3. 缓冲期内的单指触控：记录完整点列，位移达到 7px 立即无延迟转正绘制
    if (_pendingPointerId == event.pointer) {
      final worldPt = _screenToWorld(event.localPosition);
      final prev = _pendingWorldPoints.last;
      final d = worldPt - prev;
      if ((d.dx * d.dx + d.dy * d.dy) * widget.zoom * widget.zoom >= 1.5) {
        _pendingWorldPoints.add(worldPt);
        _pendingPressures.add(0.5);
      }
      final screenTravel = (event.localPosition - _pendingScreenOrigin).distance;
      if (screenTravel >= _touchCommitDistancePx) {
        _promotePendingToActive();
      }
      return;
    }

    // 4. 已激活绘制/擦除/画几何图形
    if (_drawingPointerId != event.pointer || _activeOp == _ActiveOp.none) {
      return;
    }
    final distFromOrigin = (event.localPosition - _drawScreenOrigin).distance;
    if (distFromOrigin > _drawMaxScreenDist) {
      _drawMaxScreenDist = distFromOrigin;
    }

    final worldPt = _screenToWorld(event.localPosition);
    switch (_activeOp) {
      case _ActiveOp.eraser:
        widget.onEraseUpdate(worldPt);
      case _ActiveOp.shape:
        widget.onShapeUpdate(worldPt);
      case _ActiveOp.stroke:
        final pressure =
            _isStylus(event.kind) ? _extractPressure(event) : 0.5;
        widget.onStrokeUpdate(worldPt, pressure);
      case _ActiveOp.none:
        break;
    }
  }

  void _onPointerUpOrCancel(PointerEvent event, {required bool isCancel}) {
    _pointers.remove(event.pointer);

    // 鼠标中/右键平移结束
    if (_mousePanPointerId == event.pointer) {
      _mousePanPointerId = null;
      _isNavigating = false;
      if (_pointers.isEmpty) _suppressDrawUntilAllUp = false;
      return;
    }

    // 双指漫游中松开部分或全部手指：重锚防止跳动，待全部手指离开才解锁起笔
    if (_isNavigating) {
      if (_pointers.length >= 2) {
        _syncTwoFingerAnchor();
      } else if (_pointers.isEmpty) {
        _isNavigating = false;
        _suppressDrawUntilAllUp = false;
      }
      return;
    }

    // 缓冲期内松手（单指快速轻点，如小数点/乘号点）
    if (_pendingPointerId == event.pointer) {
      if (!isCancel && !_suppressDrawUntilAllUp && _pendingWorldPoints.isNotEmpty) {
        final held = _pendingDownAt == null
            ? Duration.zero
            : DateTime.now().difference(_pendingDownAt!);
        // 正常轻点落笔（非取消事件）时完整提交
        if (held.inMilliseconds >= 0) {
          _promotePendingToActive();
          _finishActiveDrawing();
        }
      } else {
        _clearPending();
      }
      if (_pointers.isEmpty) _suppressDrawUntilAllUp = false;
      return;
    }

    // 正常绘制/擦除结束
    if (_drawingPointerId == event.pointer) {
      if (isCancel) {
        _cancelActiveDrawing();
      } else {
        _finishActiveDrawing();
      }
    }

    if (_pointers.isEmpty) {
      _suppressDrawUntilAllUp = false;
    }
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is PointerScrollEvent) {
      final factor = event.scrollDelta.dy > 0 ? 0.90 : 1.11;
      final nextZoom =
          (widget.zoom * factor).clamp(widget.minZoom, widget.maxZoom);
      final anchorWorld = _screenToWorld(event.localPosition);
      final nextPanX = event.localPosition.dx - anchorWorld.dx * nextZoom;
      final nextPanY = event.localPosition.dy - anchorWorld.dy * nextZoom;
      widget.onViewportChanged(nextPanX, nextPanY, nextZoom);
    }
  }

  void _onPointerPanZoomStart(PointerPanZoomStartEvent event) {
    _clearPending();
    _cancelActiveDrawing();
    _trackpadAnchorWorld = _screenToWorld(event.localPosition);
    _trackpadStartZoom = widget.zoom;
  }

  void _onPointerPanZoomUpdate(PointerPanZoomUpdateEvent event) {
    final nextZoom = (_trackpadStartZoom * event.scale)
        .clamp(widget.minZoom, widget.maxZoom);
    final anchorScreen = event.localPosition + event.pan;
    final nextPanX = anchorScreen.dx - _trackpadAnchorWorld.dx * nextZoom;
    final nextPanY = anchorScreen.dy - _trackpadAnchorWorld.dy * nextZoom;
    widget.onViewportChanged(nextPanX, nextPanY, nextZoom);
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: _onPointerDown,
      onPointerMove: _onPointerMove,
      onPointerUp: (e) => _onPointerUpOrCancel(e, isCancel: false),
      onPointerCancel: (e) => _onPointerUpOrCancel(e, isCancel: true),
      onPointerSignal: _onPointerSignal,
      onPointerPanZoomStart: _onPointerPanZoomStart,
      onPointerPanZoomUpdate: _onPointerPanZoomUpdate,
      child: widget.child,
    );
  }
}
