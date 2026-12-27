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

/// Why something a message held was taken as handled without an entry.
/// Each names the item, and never what the message said.
sealed class NotKept {
  const NotKept(this.item);

  /// The item's position in the message's translations.
  final int item;
}

/// The translator can't read the item.
final class ItemUnreadable extends NotKept {
  const ItemUnreadable(super.item);

  @override
  String toString() => 'item $item unreadable';
}

/// A bug in the translator: the item names an address or actor on another
/// platform, so nothing of the message is written. Its delivery is named by
/// [bytesSha256], so it can be matched to a kept copy.
final class TranslatorNamedAnotherPlatform extends NotKept {
  const TranslatorNamedAnotherPlatform(super.item, this.bytesSha256);

  final RelayedEventBytesSha256 bytesSha256;

  @override
  String toString() =>
      'TRANSLATOR BUG: item $item names another platform, so nothing of '
      'delivery ${bytesSha256.hex} is written';
}

/// The `deliver` of a [MessageReceiver]: records each message received as
/// the account at [account], with [write], and returns only once every
/// entry is [Written] or [AlreadyRecorded]. A write that isn't throws
/// [NotRecorded], so the message is handed over again.
///
/// A message the translator can't read, or translates naming another
/// platform, would translate the same every time, so it is taken as handled
/// and [reportNotKept] is told its id, its part and why. Holding it back
/// instead would stop every later message behind one that anyone can send.
///
/// Each entry is made from the message alone, so a message handed over
/// again writes the same entries, and the logbook refuses each as a
/// duplicate of the first.
Future<void> Function(ReceivedMessage message) recordReceived({
  required AccountAddresses account,
  required WritesEntry write,
  required void Function(MessageId id, int? part, NotKept why) reportNotKept,
  TranslatesRelayedEvents translator = const LinkedEventTranslator(),
}) {
  return (message) async {
    final event = RelayedEvent(
      source: whatsAppLinkedSource,
      bytes: LinkedDelivery.of(message, account).encode(),
    );
    final translations = translator.translate(event);
    for (final (item, translation) in translations.items.indexed) {
      if (translation is Unreadable) {
        reportNotKept(message.id, message.part, ItemUnreadable(item));
      }
    }
    final entries = switch (encodeRelayedTranslations(event, translations)) {
      EntriesToWrite(:final entries) => entries,
      TranslationNamesAnotherPlatform(:final item) => () {
        reportNotKept(
          message.id,
          message.part,
          TranslatorNamedAnotherPlatform(item, event.bytesSha256),
        );
        return const <(SenderWritableKind, Uint8List)>[];
      }(),
    };
    for (final (kind, body) in entries) {
      final result = await write(kind, body);
      switch (result) {
        case Written() || AlreadyRecorded():
          continue;
        case NotTip() || WriteRefused() || WriteFailed() || Unanswered():
          throw NotRecorded(result);
      }
    }
  };
}
