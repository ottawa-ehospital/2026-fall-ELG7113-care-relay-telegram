import 'dart:collection';

import '../models/models.dart';

/// Which incoming-message summaries (relays, see [ChatMessage.isRelay]) the app reads aloud by itself, and in what order.
///
/// Only relays that are new to this install are spoken: whatever was already in the conversation when it was loaded
/// counts as heard ([markSeen]). New ones are queued oldest first and spoken one after another; ones that arrive while
/// speaking is not allowed (you are recording, a turn is with the assistant, the app is in the background, or
/// "Speak replies" is off) are skipped for good: they stay in the conversation to read.
///
/// No audio here: [AppState] asks for [next] whenever nothing is playing.
class RelayQueue {
  /// At most this many waiting: after a burst (back from the background with many messages) only the latest are read.
  static const maxQueued = 5;

  final Set<String> _seen = {};
  final Queue<String> _queue = Queue();

  /// The ids waiting to be spoken, in order.
  List<String> get queued => List.unmodifiable(_queue);
  bool get isEmpty => _queue.isEmpty;

  /// Everything in [messages] counts as heard and is never spoken (first load, connect, the answer to a turn).
  void markSeen(Iterable<ChatMessage> messages) {
    for (final m in messages) {
      if (m.speaksByItself) _seen.add(m.id);
    }
  }

  /// A fresh copy of the conversation (the 2-second poll). Relays not seen before are queued in conversation order when
  /// [canSpeak], otherwise skipped; either way they now count as seen. Returns the ids queued by this call.
  List<String> offer(Iterable<ChatMessage> messages, {required bool canSpeak}) {
    final added = <String>[];
    for (final m in messages) {
      if (!m.speaksByItself || !_seen.add(m.id)) continue;
      if (!canSpeak) continue;
      _queue.add(m.id);
      added.add(m.id);
    }
    while (_queue.length > maxQueued) {
      final dropped = _queue.removeFirst();
      added.remove(dropped);
    }
    return added;
  }

  /// The next relay to speak, taken off the queue; null when there is none. When speaking is not allowed any more (a
  /// recording started, the app went to the background...) the waiting ones are dropped instead.
  String? next({required bool canSpeak}) {
    if (!canSpeak) {
      _queue.clear();
      return null;
    }
    return _queue.isEmpty ? null : _queue.removeFirst();
  }

  /// Drop what is waiting (stop, recording, new conversation). What was seen stays seen.
  void clear() => _queue.clear();

  /// Forget everything (disconnect): the next conversation loaded is marked seen again.
  void reset() {
    _queue.clear();
    _seen.clear();
  }
}
