import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import 'inspector_http_client.dart';

/// Playwright-style Visual Code Inspector Overlay (Debug Mode Only).
///
/// Wrap your app inside `MaterialApp.builder`:
/// ```dart
/// MaterialApp(
///   builder: (context, child) => VisualCodeInspector(
///     child: child ?? const SizedBox.shrink(),
///   ),
/// )
/// ```
///
/// In Release / Profile builds (`!kDebugMode`), this widget compiles down
/// to returning [child] directly with zero runtime overhead.
class VisualCodeInspector extends StatelessWidget {
  const VisualCodeInspector({
    super.key,
    required this.child,
    this.serverUrl = 'http://127.0.0.1:3030',
  });

  final Widget child;
  final String serverUrl;

  @override
  Widget build(BuildContext context) {
    if (!kDebugMode) {
      return child;
    }
    return _DebugVisualCodeInspector(
      serverUrl: serverUrl,
      child: child,
    );
  }
}

class _InspectedTarget {
  const _InspectedTarget({
    required this.widgetName,
    required this.filePath,
    required this.relativePath,
    required this.line,
    required this.column,
    required this.bounds,
    this.ancestors = const <_InspectedTarget>[],
  });

  final String widgetName;
  final String filePath;
  final String relativePath;
  final int line;
  final int? column;
  final Rect bounds;
  final List<_InspectedTarget> ancestors;

  String get locatorLabel => '$widgetName · $relativePath:$line';
}

enum _BannerTone { info, success, warning, error }

class _StatusBanner {
  const _StatusBanner(this.message, this.tone);

  final String message;
  final _BannerTone tone;
}

class _DebugVisualCodeInspector extends StatefulWidget {
  const _DebugVisualCodeInspector({
    required this.child,
    required this.serverUrl,
  });

  final Widget child;
  final String serverUrl;

  @override
  State<_DebugVisualCodeInspector> createState() =>
      _DebugVisualCodeInspectorState();
}

class _DebugVisualCodeInspectorState extends State<_DebugVisualCodeInspector> {
  final GlobalKey _appContentKey = GlobalKey(debugLabel: 'inspector_app_root');
  final TextEditingController _codeController = TextEditingController();
  final TextEditingController _aiPromptController = TextEditingController();
  final ScrollController _codeScrollController = ScrollController();
  late final _MacOSDeleteBounceGuard _codeDeleteGuard = _MacOSDeleteBounceGuard();
  late final _MacOSDeleteBounceGuard _aiDeleteGuard = _MacOSDeleteBounceGuard();
  late final FocusNode _codeFocusNode = FocusNode(
    debugLabel: 'inspector_code_editor',
    onKeyEvent: (_, KeyEvent event) {
      _codeDeleteGuard.onKeyEvent(event);
      return KeyEventResult.ignored;
    },
  );
  late final FocusNode _aiFocusNode = FocusNode(
    debugLabel: 'inspector_ai_prompt',
    onKeyEvent: (_, KeyEvent event) {
      _aiDeleteGuard.onKeyEvent(event);
      return KeyEventResult.ignored;
    },
  );

  bool _inspectMode = false;
  bool _panelOpen = false;
  bool _detachedMode = false;
  bool _isLoadingSnippet = false;
  bool _isSaving = false;
  bool _isAiEditing = false;
  bool _isUndoing = false;
  bool _isReloading = false;

  bool _canUndo = false;
  bool _autoReloadEnabled = false;
  bool _canReload = false;
  bool _serverReachable = false;

  _InspectedTarget? _hoveredTarget;
  _InspectedTarget? _selectedTarget;

  String? _activeFilePath;
  String? _activeRelativePath;
  int? _startLine;
  int? _endLine;
  int _extractRequestSeq = 0;

  _StatusBanner? _banner;
  Timer? _bannerTimer;
  String? _detachedToast;
  Timer? _detachedToastTimer;

  // Floating toggle button offset from bottom-right corner
  Offset _fabBottomRightOffset = const Offset(16, 16);

  // Resizable editor panel width state
  static const double _minPanelWidth = 320.0;
  static const double _defaultPanelWidth = 470.0;
  double? _customPanelWidth;
  bool _isResizingPanel = false;
  bool _isHoveringResizeHandle = false;

  bool get _isBusy =>
      _isLoadingSnippet || _isSaving || _isAiEditing || _isUndoing;

  @override
  void initState() {
    super.initState();
    _checkBridgeHealth();
  }

  @override
  void dispose() {
    _bannerTimer?.cancel();
    _detachedToastTimer?.cancel();
    _codeFocusNode.dispose();
    _aiFocusNode.dispose();
    _codeController.dispose();
    _aiPromptController.dispose();
    _codeScrollController.dispose();
    super.dispose();
  }

  void _setCodeTextProgrammatically(String text) {
    _codeDeleteGuard.reset();
    _codeController.value = TextEditingValue(
      text: text,
      selection: const TextSelection.collapsed(offset: 0),
      composing: TextRange.empty,
    );
  }

  void _showBanner(
    String message, {
    _BannerTone tone = _BannerTone.info,
    Duration duration = const Duration(seconds: 4),
  }) {
    _bannerTimer?.cancel();
    if (!mounted) return;
    setState(() {
      _banner = _StatusBanner(message, tone);
    });
    _bannerTimer = Timer(duration, () {
      if (mounted) {
        setState(() => _banner = null);
      }
    });
  }

  void _showDetachedToast(
    String message, {
    Duration duration = const Duration(milliseconds: 2200),
  }) {
    _detachedToastTimer?.cancel();
    if (!mounted) return;
    setState(() => _detachedToast = message);
    _detachedToastTimer = Timer(duration, () {
      if (mounted) {
        setState(() => _detachedToast = null);
      }
    });
  }

  Future<void> _openDetachedWindow({bool force = false}) async {
    try {
      final res = await _requestJson('POST', '/open-ui', <String, dynamic>{
        'force': force,
      });
      if (!mounted) return;
      setState(() {
        _serverReachable = true;
        _detachedMode = true;
        _panelOpen = false;
      });
      final url = res['ui_url']?.toString() ?? res['url']?.toString() ?? '${widget.serverUrl}/ui';
      _showDetachedToast('별도 창 연동됨 · $url', duration: const Duration(seconds: 3));
    } catch (e) {
      if (!mounted) return;
      _showDetachedToast('별도 창 열기 실패: $e', duration: const Duration(seconds: 4));
      _showBanner('별도 창 열기 실패: $e', tone: _BannerTone.error, duration: const Duration(seconds: 5));
    }
  }

  // ---------------------------------------------------------------------------
  // HTTP Bridge Client (dart:io HttpClient on native, fetch API on web)
  // ---------------------------------------------------------------------------
  Future<Map<String, dynamic>> _requestJson(
    String method,
    String path, [
    Map<String, dynamic>? body,
  ]) {
    return requestInspectorJson(widget.serverUrl, method, path, body);
  }

  Future<void> _checkBridgeHealth() async {
    try {
      final res = await _requestJson('GET', '/health');
      if (!mounted) return;
      setState(() {
        _serverReachable = res['ok'] == true;
        _canUndo = res['can_undo'] == true;
        _autoReloadEnabled = res['auto_reload'] == true;
        _canReload = res['can_reload'] == true;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _serverReachable = false;
        _canReload = false;
      });
    }
  }

  Future<void> _toggleAutoReload() async {
    if (!_serverReachable) {
      _showBanner('브릿지 서버에 연결되어 있지 않습니다.', tone: _BannerTone.warning);
      return;
    }
    final nextValue = !_autoReloadEnabled;
    try {
      final res = await _requestJson('POST', '/settings', <String, dynamic>{
        'auto_reload': nextValue,
      });
      if (!mounted) return;
      setState(() {
        _autoReloadEnabled = res['auto_reload'] == true;
        _canReload = res['can_reload'] == true;
      });
      _showBanner(
        _autoReloadEnabled
            ? '자동 반영(Auto Reload)이 켜졌습니다.'
            : '수동 반영(Manual Reload) 모드로 전환되었습니다.',
        tone: _BannerTone.info,
      );
    } catch (e) {
      if (!mounted) return;
      _showBanner('설정 변경 실패: $e', tone: _BannerTone.error);
    }
  }

  Future<void> _handleManualReload({bool restart = false}) async {
    if (_isReloading) return;
    setState(() => _isReloading = true);
    try {
      final res = await _requestJson('POST', '/reload', <String, dynamic>{
        'mode': restart ? 'restart' : 'reload',
      });
      if (!mounted) return;
      _showBanner(
        res['message']?.toString() ?? 'Hot Reload (r) 신호를 전송했습니다.',
        tone: _BannerTone.success,
      );
    } catch (e) {
      if (!mounted) return;
      _showBanner(
        '재반영 실패: $e',
        tone: _BannerTone.warning,
      );
    } finally {
      if (mounted) {
        setState(() => _isReloading = false);
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Hit-Test & Source Location Resolution via WidgetInspectorService
  // ---------------------------------------------------------------------------
  bool _isLocalProjectLibFile(String normalizedPath) {
    final lower = normalizedPath.toLowerCase();
    if (!lower.endsWith('.dart')) return false;
    final hasLibDir =
        lower.contains('/lib/') || lower.contains(r'\lib\') || lower.startsWith('lib/');
    if (!hasLibDir) return false;

    const excludedMarkers = <String>[
      '/packages/flutter/',
      '/flutter/packages/',
      '/.pub-cache/',
      '/pub.dev/',
      '/pub.dartlang.org/',
      'visual_code_inspector.dart',
    ];
    for (final marker in excludedMarkers) {
      if (lower.contains(marker)) return false;
    }
    return true;
  }

  String _normalizeFilePath(String rawPath) {
    if (rawPath.startsWith('file://')) {
      try {
        return Uri.parse(rawPath).toFilePath();
      } catch (_) {
        return rawPath.replaceFirst('file://', '');
      }
    }
    return rawPath;
  }

  String _toRelativeLibPath(String absPath) {
    final idx = absPath.lastIndexOf('/lib/');
    if (idx != -1) {
      return absPath.substring(idx + 1);
    }
    final winIdx = absPath.lastIndexOf(r'\lib\');
    if (winIdx != -1) {
      return absPath.substring(winIdx + 1).replaceAll(r'\', '/');
    }
    return absPath;
  }

  Rect _boundsForRenderObject(RenderObject? ro) {
    if (ro == null || !ro.attached) return Rect.zero;
    try {
      final Matrix4 transform = ro.getTransformTo(null);
      return MatrixUtils.transformRect(transform, ro.paintBounds);
    } catch (_) {
      return Rect.zero;
    }
  }

  _InspectedTarget? _extractLocalTargetFromElement(
    Element element,
    RenderObject fallbackRenderObject,
  ) {
    final delegate = InspectorSerializationDelegate(
      service: WidgetInspectorService.instance,
      subtreeDepth: 0,
      includeProperties: false,
    );

    final Map<String, Object?> nodeJson =
        element.toDiagnosticsNode().toJsonMap(delegate);
    final Object? rawLoc = nodeJson['creationLocation'];
    if (rawLoc is! Map) return null;

    final rawFile = rawLoc['file']?.toString();
    final rawLine = rawLoc['line'];
    final rawColumn = rawLoc['column'];
    if (rawFile == null || rawLine is! int || rawLine < 1) return null;

    final filePath = _normalizeFilePath(rawFile);
    if (!_isLocalProjectLibFile(filePath)) return null;

    final String widgetName =
        (rawLoc['name']?.toString().trim().isNotEmpty == true)
            ? rawLoc['name'].toString().trim()
            : element.widget.runtimeType.toString();

    final RenderObject? ownRo = element.renderObject;
    final Rect bounds = _boundsForRenderObject(ownRo ?? fallbackRenderObject);

    return _InspectedTarget(
      widgetName: widgetName,
      filePath: filePath,
      relativePath: _toRelativeLibPath(filePath),
      line: rawLine,
      column: rawColumn is int ? rawColumn : null,
      bounds: bounds,
    );
  }

  _InspectedTarget? _resolveTargetAt(Offset globalPosition) {
    final RenderObject? rootRo = _appContentKey.currentContext?.findRenderObject();
    if (rootRo is! RenderBox || !rootRo.hasSize) return null;

    final Offset localPosition = rootRo.globalToLocal(globalPosition);
    if (!rootRo.size.contains(localPosition)) return null;

    final hitResult = BoxHitTestResult();
    rootRo.hitTest(hitResult, position: localPosition);

    final List<_InspectedTarget> chainTargets = <_InspectedTarget>[];
    final Set<String> seenKeys = <String>{};

    for (final HitTestEntry entry in hitResult.path) {
      final target = entry.target;
      if (target is! RenderObject) continue;

      final Object? creator = target.debugCreator;
      if (creator is! DebugCreator) continue;

      final List<Element> chain = creator.element.debugGetDiagnosticChain();
      for (final Element element in chain) {
        final inspected = _extractLocalTargetFromElement(element, target);
        if (inspected == null) continue;

        final dedupKey = '${inspected.filePath}:${inspected.line}:${inspected.widgetName}';
        if (seenKeys.add(dedupKey)) {
          chainTargets.add(inspected);
          if (chainTargets.length >= 6) break;
        }
      }

      if (chainTargets.isNotEmpty) break;
    }

    if (chainTargets.isEmpty) return null;

    final primary = chainTargets.first;
    return _InspectedTarget(
      widgetName: primary.widgetName,
      filePath: primary.filePath,
      relativePath: primary.relativePath,
      line: primary.line,
      column: primary.column,
      bounds: primary.bounds,
      ancestors: chainTargets,
    );
  }

  // ---------------------------------------------------------------------------
  // Inspector Actions: Extract, Save, AI Edit, Undo
  // ---------------------------------------------------------------------------
  Future<void> _selectAndExtractTarget(_InspectedTarget target) async {
    final int reqSeq = ++_extractRequestSeq;
    setState(() {
      _selectedTarget = target;
      if (!_detachedMode) {
        _panelOpen = true;
      }
      _isLoadingSnippet = true;
      _activeFilePath = target.filePath;
      _activeRelativePath = target.relativePath;
      _startLine = target.line;
      _endLine = target.line;
    });

    try {
      final ancestorsPayload = target.ancestors
          .map(
            (a) => <String, dynamic>{
              'widget_name': a.widgetName,
              'file_path': a.filePath,
              'relative_path': a.relativePath,
              'line': a.line,
              if (a.column != null) 'column': a.column,
            },
          )
          .toList(growable: false);

      final res = await _requestJson('POST', '/extract', <String, dynamic>{
        'file_path': target.filePath,
        'line_number': target.line,
        if (target.column != null) 'column': target.column,
        'widget_name': target.widgetName,
        'ancestors': ancestorsPayload,
      });

      if (!mounted || reqSeq != _extractRequestSeq) return;
      setState(() {
        _serverReachable = true;
        _activeFilePath = res['file_path']?.toString() ?? target.filePath;
        _activeRelativePath =
            res['relative_path']?.toString() ?? target.relativePath;
        _startLine = (res['start_line'] as num?)?.toInt() ?? target.line;
        _endLine = (res['end_line'] as num?)?.toInt() ?? target.line;
        _setCodeTextProgrammatically(res['code']?.toString() ?? '');
        _canUndo = res['can_undo'] == true;
        _autoReloadEnabled = res['auto_reload'] == true;
      });

      if (_detachedMode) {
        _showDetachedToast(
          '별도 창 전송 · ${target.widgetName} (${_activeRelativePath ?? target.relativePath}:$_startLine)',
        );
      }
    } catch (e) {
      if (!mounted || reqSeq != _extractRequestSeq) return;
      if (_detachedMode) {
        _showDetachedToast('추출 실패: $e', duration: const Duration(seconds: 4));
      } else {
        _showBanner(e.toString(), tone: _BannerTone.error, duration: const Duration(seconds: 6));
      }
    } finally {
      if (mounted && reqSeq == _extractRequestSeq) {
        setState(() => _isLoadingSnippet = false);
      }
    }
  }

  Future<void> _handleSave() async {
    if (_activeFilePath == null || _startLine == null || _endLine == null) return;
    if (_isBusy) return;

    setState(() => _isSaving = true);
    try {
      final res = await _requestJson('POST', '/save', <String, dynamic>{
        'file_path': _activeFilePath,
        'start_line': _startLine,
        'end_line': _endLine,
        'new_code': _codeController.text,
      });

      if (!mounted) return;
      final hotReload = res['hot_reload'] as Map<String, dynamic>?;
      final bool reloaded = hotReload?['triggered'] == true;

      setState(() {
        _startLine = (res['start_line'] as num?)?.toInt() ?? _startLine;
        _endLine = (res['end_line'] as num?)?.toInt() ?? _endLine;
        _canUndo = res['can_undo'] == true;
      });

      _showBanner(
        reloaded
            ? '저장 완료 · 자동 Hot Reload가 반영되었습니다.'
            : '저장 완료 · 터미널에서 r 키로 Hot Reload를 실행하세요.',
        tone: _BannerTone.success,
      );
    } catch (e) {
      _showBanner('저장 실패: $e', tone: _BannerTone.error, duration: const Duration(seconds: 6));
    } finally {
      if (mounted) {
        setState(() => _isSaving = false);
      }
    }
  }

  Future<void> _handleAiEdit() async {
    if (_activeFilePath == null || _startLine == null || _endLine == null) return;
    final prompt = _aiPromptController.text.trim();
    if (prompt.isEmpty) {
      _showBanner('AI에게 요청할 수정 지시문을 입력해 주세요.', tone: _BannerTone.warning);
      return;
    }
    if (_isBusy) return;

    setState(() => _isAiEditing = true);
    _showBanner('Codex가 해당 위젯 코드 블록을 분석·수정 중입니다...', tone: _BannerTone.info, duration: const Duration(seconds: 120));

    try {
      final res = await _requestJson('POST', '/ai-edit', <String, dynamic>{
        'file_path': _activeFilePath,
        'start_line': _startLine,
        'end_line': _endLine,
        'prompt': prompt,
        'current_code': _codeController.text,
      });

      if (!mounted) return;
      final hotReload = res['hot_reload'] as Map<String, dynamic>?;
      final bool reloaded = hotReload?['triggered'] == true;
      final String summary =
          res['summary']?.toString().trim().isNotEmpty == true
              ? res['summary'].toString().trim()
              : 'AI 코드 수정이 저장되었습니다.';

      setState(() {
        _startLine = (res['start_line'] as num?)?.toInt() ?? _startLine;
        _endLine = (res['end_line'] as num?)?.toInt() ?? _endLine;
        _setCodeTextProgrammatically(
          res['code']?.toString() ?? _codeController.text,
        );
        _canUndo = res['can_undo'] == true;
        _aiDeleteGuard.reset();
        _aiPromptController.clear();
      });

      _showBanner(
        reloaded ? '$summary (자동 Hot Reload 완료)' : summary,
        tone: _BannerTone.success,
        duration: const Duration(seconds: 5),
      );
    } catch (e) {
      _showBanner('AI 수정 실패: $e', tone: _BannerTone.error, duration: const Duration(seconds: 7));
    } finally {
      if (mounted) {
        setState(() => _isAiEditing = false);
      }
    }
  }

  Future<void> _handleUndo() async {
    if (!_canUndo || _isBusy) return;

    setState(() => _isUndoing = true);
    try {
      final res = await _requestJson('POST', '/undo', <String, dynamic>{
        if (_activeFilePath != null) 'file_path': _activeFilePath,
        if (_startLine != null) 'line_number': _startLine,
      });

      if (!mounted) return;
      final hotReload = res['hot_reload'] as Map<String, dynamic>?;
      final bool reloaded = hotReload?['triggered'] == true;
      final String? restoredCode = res['code']?.toString();

      setState(() {
        _canUndo = res['can_undo'] == true;
        if (restoredCode != null) {
          _setCodeTextProgrammatically(restoredCode);
          _startLine = (res['start_line'] as num?)?.toInt() ?? _startLine;
          _endLine = (res['end_line'] as num?)?.toInt() ?? _endLine;
        }
      });

      _showBanner(
        reloaded
            ? '직전 코드로 복원되었습니다 · 자동 Hot Reload 완료'
            : '직전 코드로 복원되었습니다',
        tone: _BannerTone.success,
      );
    } catch (e) {
      _showBanner('복원 실패: $e', tone: _BannerTone.error, duration: const Duration(seconds: 6));
    } finally {
      if (mounted) {
        setState(() => _isUndoing = false);
      }
    }
  }

  void _toggleInspectMode() {
    if (!WidgetInspectorService.instance.isWidgetCreationTracked()) {
      _showBanner(
        '위젯 소스 위치 추적이 비활성화되어 있습니다. 일반 Debug 모드(flutter run)로 실행하세요.',
        tone: _BannerTone.warning,
        duration: const Duration(seconds: 6),
      );
    }
    _checkBridgeHealth();
    setState(() {
      _inspectMode = !_inspectMode;
      if (!_inspectMode) {
        _hoveredTarget = null;
      }
    });
  }

  // ---------------------------------------------------------------------------
  // UI Building
  // ---------------------------------------------------------------------------
  @override
  Widget build(BuildContext context) {
    final screenSize = MediaQuery.sizeOf(context);
    final bool isWide = screenSize.width >= 900;
    final double maxPanelWidth =
        (screenSize.width - 24).clamp(_minPanelWidth, 1280.0);
    final double defaultWidth = isWide
        ? _defaultPanelWidth
        : (screenSize.width - 24).clamp(_minPanelWidth, _defaultPanelWidth);
    final double panelWidth =
        (_customPanelWidth ?? defaultWidth).clamp(_minPanelWidth, maxPanelWidth);

    return Directionality(
      textDirection: TextDirection.ltr,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          // 1. Actual application tree wrapped with a GlobalKey for hit-testing
          KeyedSubtree(
            key: _appContentKey,
            child: widget.child,
          ),

          // 2. Playwright-style hover / selected bounding-box overlay
          if (_inspectMode || (_panelOpen && _selectedTarget != null))
            IgnorePointer(
              child: CustomPaint(
                painter: _InspectorHighlightPainter(
                  hovered: _inspectMode ? _hoveredTarget : null,
                  selected: (_panelOpen || _detachedMode) ? _selectedTarget : null,
                ),
                size: Size.infinite,
              ),
            ),

          // 3. Full-screen pointer interceptor while Inspect Mode is active
          if (_inspectMode)
            Positioned.fill(
              child: MouseRegion(
                cursor: SystemMouseCursors.precise,
                onHover: (PointerHoverEvent event) {
                  final target = _resolveTargetAt(event.position);
                  if (target?.locatorLabel != _hoveredTarget?.locatorLabel ||
                      target?.bounds != _hoveredTarget?.bounds) {
                    setState(() => _hoveredTarget = target);
                  }
                },
                onExit: (_) {
                  if (_hoveredTarget != null) {
                    setState(() => _hoveredTarget = null);
                  }
                },
                child: Listener(
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: (PointerDownEvent event) {
                    final target = _resolveTargetAt(event.position);
                    if (target != null) {
                      _selectAndExtractTarget(target);
                    } else {
                      _showBanner(
                        '프로젝트 lib/ 내부 위젯을 찾지 못했습니다. 다른 UI 요소를 클릭해 보세요.',
                        tone: _BannerTone.warning,
                      );
                    }
                  },
                  child: const SizedBox.expand(),
                ),
              ),
            ),

          // 4. Inspect Mode Top Guidance Pill
          if (_inspectMode)
            Positioned(
              top: 14,
              left: 0,
              right: 0,
              child: Center(
                child: IgnorePointer(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    decoration: BoxDecoration(
                      color: const Color(0xEE09090B),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: const Color(0xFF3B82F6), width: 1.2),
                      boxShadow: const <BoxShadow>[
                        BoxShadow(
                          color: Color(0x55000000),
                          blurRadius: 16,
                          offset: Offset(0, 6),
                        ),
                      ],
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(Icons.ads_click_rounded, size: 15, color: Color(0xFF60A5FA)),
                        SizedBox(width: 8),
                        Text(
                          'Inspect 모드 활성 — 위젯을 계속 클릭해 탐색하세요 (편집기 클릭 또는 우측 하단 버튼으로 종료)',
                          style: TextStyle(
                            color: Color(0xFFFAFAFA),
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            decoration: TextDecoration.none,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),

          // 5. Code Inspector Side Panel (wrapped in a dedicated Overlay so TextField
          //    context menus and selection overlays work safely inside MaterialApp.builder,
          //    and clicking anywhere inside the editor exits Inspect Mode cleanly)
          if (_panelOpen)
            Positioned(
              top: 12,
              right: 12,
              bottom: 66,
              width: panelWidth,
              child: Listener(
                behavior: HitTestBehavior.translucent,
                onPointerDown: (_) {
                  if (_inspectMode) {
                    setState(() {
                      _inspectMode = false;
                      _hoveredTarget = null;
                    });
                  }
                },
                child: Stack(
                  clipBehavior: Clip.none,
                  fit: StackFit.expand,
                  children: <Widget>[
                    _InspectorOverlayHost(
                      child: _buildEditorPanel(),
                    ),
                    // Left-edge drag handle to resize editor panel width
                    Positioned(
                      left: -5,
                      top: 10,
                      bottom: 10,
                      width: 12,
                      child: Semantics(
                        label: '편집기 폭 조절 핸들 (드래그로 조절, 더블클릭으로 기본 폭 복원)',
                        child: MouseRegion(
                          cursor: SystemMouseCursors.resizeColumn,
                          onEnter: (_) {
                            if (!_isHoveringResizeHandle) {
                              setState(() => _isHoveringResizeHandle = true);
                            }
                          },
                          onExit: (_) {
                            if (_isHoveringResizeHandle) {
                              setState(() => _isHoveringResizeHandle = false);
                            }
                          },
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onHorizontalDragStart: (_) {
                              setState(() {
                                _isResizingPanel = true;
                                _customPanelWidth ??= panelWidth;
                              });
                            },
                            onHorizontalDragUpdate: (DragUpdateDetails details) {
                              setState(() {
                                final double next =
                                    ((_customPanelWidth ?? panelWidth) -
                                            details.delta.dx)
                                        .clamp(_minPanelWidth, maxPanelWidth);
                                _customPanelWidth = next;
                              });
                            },
                            onHorizontalDragEnd: (_) {
                              setState(() => _isResizingPanel = false);
                            },
                            onHorizontalDragCancel: () {
                              setState(() => _isResizingPanel = false);
                            },
                            onDoubleTap: () {
                              setState(() => _customPanelWidth = null);
                            },
                            child: LayoutBuilder(
                              builder: (context, constraints) {
                                final bool active =
                                    _isResizingPanel || _isHoveringResizeHandle;
                                return Center(
                                  child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 120),
                                    width: active ? 3.5 : 2.0,
                                    height: active
                                        ? constraints.maxHeight
                                        : 44.0.clamp(0.0, constraints.maxHeight),
                                    decoration: BoxDecoration(
                                      color: active
                                          ? const Color(0xFF3B82F6)
                                          : const Color(0xFF52525B)
                                              .withValues(alpha: 0.7),
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),

          // 5.5 Detached mode mini toast pill
          if (_detachedToast != null)
            Positioned(
              right: 16,
              bottom: 64,
              child: IgnorePointer(
                child: Container(
                  constraints: BoxConstraints(
                    maxWidth: (screenSize.width - 32).clamp(200.0, 420.0),
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                  decoration: BoxDecoration(
                    color: const Color(0xEE09090B),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: const Color(0xFF10B981).withValues(alpha: 0.7),
                    ),
                    boxShadow: const <BoxShadow>[
                      BoxShadow(
                        color: Color(0x55000000),
                        blurRadius: 12,
                        offset: Offset(0, 4),
                      ),
                    ],
                  ),
                  child: Text(
                    _detachedToast!,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Color(0xFFD1FAE5),
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      fontFamily: 'Menlo',
                      decoration: TextDecoration.none,
                    ),
                  ),
                ),
              ),
            ),

          // 6. Floating Bottom-Right [Inspect] Toggle Pill (draggable)
          Positioned(
            right: _fabBottomRightOffset.dx,
            bottom: _fabBottomRightOffset.dy,
            child: GestureDetector(
              onPanUpdate: (details) {
                setState(() {
                  _fabBottomRightOffset = Offset(
                    (_fabBottomRightOffset.dx - details.delta.dx)
                        .clamp(8.0, (screenSize.width - 130).clamp(8.0, 2000.0)),
                    (_fabBottomRightOffset.dy - details.delta.dy)
                        .clamp(8.0, (screenSize.height - 56).clamp(8.0, 2000.0)),
                  );
                });
              },
              child: _buildFloatingToggle(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFloatingToggle() {
    return Material(
      color: Colors.transparent,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (_detachedMode) ...<Widget>[
            Semantics(
              label: '앱 내장 편집기 패널로 복귀',
              button: true,
              child: InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: () {
                  setState(() {
                    _detachedMode = false;
                    if (_selectedTarget != null) {
                      _panelOpen = true;
                    }
                  });
                },
                child: Container(
                  height: 38,
                  padding: const EdgeInsets.symmetric(horizontal: 11),
                  decoration: BoxDecoration(
                    color: const Color(0xFF064E3B).withValues(alpha: 0.88),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: const Color(0xFF10B981)),
                    boxShadow: const <BoxShadow>[
                      BoxShadow(
                        color: Color(0x44000000),
                        blurRadius: 12,
                        offset: Offset(0, 4),
                      ),
                    ],
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(Icons.dock_rounded, size: 14, color: Color(0xFFA7F3D0)),
                      SizedBox(width: 5),
                      Text(
                        '내장',
                        style: TextStyle(
                          color: Color(0xFFA7F3D0),
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 6),
          ] else if (_selectedTarget != null && !_panelOpen) ...<Widget>[
            Semantics(
              label: '코드 편집 패널 다시 열기',
              button: true,
              child: InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: () => setState(() => _panelOpen = true),
                child: Container(
                  height: 38,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    color: const Color(0xFF18181B),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: const Color(0xFF3F3F46)),
                    boxShadow: const <BoxShadow>[
                      BoxShadow(
                        color: Color(0x44000000),
                        blurRadius: 12,
                        offset: Offset(0, 4),
                      ),
                    ],
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(Icons.code_rounded, size: 15, color: Color(0xFFE4E4E7)),
                      SizedBox(width: 6),
                      Text(
                        'Editor',
                        style: TextStyle(
                          color: Color(0xFFE4E4E7),
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 6),
          ],
          Semantics(
            label: _detachedMode ? '별도 인스펙터 창 다시 열기' : '별도 창으로 인스펙터 열기',
            button: true,
            child: InkWell(
              borderRadius: BorderRadius.circular(999),
              onTap: () => _openDetachedWindow(force: _detachedMode),
              child: Container(
                height: 38,
                padding: const EdgeInsets.symmetric(horizontal: 11),
                decoration: BoxDecoration(
                  color: const Color(0xFF18181B),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: _detachedMode
                        ? const Color(0xFF38BDF8)
                        : const Color(0xFF3F3F46),
                  ),
                  boxShadow: const <BoxShadow>[
                    BoxShadow(
                      color: Color(0x44000000),
                      blurRadius: 12,
                      offset: Offset(0, 4),
                    ),
                  ],
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(
                      Icons.open_in_new_rounded,
                      size: 14,
                      color: _detachedMode
                          ? const Color(0xFF7DD3FC)
                          : const Color(0xFFE4E4E7),
                    ),
                    const SizedBox(width: 5),
                    Text(
                      '새 창',
                      style: TextStyle(
                        color: _detachedMode
                            ? const Color(0xFF7DD3FC)
                            : const Color(0xFFE4E4E7),
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          InkWell(
            borderRadius: BorderRadius.circular(999),
            onTap: _toggleInspectMode,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              height: 38,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              decoration: BoxDecoration(
                color: _inspectMode
                    ? const Color(0xFF2563EB)
                    : const Color(0xFF09090B),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: _inspectMode
                      ? const Color(0xFF60A5FA)
                      : const Color(0xFF3F3F46),
                  width: 1.2,
                ),
                boxShadow: const <BoxShadow>[
                  BoxShadow(
                    color: Color(0x55000000),
                    blurRadius: 14,
                    offset: Offset(0, 4),
                  ),
                ],
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(
                    _inspectMode
                        ? Icons.close_rounded
                        : Icons.my_location_rounded,
                    size: 15,
                    color: Colors.white,
                  ),
                  const SizedBox(width: 7),
                  Text(
                    _inspectMode ? 'Inspect ON' : 'Inspect',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.1,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEditorPanel() {
    final target = _selectedTarget;
    final lineLabel = (_startLine != null && _endLine != null)
        ? 'L$_startLine–L$_endLine'
        : '';

    return Material(
      color: Colors.transparent,
      child: CallbackShortcuts(
        bindings: <ShortcutActivator, VoidCallback>{
          const SingleActivator(LogicalKeyboardKey.keyS, meta: true): _handleSave,
          const SingleActivator(LogicalKeyboardKey.keyS, control: true): _handleSave,
        },
        child: Container(
          decoration: BoxDecoration(
            color: const Color(0xFA09090B),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0xFF27272A)),
            boxShadow: const <BoxShadow>[
              BoxShadow(
                color: Color(0x77000000),
                blurRadius: 28,
                offset: Offset(0, 12),
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              // Header
              Container(
                padding: const EdgeInsets.fromLTRB(14, 12, 10, 10),
                decoration: const BoxDecoration(
                  color: Color(0xFF18181B),
                  border: Border(
                    bottom: BorderSide(color: Color(0xFF27272A)),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: const Color(0xFF1D4ED8).withValues(alpha: 0.28),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: const Color(0xFF3B82F6).withValues(alpha: 0.6),
                            ),
                          ),
                          child: Text(
                            target?.widgetName ?? 'Widget',
                            style: const TextStyle(
                              color: Color(0xFF93C5FD),
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              fontFamily: 'Menlo',
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        InkWell(
                          onTap: _toggleAutoReload,
                          borderRadius: BorderRadius.circular(6),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                            decoration: BoxDecoration(
                              color: _autoReloadEnabled
                                  ? const Color(0xFF065F46).withValues(alpha: 0.45)
                                  : const Color(0xFF27272A),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: _autoReloadEnabled
                                    ? const Color(0xFF10B981).withValues(alpha: 0.45)
                                    : const Color(0xFF3F3F46),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Container(
                                  width: 6,
                                  height: 6,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: !_serverReachable
                                        ? const Color(0xFFEF4444)
                                        : _autoReloadEnabled
                                            ? const Color(0xFF10B981)
                                            : const Color(0xFFA1A1AA),
                                  ),
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  !_serverReachable
                                      ? 'Server Offline'
                                      : _autoReloadEnabled
                                          ? 'Auto Reload'
                                          : 'Manual Reload',
                                  style: const TextStyle(
                                    color: Color(0xFFD4D4D8),
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const Spacer(),
                        Semantics(
                          label: _canReload ? 'Hot Reload (r) 반영' : '브릿지가 Flutter를 관리할 때 사용 가능',
                          button: true,
                          child: InkWell(
                            onTap: _isReloading ? null : () => _handleManualReload(),
                            borderRadius: BorderRadius.circular(6),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                              decoration: BoxDecoration(
                                color: const Color(0xFF1E293B),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(
                                  color: _canReload
                                      ? const Color(0xFF38BDF8).withValues(alpha: 0.5)
                                      : const Color(0xFF334155),
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  _isReloading
                                      ? const SizedBox(
                                          width: 12,
                                          height: 12,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 1.8,
                                            color: Color(0xFF38BDF8),
                                          ),
                                        )
                                      : Icon(
                                          Icons.bolt_rounded,
                                          size: 13,
                                          color: _canReload
                                              ? const Color(0xFF38BDF8)
                                              : const Color(0xFF71717A),
                                        ),
                                  const SizedBox(width: 3),
                                  Text(
                                    '반영 (r)',
                                    style: TextStyle(
                                      color: _canReload
                                          ? const Color(0xFFBAE6FD)
                                          : const Color(0xFF71717A),
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        Semantics(
                          label: '별도 창으로 분리',
                          button: true,
                          child: IconButton(
                            visualDensity: VisualDensity.compact,
                            iconSize: 16,
                            color: const Color(0xFFA1A1AA),
                            onPressed: () => _openDetachedWindow(),
                            icon: const Icon(Icons.open_in_new_rounded),
                          ),
                        ),
                        Semantics(
                          label: '다른 위젯 선택',
                          button: true,
                          child: IconButton(
                            visualDensity: VisualDensity.compact,
                            iconSize: 17,
                            color: const Color(0xFFA1A1AA),
                            onPressed: () {
                              setState(() => _inspectMode = true);
                            },
                            icon: const Icon(Icons.ads_click_rounded),
                          ),
                        ),
                        Semantics(
                          label: '패널 닫기',
                          button: true,
                          child: IconButton(
                            visualDensity: VisualDensity.compact,
                            iconSize: 17,
                            color: const Color(0xFFA1A1AA),
                            onPressed: () {
                              setState(() {
                                _panelOpen = false;
                                _inspectMode = false;
                              });
                            },
                            icon: const Icon(Icons.close_rounded),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: <Widget>[
                        const Icon(
                          Icons.insert_drive_file_outlined,
                          size: 13,
                          color: Color(0xFF71717A),
                        ),
                        const SizedBox(width: 5),
                        Expanded(
                          child: Text(
                            '${_activeRelativePath ?? ''}  $lineLabel',
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Color(0xFFA1A1AA),
                              fontSize: 11.5,
                              fontFamily: 'Menlo',
                              fontFeatures: <FontFeature>[
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                    // Ancestor breadcrumb selector
                    if (target != null && target.ancestors.length > 1) ...<Widget>[
                      const SizedBox(height: 8),
                      SizedBox(
                        height: 24,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          itemCount: target.ancestors.length,
                          separatorBuilder: (_, _) => const Padding(
                            padding: EdgeInsets.symmetric(horizontal: 4),
                            child: Center(
                              child: Text(
                                '›',
                                style: TextStyle(
                                  color: Color(0xFF52525B),
                                  fontSize: 12,
                                ),
                              ),
                            ),
                          ),
                          itemBuilder: (context, index) {
                            final item = target.ancestors[index];
                            final bool isActive =
                                item.filePath == target.filePath &&
                                    item.line == target.line &&
                                    item.widgetName == target.widgetName;
                            return InkWell(
                              borderRadius: BorderRadius.circular(4),
                              onTap: isActive || _isBusy
                                  ? null
                                  : () => _selectAndExtractTarget(
                                        _InspectedTarget(
                                          widgetName: item.widgetName,
                                          filePath: item.filePath,
                                          relativePath: item.relativePath,
                                          line: item.line,
                                          column: item.column,
                                          bounds: item.bounds,
                                          ancestors: target.ancestors,
                                        ),
                                      ),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 7),
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: isActive
                                      ? const Color(0xFF27272A)
                                      : Colors.transparent,
                                  borderRadius: BorderRadius.circular(4),
                                  border: Border.all(
                                    color: isActive
                                        ? const Color(0xFF52525B)
                                        : const Color(0xFF27272A),
                                  ),
                                ),
                                child: Text(
                                  '${item.widgetName}:${item.line}',
                                  style: TextStyle(
                                    color: isActive
                                        ? const Color(0xFFFAFAFA)
                                        : const Color(0xFFA1A1AA),
                                    fontSize: 10.5,
                                    fontFamily: 'Menlo',
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ],
                ),
              ),

              // Status Banner (toast / undo confirmation)
              if (_banner != null) _buildStatusBanner(_banner!),

              // Dart Snippet Editor
              Expanded(
                child: _isLoadingSnippet
                    ? const Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.2,
                                color: Color(0xFF60A5FA),
                              ),
                            ),
                            SizedBox(height: 10),
                            Text(
                              '위젯 코드 블록을 추출하는 중...',
                              style: TextStyle(
                                color: Color(0xFFA1A1AA),
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      )
                    : Container(
                        color: const Color(0xFF09090B),
                        padding: const EdgeInsets.all(10),
                        child: Scrollbar(
                          controller: _codeScrollController,
                          thumbVisibility: true,
                          child: TextField(
                            controller: _codeController,
                            focusNode: _codeFocusNode,
                            scrollController: _codeScrollController,
                            enabled: !_isBusy,
                            maxLines: null,
                            expands: true,
                            autocorrect: false,
                            enableSuggestions: false,
                            enableIMEPersonalizedLearning: false,
                            smartDashesType: SmartDashesType.disabled,
                            smartQuotesType: SmartQuotesType.disabled,
                            spellCheckConfiguration:
                                const SpellCheckConfiguration.disabled(),
                            inputFormatters: <TextInputFormatter>[
                              _codeDeleteGuard,
                            ],
                            textAlignVertical: TextAlignVertical.top,
                            keyboardType: TextInputType.multiline,
                            style: const TextStyle(
                              color: Color(0xFFF4F4F5),
                              fontFamily: 'Menlo',
                              fontSize: 12.5,
                              height: 1.5,
                            ),
                            cursorColor: const Color(0xFF60A5FA),
                            decoration: InputDecoration(
                              isDense: true,
                              filled: true,
                              fillColor: const Color(0xFF111114),
                              contentPadding: const EdgeInsets.all(12),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                                borderSide: const BorderSide(color: Color(0xFF27272A)),
                              ),
                              enabledBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                                borderSide: const BorderSide(color: Color(0xFF27272A)),
                              ),
                              focusedBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                                borderSide: const BorderSide(color: Color(0xFF3B82F6)),
                              ),
                            ),
                          ),
                        ),
                      ),
              ),

              // Manual Save + 1-Step Undo Action Row
              Container(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                decoration: const BoxDecoration(
                  color: Color(0xFF121215),
                  border: Border(
                    top: BorderSide(color: Color(0xFF27272A)),
                  ),
                ),
                child: Row(
                  children: <Widget>[
                    // 1-Step Undo Button
                    Semantics(
                      label: _canUndo
                          ? '직전 저장/AI 수정 이전의 원본 파일로 즉시 복원합니다'
                          : '되돌릴 수정 이력이 없습니다',
                      button: true,
                      child: OutlinedButton.icon(
                        onPressed: (_canUndo && !_isBusy) ? _handleUndo : null,
                        style: OutlinedButton.styleFrom(
                          foregroundColor: const Color(0xFFFBBF24),
                          disabledForegroundColor: const Color(0xFF52525B),
                          side: BorderSide(
                            color: (_canUndo && !_isBusy)
                                ? const Color(0xFFD97706)
                                : const Color(0xFF27272A),
                          ),
                          backgroundColor: (_canUndo && !_isBusy)
                              ? const Color(0xFF78350F).withValues(alpha: 0.22)
                              : Colors.transparent,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                        icon: _isUndoing
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Color(0xFFFBBF24),
                                ),
                              )
                            : const Icon(Icons.undo_rounded, size: 16),
                        label: const Text(
                          '실행 취소 (Undo)',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                    const Spacer(),
                    // Save & Apply Button
                    FilledButton.icon(
                      onPressed: _isBusy ? null : _handleSave,
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFF2563EB),
                        disabledBackgroundColor: const Color(0xFF1E3A8A),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      icon: _isSaving
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.save_rounded, size: 16),
                      label: const Text(
                        '저장 및 반영',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              // AI Edit (Codex exec) Section
              Container(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
                decoration: const BoxDecoration(
                  color: Color(0xFF18181B),
                  border: Border(
                    top: BorderSide(color: Color(0xFF27272A)),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    const Row(
                      children: <Widget>[
                        Icon(
                          Icons.auto_awesome_rounded,
                          size: 13,
                          color: Color(0xFFA78BFA),
                        ),
                        SizedBox(width: 6),
                        Text(
                          'AI 위젯 수정 (codex exec)',
                          style: TextStyle(
                            color: Color(0xFFD4D4D8),
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: TextField(
                            controller: _aiPromptController,
                            focusNode: _aiFocusNode,
                            enabled: !_isBusy,
                            autocorrect: false,
                            smartDashesType: SmartDashesType.disabled,
                            smartQuotesType: SmartQuotesType.disabled,
                            spellCheckConfiguration:
                                const SpellCheckConfiguration.disabled(),
                            inputFormatters: <TextInputFormatter>[
                              _aiDeleteGuard,
                            ],
                            onSubmitted: (_) => _handleAiEdit(),
                            style: const TextStyle(
                              color: Color(0xFFFAFAFA),
                              fontSize: 12.5,
                            ),
                            decoration: InputDecoration(
                              isDense: true,
                              hintText: '예: 여백을 20으로 늘리고 배경을 인디고 색으로 바꿔줘',
                              hintStyle: const TextStyle(
                                color: Color(0xFF71717A),
                                fontSize: 12,
                              ),
                              filled: true,
                              fillColor: const Color(0xFF09090B),
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 11,
                                vertical: 10,
                              ),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                                borderSide: const BorderSide(color: Color(0xFF27272A)),
                              ),
                              enabledBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                                borderSide: const BorderSide(color: Color(0xFF27272A)),
                              ),
                              focusedBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                                borderSide: const BorderSide(color: Color(0xFF8B5CF6)),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton(
                          onPressed: _isBusy ? null : _handleAiEdit,
                          style: FilledButton.styleFrom(
                            backgroundColor: const Color(0xFF7C3AED),
                            disabledBackgroundColor: const Color(0xFF4C1D95),
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 13,
                              vertical: 11,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                          child: _isAiEditing
                              ? const SizedBox(
                                  width: 15,
                                  height: 15,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Text(
                                  'AI 적용',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStatusBanner(_StatusBanner banner) {
    final (Color bg, Color border, Color text, IconData icon) = switch (banner.tone) {
      _BannerTone.success => (
          const Color(0xFF064E3B),
          const Color(0xFF10B981),
          const Color(0xFFA7F3D0),
          Icons.check_circle_outline_rounded,
        ),
      _BannerTone.warning => (
          const Color(0xFF78350F),
          const Color(0xFFF59E0B),
          const Color(0xFFFDE68A),
          Icons.warning_amber_rounded,
        ),
      _BannerTone.error => (
          const Color(0xFF7F1D1D),
          const Color(0xFFEF4444),
          const Color(0xFFFECACA),
          Icons.error_outline_rounded,
        ),
      _BannerTone.info => (
          const Color(0xFF1E3A8A),
          const Color(0xFF3B82F6),
          const Color(0xFFBFDBFE),
          Icons.info_outline_rounded,
        ),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: bg.withValues(alpha: 0.72),
        border: Border(
          bottom: BorderSide(color: border.withValues(alpha: 0.65)),
        ),
      ),
      child: Row(
        children: <Widget>[
          Icon(icon, size: 15, color: text),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              banner.message,
              style: TextStyle(
                color: text,
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _InspectorHighlightPainter extends CustomPainter {
  const _InspectorHighlightPainter({
    required this.hovered,
    required this.selected,
  });

  final _InspectedTarget? hovered;
  final _InspectedTarget? selected;

  @override
  void paint(Canvas canvas, Size size) {
    if (selected != null && !selected!.bounds.isEmpty) {
      _drawTargetBox(
        canvas,
        size,
        selected!,
        strokeColor: const Color(0xFF6366F1),
        fillColor: const Color(0x186366F1),
        badgeBg: const Color(0xEE312E81),
        drawBadge: hovered == null,
      );
    }

    if (hovered != null && !hovered!.bounds.isEmpty) {
      _drawTargetBox(
        canvas,
        size,
        hovered!,
        strokeColor: const Color(0xFF3B82F6),
        fillColor: const Color(0x243B82F6),
        badgeBg: const Color(0xF01D4ED8),
        drawBadge: true,
      );
    }
  }

  void _drawTargetBox(
    Canvas canvas,
    Size canvasSize,
    _InspectedTarget target, {
    required Color strokeColor,
    required Color fillColor,
    required Color badgeBg,
    required bool drawBadge,
  }) {
    final Rect rect = target.bounds;

    final fillPaint = Paint()
      ..color = fillColor
      ..style = PaintingStyle.fill;
    final strokePaint = Paint()
      ..color = strokeColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0;

    canvas.drawRect(rect, fillPaint);
    canvas.drawRect(rect, strokePaint);

    if (!drawBadge) return;

    final textPainter = TextPainter(
      text: TextSpan(
        text: target.locatorLabel,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 11,
          fontWeight: FontWeight.w600,
          fontFamily: 'Menlo',
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout(maxWidth: canvasSize.width - 24);

    const double padH = 8;
    const double padV = 4;
    final double badgeW = textPainter.width + padH * 2;
    final double badgeH = textPainter.height + padV * 2;

    double badgeLeft = rect.left.clamp(8.0, (canvasSize.width - badgeW - 8.0).clamp(8.0, canvasSize.width));
    double badgeTop = rect.top - badgeH - 4;
    if (badgeTop < 8) {
      badgeTop = (rect.bottom + 4).clamp(8.0, canvasSize.height - badgeH - 8.0);
    }

    final badgeRRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(badgeLeft, badgeTop, badgeW, badgeH),
      const Radius.circular(6),
    );

    canvas.drawRRect(badgeRRect, Paint()..color = badgeBg);
    textPainter.paint(canvas, Offset(badgeLeft + padH, badgeTop + padV));
  }

  @override
  bool shouldRepaint(covariant _InspectorHighlightPainter oldDelegate) {
    return oldDelegate.hovered != hovered || oldDelegate.selected != selected;
  }
}

/// Provides a local [Overlay] ancestor for the inspector panel when
/// [VisualCodeInspector] is mounted inside `MaterialApp.builder` (above `Navigator`).
class _InspectorOverlayHost extends StatefulWidget {
  const _InspectorOverlayHost({required this.child});

  final Widget child;

  @override
  State<_InspectorOverlayHost> createState() => _InspectorOverlayHostState();
}

class _InspectorOverlayHostState extends State<_InspectorOverlayHost> {
  late final OverlayEntry _entry = OverlayEntry(
    builder: (_) => widget.child,
  );

  @override
  void didUpdateWidget(covariant _InspectorOverlayHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.child != widget.child) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _entry.mounted) {
          _entry.markNeedsBuild();
        }
      });
    }
  }

  @override
  void dispose() {
    if (_entry.mounted) {
      _entry.remove();
    }
    _entry.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Overlay(
      initialEntries: <OverlayEntry>[_entry],
    );
  }
}

/// Guards against macOS NSTextInputClient / IME stale `updateEditingState`
/// bounce-backs that occasionally re-insert just-deleted characters immediately
/// after Backspace/Delete.
class _MacOSDeleteBounceGuard extends TextInputFormatter {
  static const Duration _guardWindow = Duration(milliseconds: 450);

  DateTime? _lastDeleteKeyAt;
  final List<({String text, DateTime at})> _recentPreDeleteTexts =
      <({String text, DateTime at})>[];

  static bool _isDeleteKey(LogicalKeyboardKey key) {
    return key == LogicalKeyboardKey.backspace ||
        key == LogicalKeyboardKey.delete;
  }

  static bool _isModifierKey(LogicalKeyboardKey key) {
    return key == LogicalKeyboardKey.shift ||
        key == LogicalKeyboardKey.shiftLeft ||
        key == LogicalKeyboardKey.shiftRight ||
        key == LogicalKeyboardKey.meta ||
        key == LogicalKeyboardKey.metaLeft ||
        key == LogicalKeyboardKey.metaRight ||
        key == LogicalKeyboardKey.control ||
        key == LogicalKeyboardKey.controlLeft ||
        key == LogicalKeyboardKey.controlRight ||
        key == LogicalKeyboardKey.alt ||
        key == LogicalKeyboardKey.altLeft ||
        key == LogicalKeyboardKey.altRight ||
        key == LogicalKeyboardKey.capsLock ||
        key == LogicalKeyboardKey.fn;
  }

  void onKeyEvent(KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return;
    if (_isDeleteKey(event.logicalKey)) {
      _lastDeleteKeyAt = DateTime.now();
    } else if (!_isModifierKey(event.logicalKey)) {
      reset();
    }
  }

  void reset() {
    _lastDeleteKeyAt = null;
    _recentPreDeleteTexts.clear();
  }

  void _prune(DateTime now) {
    _recentPreDeleteTexts.removeWhere(
      (entry) => now.difference(entry.at) > _guardWindow,
    );
  }

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.macOS) {
      return newValue;
    }

    if (newValue.text == oldValue.text) {
      return newValue;
    }

    final now = DateTime.now();
    _prune(now);

    // 1. Deletion event: record pre-delete text and clear stale composing state
    //    when not actively composing an IME character.
    if (newValue.text.length < oldValue.text.length) {
      _recentPreDeleteTexts.add((text: oldValue.text, at: now));
      if (_recentPreDeleteTexts.length > 10) {
        _recentPreDeleteTexts.removeAt(0);
      }
      final bool wasComposing =
          oldValue.composing.isValid && !oldValue.composing.isCollapsed;
      if (!wasComposing &&
          newValue.composing.isValid &&
          !newValue.composing.isCollapsed) {
        return newValue.copyWith(composing: TextRange.empty);
      }
      return newValue;
    }

    // 2. Stale bounce-back detection: if macOS pushes back an exact pre-delete
    //    string within the guard window without any non-delete key press, reject it.
    if (_lastDeleteKeyAt != null &&
        now.difference(_lastDeleteKeyAt!) <= _guardWindow) {
      final bool isStaleRestore = _recentPreDeleteTexts.any(
        (entry) => entry.text == newValue.text,
      );
      if (isStaleRestore) {
        return oldValue.copyWith(composing: TextRange.empty);
      }
    }

    return newValue;
  }
}
