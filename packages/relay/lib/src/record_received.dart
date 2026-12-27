/// How the session records each message whatsapp_client hands over: one
/// `whatsapp-linked-event` entry per translated event, each the start of a
/// chain of its own, written before the client may take the message as
/// handled.
library;

import 'dart:async';
import 'dart:typed_data' show Uint8List;

import 'package:is_logbook_client/is_logbook_client.dart' hide Unreadable;
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart'
    show SenderWritableKind;
import 'package:is_relay/is_relay.dart' show KeepsRawDeliveries;
import 'package:is_relayed_event_vocabulary/is_relayed_event_vocabulary.dart';
import 'package:whatsapp_client/whatsapp_client.dart';

import 'linked_delivery.dart';
import 'linked_event_translator.dart';

/// Writes an entry of [kind] holding [body] as the start of a chain, as
/// [LogbookWriter.write] does when given no previous entry.
typedef WritesEntry = Future<WriteResult> Function(
  SenderWritableKind kind,
  List<int> body,
);

/// The logbook did not take a message's entry, so the client must not take
/// the message as handled: it sends no receipt, and the server hands the
/// message over again at the next login.
final class NotRecorded implements Exception {
  const NotRecorded(this.result);

  final WriteResult result;

  @override
  String toString() => 'not recorded: ${result.runtimeType}';
}

/// Something missing from what was recorded of a message the client then
/// took as handled: an entry, or the copy of its delivery. None names what
/// the message said.
sealed class RecordingGap {
  const RecordingGap();
}

/// The translator can't read [item], the item's position in the message's
/// translations, so it has no entry. Its delivery is kept under
/// [bytesSha256].
final class ItemUnreadable extends RecordingGap {
  const ItemUnreadable(this.item, this.bytesSha256);

  final int item;
  final RelayedEventBytesSha256 bytesSha256;

  @override
  String toString() => 'item $item unreadable, delivery ${bytesSha256.hex}';
}

/// A bug in the translator: [item] names an address or actor on another
/// platform, so nothing of the message is written. Its delivery is kept
/// under [bytesSha256].
final class TranslatorNamedAnotherPlatform extends RecordingGap {
  const TranslatorNamedAnotherPlatform(this.item, this.bytesSha256);

  final int item;
  final RelayedEventBytesSha256 bytesSha256;

  @override
  String toString() =>
      'TRANSLATOR BUG: item $item names another platform, so nothing of '
      'delivery ${bytesSha256.hex} is written';
}

/// A bug in this relay's own encoding of the message as a delivery: it
/// threw an [errorType] before there were bytes to translate or keep, so
/// nothing of the message is written or kept, and only its id is left.
///
/// The message is still taken as handled. Handing it back would end the
/// session on it at every login, holding every later message and every
/// receipt behind it, for a bug that only a new release fixes; its id is
/// enough to ask whoever sent it. Only the type is kept, since an error's
/// text can quote what the message said.
final class DeliveryNotMade extends RecordingGap {
  const DeliveryNotMade(this.errorType);

  final Type errorType;

  @override
  String toString() =>
      'RELAY BUG: encoding the delivery threw $errorType, so nothing of the '
      'message is written or kept';
}

/// A bug in translating or encoding the message's delivery: it threw an
/// [errorType], so nothing of the message is written. Its delivery is kept
/// under [bytesSha256]. Only the type is kept, since an error's text can
/// quote what the message said.
final class TranslationThrew extends RecordingGap {
  const TranslationThrew(this.errorType, this.bytesSha256);

  final Type errorType;
  final RelayedEventBytesSha256 bytesSha256;

  @override
  String toString() =>
      'TRANSLATOR BUG: threw $errorType, so nothing of delivery '
      '${bytesSha256.hex} is written';
}

/// The copy of the delivery under [bytesSha256] wasn't kept: the store
/// threw an [errorType], or took longer than its time limit, which may
/// leave the copy running. Its entries, if any, are written.
final class RawDeliveryNotKept extends RecordingGap {
  const RawDeliveryNotKept(this.bytesSha256, this.errorType);

  final RelayedEventBytesSha256 bytesSha256;
  final Type errorType;

  @override
  String toString() => 'RAW DELIVERY NOT KEPT ${bytesSha256.hex}: $errorType';
}

/// The copy of the delivery under [bytesSha256] wasn't started: [running]
/// copies, as many as are allowed, were still running, as they are when
/// the store has stopped answering.
final class RawStoreBusy extends RecordingGap {
  const RawStoreBusy(this.bytesSha256, this.running);

  final RelayedEventBytesSha256 bytesSha256;
  final int running;

  @override
  String toString() =>
      'RAW DELIVERY NOT KEPT ${bytesSha256.hex}: $running copies still running';
}

/// The `deliver` of a [MessageReceiver]: records each message received as
/// the account at [account], with [write], and returns once every entry is
/// [Written] or [AlreadyRecorded]. A write that isn't throws [NotRecorded],
/// so the message is handed over again.
///
/// A message the translator can't read, translates naming another
/// platform, or throws on, would do the same every time, so it is taken as
/// handled, and [reportGap] is told its id, its part and what is missing.
/// Holding it back instead would stop every later message, and every
/// receipt the server holds behind it, on one that anyone can send.
///
/// Once a message is written, or found to have nothing to write, its
/// delivery is copied with [keep] without waiting: the copy is for checking
/// later, and never delays the message. A copy that fails or runs past
/// [keepWithin] is reported; one that runs past it may still be running,
/// so at most [maxCopiesRunning] are, and past that a copy isn't started
/// and is reported.
///
/// Each entry is made from the message alone, so a message handed over
/// again writes the same entries, and the logbook refuses each as a
/// duplicate of the first.
Future<void> Function(ReceivedMessage message) recordReceived({
  required AccountAddresses account,
  required WritesEntry write,
  required KeepsRawDeliveries keep,
  required void Function(MessageId id, int? part, RecordingGap gap) reportGap,
  TranslatesRelayedEvents translator = const LinkedEventTranslator(),
  Duration keepWithin = const Duration(seconds: 5),
  int maxCopiesRunning = 8,
}) {
  var copiesRunning = 0;
  return (message) async {
    void gap(RecordingGap g) => reportGap(message.id, message.part, g);

    /// Starts copying [event]'s delivery, reporting how it ends.
    void startCopy(RelayedEvent event) {
      final sha = event.bytesSha256;
      if (copiesRunning >= maxCopiesRunning) {
        gap(RawStoreBusy(sha, copiesRunning));
        return;
      }
      copiesRunning++;
      final Future<void> copy;
      try {
        copy = keep.keep(event);
        // Catches an Error too: a store's bug must not hold the message.
      } on Object catch (e) {
        copiesRunning--;
        gap(RawDeliveryNotKept(sha, e.runtimeType));
        return;
      }
      unawaited(
        copy
            .whenComplete(() => copiesRunning--)
            .timeout(keepWithin)
            .then<void>(
              (_) {},
              onError: (Object e) {
                // Off the message's path, an error nothing catches would
                // end the process, and a reporter that throws has nowhere
                // to say so.
                try {
                  gap(RawDeliveryNotKept(sha, e.runtimeType));
                } on Object catch (_) {}
              },
            ),
      );
    }

    final RelayedEvent event;
    try {
      event = RelayedEvent(
        source: whatsAppLinkedSource,
        bytes: LinkedDelivery.of(message, account).encode(),
      );
      // Catches an Error too: a message's fields are a stranger's.
    } on Object catch (e) {
      gap(DeliveryNotMade(e.runtimeType));
      return;
    }
    final sha = event.bytesSha256;
    final found = <RecordingGap>[];
    List<(SenderWritableKind, Uint8List)> entries;
    try {
      final translations = translator.translate(event);
      for (final (item, translation) in translations.items.indexed) {
        if (translation is Unreadable) found.add(ItemUnreadable(item, sha));
      }
      entries = switch (encodeRelayedTranslations(event, translations)) {
        EntriesToWrite(:final entries) => entries,
        TranslationNamesAnotherPlatform(:final item) => () {
          found.add(TranslatorNamedAnotherPlatform(item, sha));
          return const <(SenderWritableKind, Uint8List)>[];
        }(),
      };
      // Catches an Error too: a parser fed a stranger's bytes most often
      // fails with a RangeError or StateError.
    } on Object catch (e) {
      found.add(TranslationThrew(e.runtimeType, sha));
      entries = const [];
    }
    // Reported outside the catch, so a reporter that throws is never taken
    // for a translator bug.
    found.forEach(gap);
    for (final (kind, body) in entries) {
      final result = await write(kind, body);
      switch (result) {
        case Written() || AlreadyRecorded():
          continue;
        case NotTip() || WriteRefused() || WriteFailed() || Unanswered():
          throw NotRecorded(result);
      }
    }
    startCopy(event);
  };
}
