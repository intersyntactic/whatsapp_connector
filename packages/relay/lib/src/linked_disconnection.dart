/// What the relay records each time its connection to WhatsApp ends: one
/// `whatsapp-linked-disconnected` entry, saying how it ended, whether the
/// relay then connects again or stops, and the stanza WhatsApp ended it
/// with when there was one.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:checked_json/checked_json.dart';
import 'package:is_logbook_client/is_logbook_client.dart';
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart'
    show Kind, SenderWritableKind;
import 'package:whatsapp_client/whatsapp_client.dart';

import 'record_received.dart' show WritesEntry;

/// The kind of every entry [LinkedDisconnection] makes.
final SenderWritableKind whatsAppLinkedDisconnectedKind = Kind.parse(
  'whatsapp-linked-disconnected',
)!;

/// How a connection ended, one for each [ConnectionEnd].
enum LinkedEnding {
  /// Another login with this device's keys took over (stream error 440).
  replaced('replaced'),

  /// The phone unlinked this device (stream error 401).
  deviceRemoved('device-removed'),

  /// WhatsApp ended the stream with any other stream error.
  streamError('stream-error'),

  /// The websocket closed with no stream error.
  socketClosed('socket-closed'),

  /// Reading the socket failed.
  socketFailed('socket-failed'),

  /// WhatsApp answered no keep-alive ping for too long.
  pingsUnanswered('pings-unanswered'),

  /// A frame could not be decrypted or decoded.
  unreadableFrame('unreadable-frame'),

  /// A frame could not be encrypted or written.
  sendFailed('send-failed');

  const LinkedEnding(this.wire);

  final String wire;

  static LinkedEnding? parse(String s) {
    for (final ending in values) {
      if (ending.wire == s) return ending;
    }
    return null;
  }
}

/// One ending of the relay's connection to WhatsApp.
final class LinkedDisconnection {
  const LinkedDisconnection._({
    required this.at,
    required this.ending,
    required this.sessionEnded,
    required this.description,
    required this.code,
    required this.node,
  });

  /// [end], seen at [at]. [sessionEnded] is true when the relay stops after
  /// it, false when it connects again.
  factory LinkedDisconnection.of(
    ConnectionEnd end, {
    required DateTime at,
    required bool sessionEnded,
  }) {
    final (ending, code, node) = switch (end) {
      StreamReplacedEnd(:final node) => (LinkedEnding.replaced, null, node),
      DeviceRemovedEnd(:final node) => (LinkedEnding.deviceRemoved, null, node),
      StreamErrorEnd(:final code, :final node) => (
        LinkedEnding.streamError,
        code,
        node,
      ),
      SocketClosedEnd(:final closeCode) => (
        LinkedEnding.socketClosed,
        closeCode,
        null,
      ),
      SocketFailedEnd() => (LinkedEnding.socketFailed, null, null),
      PingsUnansweredEnd() => (LinkedEnding.pingsUnanswered, null, null),
      UnreadableFrameEnd() => (LinkedEnding.unreadableFrame, null, null),
      SendFailedEnd() => (LinkedEnding.sendFailed, null, null),
    };
    return LinkedDisconnection._(
      at: at.toUtc(),
      ending: ending,
      sessionEnded: sessionEnded,
      description: replaceNonInterchangeCharacters('$end'),
      code: code,
      node: node == null ? null : encodeBinaryNode(node),
    );
  }

  /// [bytes] as a disconnection, read strictly: a field missing, of the
  /// wrong type or malformed is a [FormatException].
  factory LinkedDisconnection.decode(Uint8List bytes) {
    final json = JsonObject.decode(utf8.decode(bytes));
    return LinkedDisconnection._(
      at:
          DateTime.tryParse(json.string('at'))?.toUtc() ??
          (throw JsonFieldException.at(
            json.path.named('at'),
            const WantedPhrase('a time'),
          )),
      ending:
          LinkedEnding.parse(json.string('ending')) ??
          (throw JsonFieldException.at(
            json.path.named('ending'),
            const WantedPhrase('an ending'),
          )),
      sessionEnded: json.boolean('sessionEnded'),
      description: json.string('description'),
      code: json.integerOrNull('code'),
      node: switch (json.stringOrNull('node')) {
        final s? => _base64(s, json.path.named('node')),
        null => null,
      },
    );
  }

  /// When the relay saw the connection end, which also keeps two endings
  /// alike in every other way two entries.
  final DateTime at;

  final LinkedEnding ending;

  /// Whether the relay stopped after this ending rather than connecting
  /// again.
  final bool sessionEnded;

  /// The ending in words, as whatsapp_client gives it.
  final String description;

  /// The stream error's code, or the websocket's close code; null when the
  /// ending has neither.
  final int? code;

  /// The stanza WhatsApp ended the stream with, as WhatsApp's binary XML
  /// ([decodeBinaryNode] reads it back); null when the socket went away
  /// with no stanza.
  final Uint8List? node;

  /// The disconnection as the bytes an entry holds.
  Uint8List encode() => utf8.encode(
    jsonEncode(
      JsonObject.of({
        'at': at.toIso8601String(),
        'ending': ending.wire,
        'sessionEnded': sessionEnded,
        'description': description,
        'code': ?code,
        'node': ?switch (node) {
          final n? => base64.encode(n),
          null => null,
        },
      }),
    ),
  );
}

Uint8List _base64(String s, FieldPath at) {
  try {
    return base64.decode(s);
  } on FormatException {
    throw JsonFieldException.at(at, const WantedPhrase('base64'));
  }
}

/// Records [disconnection] with [write], answering what the logbook said.
Future<WriteResult> recordDisconnection(
  LinkedDisconnection disconnection, {
  required WritesEntry write,
}) => write(whatsAppLinkedDisconnectedKind, disconnection.encode());
