import 'dart:async';

/// A bounded, single-flight cache. Invalidation also rejects late responses.
class AsyncValueCache<T> {
  AsyncValueCache({required this.ttl, DateTime Function()? now})
      : _now = now ?? DateTime.now;

  final Duration ttl;
  final DateTime Function() _now;
  T? _value;
  DateTime? _loadedAt;
  Future<T>? _pending;
  int _generation = 0;

  T? get value => _value;
  bool get isFresh => _loadedAt != null && _now().difference(_loadedAt!) < ttl;

  Future<T> get(Future<T> Function() loader, {bool forceRefresh = false}) {
    if (!forceRefresh && isFresh && _value != null) return Future.value(_value);
    if (_pending != null) return _pending!;
    final generation = _generation;
    final future = Future<T>.sync(loader).then((value) {
      if (generation == _generation) {
        _value = value;
        _loadedAt = _now();
      }
      return value;
    }).whenComplete(() {
      if (generation == _generation) _pending = null;
    });
    _pending = future;
    return future;
  }

  void clear() {
    _generation++;
    _value = null;
    _loadedAt = null;
    _pending = null;
  }
}
