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

/// A bug in making, translating or encoding the message's delivery: it
/// threw an [errorType], so nothing of the message is written. Its delivery
/// is kept under [bytesSha256], or null when the delivery itself couldn't
/// be made. Only the type is kept, since an error's text can quote what the
/// message said.
final class TranslationThrew extends RecordingGap {
  const TranslationThrew(this.errorType, this.bytesSha256);

  final Type errorType;
  final RelayedEventBytesSha256? bytesSha256;

  @override
  String toString() =>
      'TRANSLATOR BUG: threw $errorType, so nothing of '
      '${switch (bytesSha256) {
        final sha? => 'delivery ${sha.hex}',
        null => 'the message, whose delivery could not be made,',
      }} is written';
}

/// The copy of the delivery under [bytesSha256] wasn't kept: the store
/// threw an [errorType], or took longer than its time limit. Its entries,
/// if any, are written.
final class RawDeliveryNotKept extends RecordingGap {
  const RawDeliveryNotKept(this.bytesSha256, this.errorType);

  final RelayedEventBytesSha256 bytesSha256;
  final Type errorType;

  @override
  String toString() => 'RAW DELIVERY NOT KEPT ${bytesSha256.hex}: $errorType';
}

/// The `deliver` of a [MessageReceiver]: records each message received as
/// the account at [account], with [write], then keeps its delivery with
/// [keep], and returns only once every entry is [Written] or
/// [AlreadyRecorded]. A write that isn't throws [NotRecorded], so the
/// message is handed over again, and is kept then.
///
/// A message the translator can't read, translates naming another
/// platform, or throws on, would do the same every time, so it is kept and
/// taken as handled, and [reportGap] is told its id, its part and what is
/// missing. Holding it back instead would stop every later message, and
/// every receipt the server holds behind it, on one that anyone can send.
///
/// A copy that fails or takes longer than [keepWithin] is reported and
/// never holds the message back: the copy is for checking later, and the
/// entries are what count.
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
}) {
  return (message) async {
    void gap(RecordingGap g) => reportGap(message.id, message.part, g);

    Future<void> kept(RelayedEvent event) async {
      try {
        await keep.keep(event).timeout(keepWithin);
        // Catches an Error too: a store's bug must not hold the message.
      } on Object catch (e) {
        gap(RawDeliveryNotKept(event.bytesSha256, e.runtimeType));
      }
    }

    final RelayedEvent event;
    try {
      event = RelayedEvent(
        source: whatsAppLinkedSource,
        bytes: LinkedDelivery.of(message, account).encode(),
      );
      // Catches an Error too: a message's fields are a stranger's.
    } on Object catch (e) {
      gap(TranslationThrew(e.runtimeType, null));
      return;
    }
    final sha = event.bytesSha256;
    final List<(SenderWritableKind, Uint8List)> entries;
    try {
      final translations = translator.translate(event);
      for (final (item, translation) in translations.items.indexed) {
        if (translation is Unreadable) gap(ItemUnreadable(item, sha));
      }
      entries = switch (encodeRelayedTranslations(event, translations)) {
        EntriesToWrite(:final entries) => entries,
        TranslationNamesAnotherPlatform(:final item) => () {
          gap(TranslatorNamedAnotherPlatform(item, sha));
          return const <(SenderWritableKind, Uint8List)>[];
        }(),
      };
      // Catches an Error too: a parser fed a stranger's bytes most often
      // fails with a RangeError or StateError.
    } on Object catch (e) {
      gap(TranslationThrew(e.runtimeType, sha));
      await kept(event);
      return;
    }
    for (final (kind, body) in entries) {
      final result = await write(kind, body);
      switch (result) {
        case Written() || AlreadyRecorded():
          continue;
        case NotTip() || WriteRefused() || WriteFailed() || Unanswered():
          throw NotRecorded(result);
      }
    }
    await kept(event);
  };
}
