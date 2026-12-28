/// Copies deliveries to the raw store in the background, so a message never
/// waits for its copy.
library;

import 'dart:async';
import 'dart:collection';

import 'package:is_relay/is_relay.dart' show KeepsRawDeliveries;
import 'package:is_relayed_event_vocabulary/is_relayed_event_vocabulary.dart'
    show RelayedEvent;

/// The copies being made to a raw store: at most [maxRunning] at once, the
/// rest waiting their turn in order.
///
/// A copy has [keepWithin] from when it is asked for, its wait included. One
/// that runs past it is given up on and may still be running, holding its
/// place until the store answers.
final class RawDeliveryCopies {
  RawDeliveryCopies(
    this._store, {
    this.keepWithin = const Duration(seconds: 5),
    this.maxRunning = 8,
  });

  final KeepsRawDeliveries _store;
  final Duration keepWithin;
  final int maxRunning;

  final _waiting = Queue<_Copy>();
  final _unsettled = <_Copy>{};
  var _running = 0;

  /// Copies [event]'s delivery when a place is free. One of [onFailed], with
  /// the type of what the store threw or [TimeoutException], and
  /// [onNeverStarted], with how many copies were running, is called when it
  /// isn't kept in time.
  void start(
    RelayedEvent event, {
    required void Function(Type errorType) onFailed,
    required void Function(int running) onNeverStarted,
  }) {
    final copy = _Copy(event, onFailed);
    _unsettled.add(copy);
    copy.limit = Timer(keepWithin, () {
      if (_waiting.remove(copy)) {
        _settle(copy, () => onNeverStarted(_running));
      } else {
        _settle(copy, () => onFailed(TimeoutException));
      }
    });
    _waiting.add(copy);
    _startWaiting();
  }

  /// Completes when every copy asked for so far is kept or reported, which
  /// takes at most [keepWithin].
  Future<void> get settled =>
      Future.wait([for (final copy in _unsettled) copy.settled.future]);

  void _startWaiting() {
    while (_running < maxRunning && _waiting.isNotEmpty) {
      _running++;
      unawaited(_run(_waiting.removeFirst()));
    }
  }

  Future<void> _run(_Copy copy) async {
    try {
      await _store.keep(copy.event);
      _settle(copy);
      // Catches an Error too: a store's bug must not end the process.
    } on Object catch (e) {
      _settle(copy, () => copy.onFailed(e.runtimeType));
    }
    _running--;
    _startWaiting();
  }

  /// Ends [copy], with [report] when it wasn't kept; nothing when it ended
  /// before.
  void _settle(_Copy copy, [void Function()? report]) {
    if (!_unsettled.remove(copy)) return;
    copy.limit.cancel();
    try {
      report?.call();
      // Off the message's path, an error nothing catches would end the
      // process, and a report that throws has nowhere to say so.
    } on Object catch (_) {}
    copy.settled.complete();
  }
}

final class _Copy {
  _Copy(this.event, this.onFailed);

  final RelayedEvent event;
  final void Function(Type errorType) onFailed;
  final settled = Completer<void>();
  late final Timer limit;
}
