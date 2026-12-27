/// How the session records each message whatsapp_client hands over: one
/// `whatsapp-linked-event` entry per translated event, each the start of a
/// chain of its own, written before the client may take the message as
/// handled.
library;

import 'dart:async';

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

/// The translator named an address or actor on another platform at [item],
/// so nothing of the message is written. The same message always translates
/// the same way, so the message is left unhandled on the server until the
/// translator is fixed.
final class TranslatorNamedAnotherPlatform implements Exception {
  const TranslatorNamedAnotherPlatform(this.item);

  final int item;

  @override
  String toString() =>
      'TRANSLATOR BUG: item $item names another platform, '
      'so nothing of the message is written';
}

/// The `deliver` of a [MessageReceiver]: records each message received as
/// the account at [account], with [write], and returns only once every
/// entry is [Written] or [AlreadyRecorded]. A write that isn't throws
/// [NotRecorded]; a translation naming another platform throws
/// [TranslatorNamedAnotherPlatform] before anything is written.
///
/// A message with an item the translator can't read is still taken as
/// handled, since it would read the same every time; [reportUnreadable] is
/// told the message's id, its part and the item, and nothing of what it
/// said.
///
/// Each entry is made from the message alone, so a message handed over
/// again writes the same entries, and the logbook refuses each as a
/// duplicate of the first.
Future<void> Function(ReceivedMessage message) recordReceived({
  required AccountAddresses account,
  required WritesEntry write,
  required void Function(MessageId id, int? part, int item) reportUnreadable,
}) {
  return (message) async {
    final event = RelayedEvent(
      source: whatsAppLinkedSource,
      bytes: LinkedDelivery.of(message, account).encode(),
    );
    final translations = const LinkedEventTranslator().translate(event);
    for (final (item, translation) in translations.items.indexed) {
      if (translation is Unreadable) {
        reportUnreadable(message.id, message.part, item);
      }
    }
    final entries = switch (encodeRelayedTranslations(event, translations)) {
      EntriesToWrite(:final entries) => entries,
      TranslationNamesAnotherPlatform(:final item) =>
        throw TranslatorNamedAnotherPlatform(item),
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
