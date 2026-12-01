import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:welkui_flutter/welkui_flutter.dart';

import '../../app/app_theme.dart';
import '../../core/network/api_client.dart';
import '../../core/utils/math_parser.dart';
import '../../models/models.dart';
import '../../services/guoguanla_api.dart';
import '../../widgets/ggl_comic_panel.dart';
import '../../widgets/ggl_feedback.dart';
import '../../widgets/ggl_skin_widgets.dart';
import '../../widgets/math_text.dart';
import '../../widgets/question_figure_card.dart';
import '../../widgets/smart_board/board_models.dart';
import '../../widgets/smart_board/board_tool_widgets.dart';
import '../../widgets/smart_board/smart_board_canvas_surface.dart';
import '../../widgets/smart_board/smart_board_painter.dart';

class DrawAnswerResult {
  const DrawAnswerResult({
    required this.sessionNo,
    required this.itemIndex,
    required this.answerImageKey,
    required this.answerText,
    required this.feedback,
  });

  final String sessionNo;
  final int itemIndex;
  final String answerImageKey;
  final String answerText;
  final CheckItemResult feedback;
}

/// 闯关解答题横屏手写画板（复用新一代矢量平滑画板引擎：
/// 二次贝塞尔平滑笔迹、Undo/Redo、5色3粗细、荧光笔、笔画橡皮、几何辅助线与坐标系、4种纸张切换）。
class DrawAnswerPage extends StatefulWidget {
  const DrawAnswerPage({
    super.key,
    required this.sessionNo,
    required this.itemIndex,
    required this.stem,
    this.initialAnswerText = '',
    this.diagram,
    this.imageUrl,
  });

  final String sessionNo;
  final int itemIndex;
  final String stem;
  final String initialAnswerText;
  final BoardDiagramSpec? diagram;
  final String? imageUrl;

  @override
  State<DrawAnswerPage> createState() => _DrawAnswerPageState();
}

class _DrawAnswerPageState extends State<DrawAnswerPage> {
  static const List<Color> _penColors = <Color>[
    Color(0xFF111827),
    Color(0xFF2563EB),
    Color(0xFFDC2626),
    Color(0xFF059669),
    Color(0xFFD97706),
    Color(0xFF7C3AED),
  ];
  static const List<double> _strokeWidths = <double>[2.2, 3.4, 5.4];
  static const double _minZoom = 0.25;
  static const double _maxZoom = 3.0;
  static const int _maxHistory = 50;

  Color _activeColor = _penColors.first;
  int _widthIdx = 1;
  BoardToolMode _tool = BoardToolMode.pen;
  BoardShapeKind _lastShapeKind = BoardShapeKind.line;
  BoardPaperStyle _paperStyle = BoardPaperStyle.dots;
  bool _showColorPicker = false;
  bool _showShapePicker = false;
  bool _saving = false;
  String _extendHint = '';
  Timer? _extendTimer;

  final List<BoardStroke> _strokes = <BoardStroke>[];
  final List<BoardShape> _shapes = <BoardShape>[];
  final List<BoardUndoSnapshot> _undoStack = <BoardUndoSnapshot>[];
  final List<BoardUndoSnapshot> _redoStack = <BoardUndoSnapshot>[];
  BoardStroke? _activeStroke;
  BoardShape? _activeShape;
  bool _erasedDuringDrag = false;
  Offset? _eraserCursorWorld;

  double _panX = 0;
  double _panY = 0;
  double _zoom = 1.0;
  Size _canvasSize = Size.zero;

  @override
  void initState() {
    super.initState();
    if (!kIsWeb) {
      SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    }
  }

  @override
  void dispose() {
    _extendTimer?.cancel();
    if (!kIsWeb) {
      SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.portraitUp,
      ]);
    }
    super.dispose();
  }

  bool get _hasContent =>
      _strokes.any((s) => !s.isEraser && s.points.isNotEmpty) ||
      _shapes.isNotEmpty;

  bool get _isShapeTool =>
      _tool == BoardToolMode.line ||
      _tool == BoardToolMode.dashedLine ||
      _tool == BoardToolMode.arrow ||
      _tool == BoardToolMode.rect ||
      _tool == BoardToolMode.oval ||
      _tool == BoardToolMode.axes;

  BoardShapeKind _shapeKindForTool(BoardToolMode t) => switch (t) {
        BoardToolMode.line => BoardShapeKind.line,
        BoardToolMode.dashedLine => BoardShapeKind.dashedLine,
        BoardToolMode.arrow => BoardShapeKind.arrow,
        BoardToolMode.rect => BoardShapeKind.rect,
        BoardToolMode.oval => BoardShapeKind.oval,
        BoardToolMode.axes => BoardShapeKind.axes,
        _ => _lastShapeKind,
      };

  Offset _screenToWorld(Offset screen) =>
      Offset((screen.dx - _panX) / _zoom, (screen.dy - _panY) / _zoom);

  void _notifyExtend(String msg) {
    _extendTimer?.cancel();
    setState(() => _extendHint = msg);
    _extendTimer = Timer(const Duration(milliseconds: 1600), () {
      if (mounted) setState(() => _extendHint = '');
    });
  }

  void _pushUndoCheckpoint() {
    _undoStack.add(BoardUndoSnapshot.capture(_strokes, _shapes));
    if (_undoStack.length > _maxHistory) _undoStack.removeAt(0);
    _redoStack.clear();
  }

  void _handleUndo() {
    if (_undoStack.isEmpty || _saving) return;
    _redoStack.add(BoardUndoSnapshot.capture(_strokes, _shapes));
    final prev = _undoStack.removeLast();
    setState(() {
      _strokes
        ..clear()
        ..addAll(prev.strokes);
      _shapes
        ..clear()
        ..addAll(prev.shapes);
      _activeStroke = null;
      _activeShape = null;
    });
  }

  void _handleRedo() {
    if (_redoStack.isEmpty || _saving) return;
    _undoStack.add(BoardUndoSnapshot.capture(_strokes, _shapes));
    final next = _redoStack.removeLast();
    setState(() {
      _strokes
        ..clear()
        ..addAll(next.strokes);
      _shapes
        ..clear()
        ..addAll(next.shapes);
      _activeStroke = null;
      _activeShape = null;
    });
  }

  void _eraseAtWorld(Offset worldPt) {
    final threshold = 16.0 / math.max(0.35, _zoom);
    final strokeIdx = _strokes.lastIndexWhere((s) => s.hitTest(worldPt, threshold));
    if (strokeIdx >= 0) {
      if (!_erasedDuringDrag) {
        _pushUndoCheckpoint();
        _erasedDuringDrag = true;
      }
      setState(() => _strokes.removeAt(strokeIdx));
      return;
    }
    final shapeIdx = _shapes.lastIndexWhere((sh) => sh.hitTest(worldPt, threshold));
    if (shapeIdx >= 0) {
      if (!_erasedDuringDrag) {
        _pushUndoCheckpoint();
        _erasedDuringDrag = true;
      }
      setState(() => _shapes.removeAt(shapeIdx));
    }
  }

  void _closePopovers() {
    if (_showColorPicker || _showShapePicker) {
      setState(() {
        _showColorPicker = false;
        _showShapePicker = false;
      });
    }
  }

  void _handleViewportChanged(double nextPanX, double nextPanY, double nextZoom) {
    if (_saving) return;
    setState(() {
      _panX = nextPanX;
      _panY = nextPanY;
      _zoom = nextZoom;
    });
  }

  void _handleStrokeStart(
    List<Offset> worldPoints,
    List<double> pressures, {
    required bool simulatePressure,
    required bool isHighlighter,
  }) {
    if (_saving) return;
    setState(() {
      _activeStroke = BoardStroke(
        colorValue: _activeColor.toARGB32(),
        width: isHighlighter ? 15.0 : _strokeWidths[_widthIdx],
        points: worldPoints,
        pressures: pressures,
        simulatePressure: simulatePressure,
        isHighlighter: isHighlighter,
      );
    });
  }

  void _handleStrokeUpdate(Offset worldPt, double pressure) {
    final stroke = _activeStroke;
    if (_saving || stroke == null) return;
    final prev = stroke.points.last;
    final d = worldPt - prev;
    if ((d.dx * d.dx + d.dy * d.dy) * _zoom * _zoom < 1.8) return;
    setState(() {
      stroke.points.add(worldPt);
      stroke.pressures.add(pressure);
      stroke.invalidateCache();
    });
  }

  void _handleStrokeEnd() {
    final finished = _activeStroke;
    if (finished == null) return;
    _pushUndoCheckpoint();
    finished.invalidateCache();
    setState(() {
      if (finished.points.isNotEmpty) {
        _strokes.add(finished);
      }
      _activeStroke = null;
    });
  }

  void _handleStrokeCancel() {
    if (_activeStroke == null) return;
    setState(() => _activeStroke = null);
  }

  void _handleShapeStart(BoardShapeKind kind, Offset worldStart) {
    if (_saving) return;
    setState(() {
      _activeShape = BoardShape(
        kind: kind,
        start: worldStart,
        end: worldStart,
        colorValue: _activeColor.toARGB32(),
        width: math.max(2.2, _strokeWidths[_widthIdx] * 0.9),
      );
    });
  }

  void _handleShapeUpdate(Offset worldEnd) {
    final shape = _activeShape;
    if (_saving || shape == null) return;
    setState(() {
      _activeShape = BoardShape(
        kind: shape.kind,
        start: shape.start,
        end: worldEnd,
        colorValue: shape.colorValue,
        width: shape.width,
      );
    });
  }

  void _handleShapeEnd() {
    final finishedShape = _activeShape;
    if (finishedShape == null) return;
    if ((finishedShape.end - finishedShape.start).distance >= 6) {
      _pushUndoCheckpoint();
      setState(() {
        _shapes.add(finishedShape);
        _activeShape = null;
      });
    } else {
      setState(() => _activeShape = null);
    }
  }

  void _handleShapeCancel() {
    if (_activeShape == null) return;
    setState(() => _activeShape = null);
  }

  void _handleEraseStart(Offset worldPt) {
    if (_saving) return;
    _erasedDuringDrag = false;
    setState(() => _eraserCursorWorld = worldPt);
    _eraseAtWorld(worldPt);
  }

  void _handleEraseUpdate(Offset worldPt) {
    if (_saving) return;
    setState(() => _eraserCursorWorld = worldPt);
    _eraseAtWorld(worldPt);
  }

  void _handleEraseEnd() {
    if (_eraserCursorWorld == null) return;
    _erasedDuringDrag = false;
    setState(() => _eraserCursorWorld = null);
  }

  void _resetZoomTo100() {
    if (_canvasSize.isEmpty) return;
    if ((_zoom - 1.0).abs() < 0.01) {
      setState(() {
        _panX = 0;
        _panY = 0;
      });
      return;
    }
    final centerWorld = _screenToWorld(
      Offset(_canvasSize.width / 2, _canvasSize.height / 2),
    );
    setState(() {
      _zoom = 1.0;
      _panX = _canvasSize.width / 2 - centerWorld.dx;
      _panY = _canvasSize.height / 2 - centerWorld.dy;
    });
  }

  void _fitContentOrReset() {
    if (!_hasContent || _canvasSize.isEmpty) {
      setState(() {
        _zoom = 1.0;
        _panX = 0;
        _panY = 0;
      });
      return;
    }
    Rect? union;
    for (final s in _strokes) {
      if (s.isEraser) continue;
      final b = s.bounds;
      if (b != null) union = union == null ? b : union.expandToInclude(b);
    }
    for (final sh in _shapes) {
      union = union == null ? sh.bounds : union.expandToInclude(sh.bounds);
    }
    if (union == null) return;
    const pad = 40.0;
    final boxW = math.max(120.0, union.width + pad * 2);
    final boxH = math.max(100.0, union.height + pad * 2);
    final nextZoom = math
        .min(1.2, math.min(_canvasSize.width / boxW, _canvasSize.height / boxH))
        .clamp(_minZoom, _maxZoom);
    setState(() {
      _zoom = nextZoom;
      _panX = _canvasSize.width / 2 - union!.center.dx * _zoom;
      _panY = _canvasSize.height / 2 - union.center.dy * _zoom;
    });
  }

  Future<void> _handleSave() async {
    if (_saving) return;
    if (!_hasContent) {
      GglFeedback.warning(context, '请先在画板上书写解题过程');
      return;
    }

    setState(() => _saving = true);
    try {
      final pngBytes = await renderSmartBoardToPng(
        strokes: _strokes,
        shapes: _shapes,
        includeProblemCard: false,
        includeAiCards: false,
        maxDimension: 1800,
      );
      if (!mounted) return;
      final api = context.read<GuoguanlaApi>();
      final uploadRes = await api.uploadAnswerImageBytes(
        bytes: pngBytes,
        sessionNo: widget.sessionNo,
        itemIndex: widget.itemIndex,
      );
      final checkRes = await api.checkItem(
        sessionNo: widget.sessionNo,
        itemIndex: widget.itemIndex,
        answerText: widget.initialAnswerText,
        answerImageKey: uploadRes.objectKey,
      );
      if (!mounted) return;
      Navigator.of(context).pop(
        DrawAnswerResult(
          sessionNo: widget.sessionNo,
          itemIndex: widget.itemIndex,
          answerImageKey: uploadRes.objectKey,
          answerText: widget.initialAnswerText,
          feedback: checkRes,
        ),
      );
    } catch (e) {
      if (mounted) {
        GglFeedback.error(context, friendlyErrorMessage(e, 'AI 批改失败'));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _showStemDialog() {
    showGglBottomSheet<void>(
      context: context,
      title: '当前题目',
      closeLabel: '收起',
      builder: (_) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            MathText(widget.stem),
            if (widget.diagram != null ||
                (widget.imageUrl != null &&
                    widget.imageUrl!.trim().isNotEmpty)) ...[
              const SizedBox(height: 12),
              QuestionFigureCard(
                diagram: widget.diagram,
                imageUrl: widget.imageUrl,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _handleBack() async {
    if (!_hasContent) {
      Navigator.of(context).pop();
      return;
    }
    final ok = await GglFeedback.confirm(
      context,
      title: '放弃手写内容？',
      content: '当前笔迹尚未保存上传，确定返回吗？',
      yesText: '放弃并返回',
      noText: '继续书写',
    );
    if (ok && mounted) Navigator.of(context).pop();
  }

  void _cyclePaperStyle() {
    const order = BoardPaperStyle.values;
    final next = order[(order.indexOf(_paperStyle) + 1) % order.length];
    setState(() => _paperStyle = next);
    final label = switch (next) {
      BoardPaperStyle.dots => '点阵纸',
      BoardPaperStyle.grid => '方格纸',
      BoardPaperStyle.lined => '横线纸',
      BoardPaperStyle.plain => '纯白纸',
    };
    _notifyExtend('已切换：$label');
  }

  String _shapeLabel(BoardShapeKind kind) => switch (kind) {
        BoardShapeKind.line => '直线',
        BoardShapeKind.dashedLine => '辅助线',
        BoardShapeKind.arrow => '箭头',
        BoardShapeKind.rect => '矩形',
        BoardShapeKind.oval => '圆',
        BoardShapeKind.axes => '坐标系',
      };

  IconData _shapeIcon(BoardShapeKind kind) => switch (kind) {
        BoardShapeKind.line => Icons.horizontal_rule_rounded,
        BoardShapeKind.dashedLine => Icons.more_horiz_rounded,
        BoardShapeKind.arrow => Icons.north_east_rounded,
        BoardShapeKind.rect => Icons.crop_square_rounded,
        BoardShapeKind.oval => Icons.circle_outlined,
        BoardShapeKind.axes => Icons.grid_4x4_rounded,
      };

  BoardToolMode _toolForShape(BoardShapeKind kind) => switch (kind) {
        BoardShapeKind.line => BoardToolMode.line,
        BoardShapeKind.dashedLine => BoardToolMode.dashedLine,
        BoardShapeKind.arrow => BoardToolMode.arrow,
        BoardShapeKind.rect => BoardToolMode.rect,
        BoardShapeKind.oval => BoardToolMode.oval,
        BoardShapeKind.axes => BoardToolMode.axes,
      };

  @override
  Widget build(BuildContext context) {
    final colors = WelkTheme.of(context).resolveColors(context);
    final plainStem = MathParser.renderPlainText(widget.stem);
    final overlayStyle = colors.isDark
        ? SystemUiOverlayStyle.light.copyWith(statusBarColor: Colors.transparent)
        : SystemUiOverlayStyle.dark.copyWith(statusBarColor: Colors.transparent);

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlayStyle,
      child: Scaffold(
        backgroundColor: AppTheme.surfaceColor(context),
        body: Column(
          children: [
            Container(
              decoration: AppTheme.barDecoration(context, bottomBorder: true),
              child: SafeArea(
                top: true,
                bottom: false,
                left: true,
                right: true,
                child: SizedBox(
                  height: 48,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Row(
                      children: [
                        GglButton(
                          label: '返回',
                          compact: true,
                          size: WelkButtonSize.small,
                          variant: WelkButtonVariant.secondary,
                          onPressed: _saving ? null : _handleBack,
                        ),
                        const SizedBox(width: 8),
                        if (plainStem.isNotEmpty)
                          Expanded(
                            child: GestureDetector(
                              onTap: _showStemDialog,
                              child: Container(
                                height: 34,
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 10),
                                decoration: AppTheme.insetBoxDecoration(
                                  context,
                                  radius: 8,
                                ),
                                child: Row(
                                  children: [
                                    const GglStatusTag(
                                      label: '题干',
                                      variant: WelkBadgeVariant.info,
                                    ),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        plainStem,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: AppTheme.inkColor(context),
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          )
                        else
                          const Spacer(),
                        const SizedBox(width: 8),
                        GglButton(
                          label: _saving ? 'AI 批改中...' : '提交 AI 批改',
                          compact: true,
                          loading: _saving,
                          size: WelkButtonSize.small,
                          variant: WelkButtonVariant.success,
                          onPressed: _saving ? null : _handleSave,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),

            Expanded(
              child: ClipRect(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    _canvasSize = Size(
                      constraints.maxWidth,
                      constraints.maxHeight,
                    );
                    return Stack(
                      clipBehavior: Clip.hardEdge,
                      children: [
                        SmartBoardCanvasSurface(
                          panX: _panX,
                          panY: _panY,
                          zoom: _zoom,
                          minZoom: _minZoom,
                          maxZoom: _maxZoom,
                          tool: _tool,
                          activeColor: _activeColor,
                          strokeWidth: _strokeWidths[_widthIdx],
                          onCanvasPointerDown: _closePopovers,
                          onViewportChanged: _handleViewportChanged,
                          onStrokeStart: _handleStrokeStart,
                          onStrokeUpdate: _handleStrokeUpdate,
                          onStrokeEnd: _handleStrokeEnd,
                          onStrokeCancel: _handleStrokeCancel,
                          onShapeStart: _handleShapeStart,
                          onShapeUpdate: _handleShapeUpdate,
                          onShapeEnd: _handleShapeEnd,
                          onShapeCancel: _handleShapeCancel,
                          onEraseStart: _handleEraseStart,
                          onEraseUpdate: _handleEraseUpdate,
                          onEraseEnd: _handleEraseEnd,
                          child: CustomPaint(
                            size: Size.infinite,
                            painter: SmartBoardPainter(
                              strokes: _strokes,
                              shapes: _shapes,
                              activeStroke: _activeStroke,
                              activeShape: _activeShape,
                              panX: _panX,
                              panY: _panY,
                              zoom: _zoom,
                              paperStyle: _paperStyle,
                              eraserCursorWorld: _eraserCursorWorld,
                              eraserCursorRadius:
                                  16.0 / math.max(0.4, _zoom),
                            ),
                          ),
                        ),
                        if (!_hasContent &&
                            _activeStroke == null &&
                            _activeShape == null)
                          const IgnorePointer(
                            child: Center(
                              child: Text(
                                '单指/触控笔直接书写 · 双指自由平移缩放不留痕',
                                style: TextStyle(
                                  color: Color(0xFF94A3B8),
                                  fontSize: 13,
                                ),
                              ),
                            ),
                          ),

                        // 始终常驻右上角的撤销 / 重做图标按钮
                        Positioned(
                          top: 10,
                          right: 10,
                          child: BoardFloatingUndoButton(
                            canUndo: _undoStack.isNotEmpty && !_saving,
                            onUndo: _handleUndo,
                            canRedo: _redoStack.isNotEmpty && !_saving,
                            onRedo: _handleRedo,
                          ),
                        ),

                        // 悬浮色盘与笔触粗细选择面板
                        if (_showColorPicker)
                          Positioned(
                            left: 12,
                            bottom: 12,
                            child: BoardFloatingColorPopover(
                              colorsList: _penColors,
                              activeColor: _activeColor,
                              strokeWidths: _strokeWidths,
                              activeWidthIdx: _widthIdx,
                              onSelectColor: (c) {
                                setState(() {
                                  _activeColor = c;
                                  if (_tool == BoardToolMode.strokeEraser) {
                                    _tool = BoardToolMode.pen;
                                  }
                                  _showColorPicker = false;
                                });
                              },
                              onSelectWidthIdx: (idx) =>
                                  setState(() => _widthIdx = idx),
                            ),
                          ),

                        // 几何图形悬浮图标条
                        if (_showShapePicker)
                          Positioned(
                            left: 12,
                            bottom: 12,
                            child: GglComicPanel(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 6,
                              ),
                              shadowOffset: const Offset(2, 2),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  for (var i = 0;
                                      i < BoardShapeKind.values.length;
                                      i++) ...[
                                    if (i > 0) const SizedBox(width: 6),
                                    BoardIconButton(
                                      icon: _shapeIcon(BoardShapeKind.values[i]),
                                      tooltip:
                                          _shapeLabel(BoardShapeKind.values[i]),
                                      active: _isShapeTool &&
                                          _shapeKindForTool(_tool) ==
                                              BoardShapeKind.values[i],
                                      size: 32,
                                      onTap: () => setState(() {
                                        final kind = BoardShapeKind.values[i];
                                        _lastShapeKind = kind;
                                        _tool = _toolForShape(kind);
                                        _showShapePicker = false;
                                      }),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),

                        if (_extendHint.isNotEmpty)
                          Positioned(
                            bottom: 14,
                            right: 14,
                            child: GglStatusTag(
                              label: _extendHint,
                              variant: WelkBadgeVariant.info,
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ),
            ),

            // 全图标极简底栏：悬浮色盘 + 钢笔 + 橡皮 + 图形 + 纸张 + 清笔迹（无移动按钮）+ 缩放适配
            Container(
              decoration: AppTheme.barDecoration(context, topBorder: true),
              child: SafeArea(
                top: false,
                bottom: true,
                left: true,
                right: true,
                child: SizedBox(
                  height: 44,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Row(
                      children: [
                        BoardColorSwatchButton(
                          color: _activeColor,
                          open: _showColorPicker,
                          size: 32,
                          onTap: () => setState(() {
                            _showColorPicker = !_showColorPicker;
                            _showShapePicker = false;
                          }),
                        ),
                        const SizedBox(width: 8),
                        BoardIconButton(
                          icon: Icons.edit_rounded,
                          tooltip: '钢笔',
                          active: _tool == BoardToolMode.pen,
                          size: 32,
                          onTap: () => setState(() {
                            _tool = BoardToolMode.pen;
                            _showColorPicker = false;
                            _showShapePicker = false;
                          }),
                        ),
                        const SizedBox(width: 8),
                        BoardIconButton(
                          icon: Icons.auto_fix_normal_rounded,
                          tooltip: '橡皮',
                          active: _tool == BoardToolMode.strokeEraser,
                          size: 32,
                          onTap: () => setState(() {
                            _tool = _tool == BoardToolMode.strokeEraser
                                ? BoardToolMode.pen
                                : BoardToolMode.strokeEraser;
                            _showColorPicker = false;
                            _showShapePicker = false;
                          }),
                        ),
                        const SizedBox(width: 8),
                        BoardIconButton(
                          icon: _isShapeTool
                              ? _shapeIcon(_shapeKindForTool(_tool))
                              : Icons.category_outlined,
                          tooltip: _isShapeTool
                              ? '图形：${_shapeLabel(_shapeKindForTool(_tool))}'
                              : '几何图形',
                          active: _isShapeTool || _showShapePicker,
                          size: 32,
                          onTap: () => setState(() {
                            _showShapePicker = !_showShapePicker;
                            _showColorPicker = false;
                          }),
                        ),
                        const SizedBox(width: 8),
                        BoardIconButton(
                          icon: Icons.grid_on_rounded,
                          tooltip: '切换纸张底纹',
                          size: 32,
                          onTap: _cyclePaperStyle,
                        ),
                        const SizedBox(width: 8),
                        BoardIconButton(
                          icon: Icons.delete_sweep_outlined,
                          tooltip: '清笔迹',
                          danger: true,
                          size: 32,
                          onTap: (!_hasContent || _saving)
                              ? null
                              : () {
                                  _pushUndoCheckpoint();
                                  setState(() {
                                    _strokes.clear();
                                    _shapes.clear();
                                    _activeStroke = null;
                                    _activeShape = null;
                                  });
                                },
                        ),
                        const Spacer(),
                        GestureDetector(
                          onTap: _resetZoomTo100,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            child: Text(
                              '${(_zoom * 100).round()}%',
                              style: TextStyle(
                                color: colors.ink,
                                fontSize: 12,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ),
                        BoardIconButton(
                          icon: Icons.fit_screen_rounded,
                          tooltip: '适配全部笔迹',
                          size: 30,
                          iconSize: 16,
                          onTap: _fitContentOrReset,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
