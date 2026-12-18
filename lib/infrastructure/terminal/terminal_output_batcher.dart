import 'dart:async';
import 'dart:collection';

/// Coalesces high-rate SSH/Telnet output chunks into per-frame batches while
/// preserving zero-latency leading-edge delivery for interactive keystroke echo.
class TerminalOutputBatcher {
  TerminalOutputBatcher(
    void Function(String data) write, {
    Duration frameInterval = const Duration(milliseconds: 12),
    int maxCharsPerFlush = 65536,
    int immediateThreshold = 4096,
    int highWaterMark = 512 * 1024,
    int lowWaterMark = 128 * 1024,
    void Function()? onPause,
    void Function()? onResume,
    DateTime Function()? now,
  })  : _write = write,
        _frameInterval = frameInterval,
        _maxCharsPerFlush = maxCharsPerFlush,
        _immediateThreshold = immediateThreshold,
        _highWaterMark = highWaterMark,
        _lowWaterMark = lowWaterMark,
        _onPause = onPause,
        _onResume = onResume,
        _now = now ?? DateTime.now;

  final void Function(String data) _write;
  final Duration _frameInterval;
  final int _maxCharsPerFlush;
  final int _immediateThreshold;
  final int _highWaterMark;
  final int _lowWaterMark;
  final void Function()? _onPause;
  final void Function()? _onResume;
  final DateTime Function() _now;

  final Queue<String> _chunks = Queue<String>();
  int _headOffset = 0;
  int _pendingChars = 0;
  Timer? _timer;
  DateTime? _lastFlushAt;
  bool _paused = false;
  bool _disposed = false;

  int get pendingChars => _pendingChars;
  bool get hasPending => _pendingChars > 0;
  bool get isPaused => _paused;

  void add(String data) {
    if (_disposed || data.isEmpty) return;

    final now = _now();
    final lastFlushAt = _lastFlushAt;
    if (_pendingChars == 0 &&
        _timer == null &&
        data.length <= _immediateThreshold &&
        (lastFlushAt == null ||
            now.difference(lastFlushAt) >= _frameInterval)) {
      _lastFlushAt = now;
      _write(data);
      return;
    }

    _chunks.addLast(data);
    _pendingChars += data.length;
    if (!_paused && _highWaterMark > 0 && _pendingChars >= _highWaterMark) {
      _paused = true;
      _onPause?.call();
    }
    if (_timer != null) return;

    final remaining = lastFlushAt == null
        ? _frameInterval
        : _frameInterval - now.difference(lastFlushAt);
    final delay = remaining.inMilliseconds >= 1
        ? remaining
        : const Duration(milliseconds: 1);
    _timer = Timer(delay, _onTimer);
  }

  void _onTimer() {
    _timer = null;
    if (_disposed) return;
    _flushSlice();
    if (!_disposed && _pendingChars > 0 && _timer == null) {
      _timer = Timer(_frameInterval, _onTimer);
    }
  }

  void _flushSlice() {
    if (_disposed || _pendingChars <= 0 || _chunks.isEmpty) return;

    final batch = _takeBatch(_maxCharsPerFlush);
    if (batch.isEmpty) return;
    _lastFlushAt = _now();
    _write(batch);
    _maybeResume();
  }

  void _maybeResume() {
    if (_paused && !_disposed && _pendingChars <= _lowWaterMark) {
      _paused = false;
      _onResume?.call();
    }
  }

  String _takeBatch(int budget) {
    final first = _chunks.first;
    final firstRemaining = first.length - _headOffset;
    if (firstRemaining >= budget) {
      var sliceEnd = _headOffset + budget;
      sliceEnd = _adjustForSurrogatePair(first, sliceEnd);
      final result = (_headOffset == 0 && sliceEnd == first.length)
          ? first
          : first.substring(_headOffset, sliceEnd);
      final consumed = sliceEnd - _headOffset;
      _pendingChars -= consumed;
      if (sliceEnd >= first.length) {
        _chunks.removeFirst();
        _headOffset = 0;
      } else {
        _headOffset = sliceEnd;
      }
      return result;
    }

    if (_chunks.length == 1) {
      _chunks.removeFirst();
      final start = _headOffset;
      _headOffset = 0;
      _pendingChars -= firstRemaining;
      return start == 0 ? first : first.substring(start);
    }

    final buffer = StringBuffer();
    var remainingBudget = budget;
    while (_chunks.isNotEmpty && remainingBudget > 0) {
      final head = _chunks.first;
      final available = head.length - _headOffset;
      if (available <= remainingBudget) {
        buffer.write(_headOffset == 0 ? head : head.substring(_headOffset));
        _chunks.removeFirst();
        _headOffset = 0;
        _pendingChars -= available;
        remainingBudget -= available;
      } else {
        var sliceEnd = _headOffset + remainingBudget;
        sliceEnd = _adjustForSurrogatePair(head, sliceEnd);
        buffer.write(head.substring(_headOffset, sliceEnd));
        final consumed = sliceEnd - _headOffset;
        _pendingChars -= consumed;
        if (sliceEnd >= head.length) {
          _chunks.removeFirst();
          _headOffset = 0;
        } else {
          _headOffset = sliceEnd;
        }
        remainingBudget = 0;
      }
    }
    return buffer.toString();
  }

  static int _adjustForSurrogatePair(String source, int sliceEnd) {
    if (sliceEnd > 0 && sliceEnd < source.length) {
      final prevUnit = source.codeUnitAt(sliceEnd - 1);
      final nextUnit = source.codeUnitAt(sliceEnd);
      if (prevUnit >= 0xD800 &&
          prevUnit <= 0xDBFF &&
          nextUnit >= 0xDC00 &&
          nextUnit <= 0xDFFF) {
        return sliceEnd + 1;
      }
    }
    return sliceEnd;
  }

  void flushAll() {
    _timer?.cancel();
    _timer = null;
    if (_disposed || _pendingChars <= 0 || _chunks.isEmpty) return;

    while (!_disposed && _pendingChars > 0 && _chunks.isNotEmpty) {
      final batch = _takeBatch(_pendingChars);
      if (batch.isNotEmpty) {
        _lastFlushAt = _now();
        _write(batch);
      }
    }
    _maybeResume();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _paused = false;
    _timer?.cancel();
    _timer = null;
    _chunks.clear();
    _headOffset = 0;
    _pendingChars = 0;
  }
}
