import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_logbook_client/is_logbook_client.dart';
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart'
    show SenderWritableKind;
import 'package:is_whatsapp_relay/is_whatsapp_relay.dart';
import 'package:test/test.dart';
import 'package:whatsapp_client/whatsapp_client.dart';

/// `<stream:error code=…><conflict type=…/></stream:error>`, as WhatsApp
/// ends a stream.
Node streamError({String? code, String? conflict}) => Node(
  'stream:error',
  attributes: {
    'code': ?switch (code) {
      final c? => TextValue(c),
      null => null,
    },
  },
  content: conflict == null
      ? null
      : ChildrenContent([
          Node('conflict', attributes: {'type': TextValue(conflict)}),
        ]),
);

final at = DateTime.utc(2026, 12, 23, 11, 40);

LinkedDisconnection of(ConnectionEnd end, {bool sessionEnded = true}) =>
    LinkedDisconnection.of(end, at: at, sessionEnded: sessionEnded);

void main() {
  final replacedNode = streamError(code: '440', conflict: 'replaced');

  for (final (end, ending, code, node)
      in <(ConnectionEnd, LinkedEnding, int?, Node?)>[
        (
          StreamReplacedEnd(replacedNode),
          LinkedEnding.replaced,
          null,
          replacedNode,
        ),
        (
          DeviceRemovedEnd(
            streamError(code: '401', conflict: 'device_removed'),
          ),
          LinkedEnding.deviceRemoved,
          null,
          streamError(code: '401', conflict: 'device_removed'),
        ),
        (
          StreamErrorEnd(503, streamError(code: '503')),
          LinkedEnding.streamError,
          503,
          streamError(code: '503'),
        ),
        (const SocketClosedEnd(1006), LinkedEnding.socketClosed, 1006, null),
        (
          const SocketFailedEnd(SocketException('connection reset')),
          LinkedEnding.socketFailed,
          null,
          null,
        ),
        (const PingsUnansweredEnd(), LinkedEnding.pingsUnanswered, null, null),
        (
          const UnreadableFrameEnd(FormatException('bad frame')),
          LinkedEnding.unreadableFrame,
          null,
          null,
        ),
        (
          const SendFailedEnd(SocketException('broken pipe')),
          LinkedEnding.sendFailed,
          null,
          null,
        ),
      ]) {
    test('${ending.wire} is recorded with its code and stanza, and reads '
        'back as it was recorded', () {
      final bytes = of(end).encode();
      final read = LinkedDisconnection.decode(bytes);
      expect(read.ending, ending);
      expect(read.code, code);
      expect(read.at, at);
      expect(read.sessionEnded, isTrue);
      expect(read.description, '$end');
      expect(switch (read.node) {
        final n? => '${decodeBinaryNode(n)}',
        null => null,
      }, node?.toString());
      expect(read.encode(), bytes);
    });
  }

  test('a connection that ends and connects again says so', () {
    final read = LinkedDisconnection.decode(
      of(const PingsUnansweredEnd(), sessionEnded: false).encode(),
    );
    expect(read.sessionEnded, isFalse);
  });

  test('two endings alike but for their time are two entries', () {
    final first = of(const SocketClosedEnd(1006)).encode();
    final later = LinkedDisconnection.of(
      const SocketClosedEnd(1006),
      at: at.add(const Duration(minutes: 1)),
      sessionEnded: true,
    ).encode();
    expect(later, isNot(first));
  });

  test(
    'records the ending as one whatsapp-linked-disconnected entry',
    () async {
      final written = <(SenderWritableKind, List<int>)>[];
      final result = await recordDisconnection(
        of(StreamReplacedEnd(replacedNode)),
        write: (kind, body) async {
          written.add((kind, body));
          return Written(ObjectId.of(Uint8List.fromList(body)));
        },
      );
      expect(result, isA<Written>());
      final (kind, body) = written.single;
      expect('$kind', 'whatsapp-linked-disconnected');
      expect(
        LinkedDisconnection.decode(Uint8List.fromList(body)).ending,
        LinkedEnding.replaced,
      );
    },
  );

  for (final (name, field, value) in [
    ('an ending it does not know', 'ending', 'unplugged'),
    ('a time that is not one', 'at', 'yesterday'),
    ('a stanza that is not base64', 'node', 'not base64!'),
  ]) {
    test('refuses $name', () {
      final json = jsonDecode(
        utf8.decode(of(StreamReplacedEnd(replacedNode)).encode()),
      ) as Map<String, Object?>; // cast-ok: the test's own encoding
      expect(
        () => LinkedDisconnection.decode(
          utf8.encode(jsonEncode({...json, field: value})),
        ),
        throwsFormatException,
      );
    });
  }
}
