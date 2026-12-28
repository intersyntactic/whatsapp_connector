import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart'
    show AddressInExternalSystem;
import 'package:is_logbook_client/is_logbook_client.dart';
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart' show Kind;
import 'package:is_relay/is_relay.dart' show KeepsRawDeliveries;
import 'package:is_relayed_event_vocabulary/is_relayed_event_vocabulary.dart';
import 'package:is_whatsapp_relay/is_whatsapp_relay.dart';
import 'package:test/test.dart';
import 'package:whatsapp_client/wa_e2e.dart' as e2e;
import 'package:whatsapp_client/whatsapp_client.dart';

import 'support/fixtures.dart';

/// How the stand-in logbook answers a write.
enum _Answer { ok, refusedKind, failed, silent }

/// A logbook writer on a Unix socket: the request
/// `<kind>\n<previous>\n<body>` to the end of the stream, then one line.
final class _Logbook {
  _Logbook._(this._server, this.path, this._dir);

  static Future<_Logbook> start() async {
    final dir = await Directory.systemTemp.createTemp('whatsapp-relay');
    final path = '${dir.path}/w.sock';
    final server = await ServerSocket.bind(
      InternetAddress(path, type: InternetAddressType.unix),
      0,
    );
    final logbook = _Logbook._(server, path, dir);
    server.listen(logbook._serve);
    return logbook;
  }

  final ServerSocket _server;
  final Directory _dir;
  final String path;

  _Answer answer = _Answer.ok;

  /// Each entry the stand-in took, as its kind, previous line and body.
  final entries = <(Kind, String, Uint8List)>[];

  Future<void> _serve(Socket s) async {
    final b = BytesBuilder();
    await s.forEach(b.add);
    final request = b.takeBytes();
    final first = request.indexOf(0x0a);
    final second = request.indexOf(0x0a, first + 1);
    final line = switch (answer) {
      _Answer.ok => 'ok ${ObjectId.of(request).hex}',
      _Answer.refusedKind => 'refused kind whatsapp-linked-event for user 1000',
      _Answer.failed => 'failed disk',
      _Answer.silent => '',
    };
    if (answer == _Answer.ok) {
      entries.add((
        Kind.read(utf8.decode(request.sublist(0, first)))!,
        utf8.decode(request.sublist(first + 1, second)),
        Uint8List.sublistView(request, second + 1),
      ));
    }
    s.write(line.isEmpty ? '' : '$line\n');
    await s.close();
  }

  Future<void> stop() async {
    await _server.close();
    await _dir.delete(recursive: true);
  }
}

void main() {
  late _Logbook logbook;
  setUp(() async => logbook = await _Logbook.start());
  tearDown(() => logbook.stop());

  final gaps = <(MessageId, int?, RecordingGap)>[];
  setUp(gaps.clear);
  late _Store store;
  setUp(() => store = _Store(logbook));
  late RawDeliveryCopies copies;

  Future<void> Function(ReceivedMessage) deliver({
    TranslatesRelayedEvents translator = const LinkedEventTranslator(),
    int maxCopiesRunning = 8,
    Duration keepWithin = const Duration(milliseconds: 200),
  }) => recordReceived(
    account: ours,
    write: LogbookWriter(logbook.path).write,
    copies: copies = RawDeliveryCopies(
      store,
      keepWithin: keepWithin,
      maxRunning: maxCopiesRunning,
    ),
    reportGap: (id, part, gap) => gaps.add((id, part, gap)),
    translator: translator,
  );

  RelayedEventBytesSha256 shaOf(ReceivedMessage message) => RelayedEvent(
    source: whatsAppLinkedSource,
    bytes: recorded(message),
  ).bytesSha256;

  test('a message is kept under its sha256, only after its entry is '
      'written', () async {
    final message = received();
    await deliver()(message);
    final (sha, entriesWhenKept) = store.kept.single;
    expect(sha, shaOf(message));
    expect(entriesWhenKept, 1);
    expect(gaps, isEmpty);
  });

  test('a message whose entry is not written is not kept, since it comes '
      'again', () async {
    logbook.answer = _Answer.failed;
    await expectLater(deliver()(received()), throwsA(isA<NotRecorded>()));
    expect(store.kept, isEmpty);
  });

  test('a store that throws is reported and holds nothing back', () async {
    store.mode = _StoreMode.throws;
    final message = received();
    await deliver()(message);
    expect(logbook.entries, hasLength(1));
    await pumpEventQueue();
    expect(
      gaps.single.$3,
      isA<RawDeliveryNotKept>()
          .having((g) => g.bytesSha256, 'sha', shaOf(message))
          .having((g) => g.errorType, 'type', FileSystemException),
    );
  });

  test('a store that hangs never delays the message, and is reported at its '
      'time limit', () async {
    store.mode = _StoreMode.hangs;
    await deliver()(received()).timeout(const Duration(milliseconds: 100));
    expect(logbook.entries, hasLength(1));
    expect(gaps, isEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(
      gaps.single.$3,
      isA<RawDeliveryNotKept>().having(
        (g) => g.errorType,
        'type',
        TimeoutException,
      ),
    );
  });

  test('a copy whose time runs out while it waits is never started, and is '
      'reported', () async {
    store.mode = _StoreMode.held;
    final record = deliver(maxCopiesRunning: 2);
    for (var n = 0; n < 3; n++) {
      await record(received(id: '3EB0AAAAAAAAAAAAAAA$n'));
    }
    await copies.settled;
    store.release.complete();
    await pumpEventQueue();
    expect(store.started, 2);
    final third = received(id: '3EB0AAAAAAAAAAAAAAA2');
    expect(
      gaps.map((g) => g.$3).whereType<RawStoreBusy>().single,
      isA<RawStoreBusy>()
          .having((g) => g.running, 'running', 2)
          .having((g) => g.bytesSha256, 'sha', shaOf(third)),
    );
  });

  test('a burst past the copies allowed to run is all kept, each in turn, '
      'and settled waits for them', () async {
    store.mode = _StoreMode.held;
    final record = deliver(
      maxCopiesRunning: 2,
      keepWithin: const Duration(seconds: 20),
    );
    for (var n = 0; n < 6; n++) {
      await record(received(id: '3EB0AAAAAAAAAAAAAAA$n'));
    }
    expect(store.started, 2);
    store.release.complete();
    await copies.settled;
    expect(store.kept, hasLength(6));
    expect(store.mostAtOnce, 2);
    expect(gaps, isEmpty);
  });

  test('settled gives up on a store that hangs at the time limit, with every '
      'copy reported', () async {
    store.mode = _StoreMode.hangs;
    await deliver()(received());
    await copies.settled.timeout(const Duration(seconds: 2));
    expect(gaps.single.$3, isA<RawDeliveryNotKept>());
  });

  test('a finished copy frees its place', () async {
    final record = deliver(maxCopiesRunning: 1);
    for (var n = 0; n < 3; n++) {
      await record(received(id: '3EB0AAAAAAAAAAAAAAA$n'));
      await pumpEventQueue();
    }
    expect(store.kept, hasLength(3));
    expect(gaps, isEmpty);
  });

  test('a reporter that throws is never taken for a translator bug', () async {
    final record = recordReceived(
      account: ours,
      write: LogbookWriter(logbook.path).write,
      copies: RawDeliveryCopies(store),
      reportGap: (id, part, gap) => gap is ItemUnreadable
          ? throw StateError('stderr closed')
          : gaps.add((id, part, gap)),
    );
    await expectLater(
      record(received(chat: '123@newsletter')),
      throwsA(isA<StateError>()),
    );
    expect(gaps, isEmpty);
  });

  test('a message it cannot read writes nothing, is taken as handled, and is '
      'reported by id', () async {
    final message = received(chat: '123@newsletter');
    await deliver()(message);
    expect(logbook.entries, isEmpty);
    final (id, part, why) = gaps.single;
    expect(id, MessageId.parse('3EB0AAAAAAAAAAAAAAAA'));
    expect(part, 0);
    expect(
      why,
      isA<ItemUnreadable>()
          .having((w) => w.item, 'item', 0)
          .having((w) => w.bytesSha256, 'sha', shaOf(message)),
    );
    expect(store.kept.single.$1, shaOf(message));
  });

  test('a translation naming another platform writes nothing, is taken as '
      'handled, and is reported with its delivery\'s sha256', () async {
    final message = received();
    await deliver(translator: const _NamesSlack())(message);
    expect(logbook.entries, isEmpty);
    final (id, _, why) = gaps.single;
    expect(id, message.id);
    final sha256 = shaOf(message);
    expect(store.kept.single.$1, sha256);
    expect(
      why,
      isA<TranslatorNamedAnotherPlatform>()
          .having((w) => w.item, 'item', 0)
          .having((w) => w.bytesSha256, 'bytesSha256', sha256),
    );
  });

  for (final type in [
    e2e.ProtocolMessage_Type.HISTORY_SYNC_NOTIFICATION,
    e2e.ProtocolMessage_Type.APP_STATE_SYNC_KEY_SHARE,
    e2e.ProtocolMessage_Type.INITIAL_SECURITY_NOTIFICATION_SETTING_SYNC,
    e2e.ProtocolMessage_Type.PEER_DATA_OPERATION_REQUEST_RESPONSE_MESSAGE,
  ]) {
    test('a $type from the account\'s own phone is taken as handled, with '
        'nothing written or reported, so it holds back no receipt', () async {
      await deliver()(
        received(
          chat: ourLid,
          sender: ourLid,
          fromThisAccount: true,
          message: e2e.Message()
            ..protocolMessage = (e2e.ProtocolMessage()..type = type),
        ),
      );
      expect(logbook.entries, isEmpty);
      expect(gaps, isEmpty);
    });
  }

  test('a translator that throws writes nothing, is taken as handled, and is '
      'reported by the error\'s type alone', () async {
    final message = received();
    await deliver(translator: const _Throws())(message);
    expect(logbook.entries, isEmpty);
    expect(
      gaps.single.$3,
      isA<TranslationThrew>()
          .having((w) => w.errorType, 'type', RangeError)
          .having((w) => w.bytesSha256, 'sha', shaOf(message)),
    );
    expect(store.kept.single.$1, shaOf(message));
  });

  test('a message it reads reports nothing unreadable', () async {
    await deliver()(received());
    expect(gaps, isEmpty);
  });

  test(
    'records a message as one whatsapp-linked-event entry, a chain '
    'start holding its translated event and the sha256 of its delivery',
    () async {
      final message = received();
      await deliver()(message);
      final (kind, previous, body) = logbook.entries.single;
      expect('$kind', 'whatsapp-linked-event');
      expect(previous, '-');
      final translation = switch (RelayedTranslation.read(
        ObjectId.of(Uint8List(1)),
        kind,
        body,
      )) {
        EntryRead(:final value) => value,
        final other => fail('entry did not read: $other'),
      };
      final event = RelayedEvent(
        source: whatsAppLinkedSource,
        bytes: recorded(message),
      );
      expect(translation.source, whatsAppLinkedSource);
      expect(translation.relayedEventBytesSha256, event.bytesSha256);
      final expected = switch (const LinkedEventTranslator()
          .translate(event)
          .items
          .single) {
        Translated(:final event) => event,
        final other => fail('not translated: $other'),
      };
      expect(
        jsonEncode(encodeTranslatedEvent(translation.event)),
        jsonEncode(encodeTranslatedEvent(expected)),
      );
    },
  );

  for (final (name, message) in [
    ('a one-to-one text', received()),
    (
      'a text by phone number alone',
      received(chat: theirPhone, sender: theirPhone),
    ),
    ('a group text', received(chat: groupJid)),
    (
      'a group text mentioning the account',
      received(
        chat: groupJid,
        message: extended('hi', mentions: [ourLid]),
      ),
    ),
    (
      'a quote naming its author',
      received(
        message: extended(
          'agreed',
          quotesId: '3EB0BBBBBBBBBBBBBBBB',
          quotesAuthor: theirLid,
          quotedText: 'shall we?',
        ),
      ),
    ),
    (
      'a group quote of the account',
      received(
        chat: groupJid,
        message: extended(
          'yes',
          quotesId: '3EB0BBBBBBBBBBBBBBBB',
          quotesAuthor: ourLid,
          quotedText: 'ok?',
        ),
      ),
    ),
    (
      'a quote whose author is a phone number',
      received(
        chat: groupJid,
        message: extended(
          'yes',
          quotesId: '3EB0BBBBBBBBBBBBBBBB',
          quotesAuthor: theirPhone,
          quotedText: 'ok?',
        ),
      ),
    ),
    (
      'an edit',
      received(
        message: e2e.Message()
          ..protocolMessage = (e2e.ProtocolMessage()
            ..type = e2e.ProtocolMessage_Type.MESSAGE_EDIT
            ..editedMessage = extended(
              'fixed',
              quotesId: '3EB0BBBBBBBBBBBBBBBB',
              quotesAuthor: theirLid,
              quotedText: 'typo',
            )),
      ),
    ),
  ]) {
    test(
      '$name names only whatsapp-linked, so it is encoded and reads back',
      () {
        final event = RelayedEvent(
          source: whatsAppLinkedSource,
          bytes: recorded(message),
        );
        final entries = switch (encodeRelayedTranslations(
          event,
          const LinkedEventTranslator().translate(event),
        )) {
          EntriesToWrite(:final entries) => entries,
          TranslationNamesAnotherPlatform(:final item) => fail(
            'item $item names another platform',
          ),
        };
        expect(entries, isNotEmpty);
        for (final (kind, body) in entries) {
          expect(
            RelayedTranslation.read(ObjectId.of(body), kind, body),
            isA<EntryRead>(),
          );
        }
      },
    );
  }

  test('a delivery names the same event identities on every path in: '
      'first, handed over again, and after other messages', () {
    const translator = LinkedEventTranslator();
    Translations translate(ReceivedMessage m) => translator.translate(
      RelayedEvent(source: whatsAppLinkedSource, bytes: recorded(m)),
    );
    final message = received(chat: theirPhone, sender: theirPhone);
    final first = translate(message);
    translate(
      received(
        id: '3EB0AAAAAAAAAAAAAAA1',
        chat: theirPhone,
        chatInOtherForm: theirLid,
        sender: theirPhone,
        senderInOtherForm: theirLid,
      ),
    );
    expect(compareEventIdentities(first, translate(message)), isEmpty);
    expect(
      compareEventIdentities(
        first,
        translate(received(chat: theirPhone, sender: theirPhone)),
      ),
      isEmpty,
    );
  });

  for (final (name, answer) in [
    ('refuses the kind', _Answer.refusedKind),
    ('fails', _Answer.failed),
    ('answers nothing', _Answer.silent),
  ]) {
    test('throws when the logbook $name, so the message is not taken as '
        'handled', () async {
      logbook.answer = answer;
      await expectLater(deliver()(received()), throwsA(isA<NotRecorded>()));
    });
  }

  test('a message handed over again records the same entry, even after '
      'another message paired its phone number with a LID', () async {
    final record = deliver();
    final byPhoneAlone = received(
      id: '3EB0AAAAAAAAAAAAAAA2',
      chat: theirPhone,
      sender: theirPhone,
    );
    await record(byPhoneAlone);
    await record(
      received(
        id: '3EB0AAAAAAAAAAAAAAA1',
        chat: theirPhone,
        chatInOtherForm: theirLid,
        sender: theirPhone,
        senderInOtherForm: theirLid,
      ),
    );
    await record(byPhoneAlone);
    expect(logbook.entries, hasLength(3));
    expect(logbook.entries.last.$3, logbook.entries.first.$3);
  });
}

/// The real translation, moved to a Slack address: a translator bug.
final class _NamesSlack implements TranslatesRelayedEvents {
  const _NamesSlack();

  @override
  RelayedEventSource get source => whatsAppLinkedSource;

  @override
  Translations translate(RelayedEvent event) =>
      switch (const LinkedEventTranslator().translate(event).items.single) {
        Translated(event: final MessageSaid said) => Translations.one(
          Translated(
            MessageSaid(
              addressInExternalSystem: AddressInExternalSystem.parse(
                'slack:C0123456789',
              )!,
              containingAddress: said.containingAddress,
              addressedTo: said.addressedTo,
              postEndpoint: said.postEndpoint,
              key: said.key,
              node: said.node,
              conversationKind: said.conversationKind,
              forTheAgent: said.forTheAgent,
              byAPerson: said.byAPerson,
            ),
          ),
        ),
        final other => throw StateError('not said: $other'),
      };
}

/// A translator with a bug that throws on every delivery.
final class _Throws implements TranslatesRelayedEvents {
  const _Throws();

  @override
  RelayedEventSource get source => whatsAppLinkedSource;

  @override
  Translations translate(RelayedEvent event) =>
      throw RangeError('a parser read past the end');
}

enum _StoreMode { keeps, held, throws, hangs }

/// A raw store that notes each sha256 it keeps, with how many entries the
/// logbook held then.
final class _Store implements KeepsRawDeliveries {
  _Store(this._logbook);

  final _Logbook _logbook;
  _StoreMode mode = _StoreMode.keeps;
  final kept = <(RelayedEventBytesSha256, int)>[];
  var started = 0;
  var mostAtOnce = 0;
  var _now = 0;

  /// Lets the copies held in [_StoreMode.held] finish.
  final release = Completer<void>();

  @override
  Future<void> keep(RelayedEvent event) async {
    started++;
    switch (mode) {
      case _StoreMode.keeps:
        kept.add((event.bytesSha256, _logbook.entries.length));
      case _StoreMode.held:
        _now++;
        if (_now > mostAtOnce) mostAtOnce = _now;
        await release.future;
        _now--;
        kept.add((event.bytesSha256, _logbook.entries.length));
      case _StoreMode.throws:
        throw const FileSystemException('disk full');
      case _StoreMode.hangs:
        await Completer<void>().future;
    }
  }
}
