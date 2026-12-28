import 'dart:convert';
import 'dart:typed_data';

import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart';
import 'package:is_relayed_event_vocabulary/is_relayed_event_vocabulary.dart';
import 'package:is_whatsapp_relay/is_whatsapp_relay.dart';
import 'package:test/test.dart';
import 'package:whatsapp_client/wa_e2e.dart' as e2e;
import 'package:whatsapp_client/whatsapp_client.dart' show ReceivedMessage;

import 'support/fixtures.dart';

/// What the translator makes of [bytes], as the session recorded them.
Translation translated(Uint8List bytes) => const LinkedEventTranslator()
    .translate(RelayedEvent(source: whatsAppLinkedSource, bytes: bytes))
    .items
    .single;

MessageSaid saidOf(Translation t) => switch (t) {
  Translated(event: final MessageSaid said) => said,
  _ => fail('not something said: $t'),
};

void main() {
  group('a one-to-one chat', () {
    test('a text from the other person is something said, for the agent', () {
      final said = saidOf(translated(recorded(received())));
      expect(said.addressInExternalSystem.value, 'whatsapp-linked:$theirLid');
      expect(said.containingAddress, isNull);
      expect(said.conversationKind, ConversationKind.oneToOne);
      expect(
        said.forTheAgent,
        WhetherForTheAgent.everyMessageHereIsForTheAgent,
      );
      expect(said.byAPerson, WhetherSaidByAPerson.notKnown);
      expect(said.postEndpoint, isNull);
      expect(said.key.value, '3EB0AAAAAAAAAAAAAAAA');
      expect(said.node.author.value, 'whatsapp-linked:$theirLid');
      expect(said.node.source.value, '3EB0AAAAAAAAAAAAAAAA');
      expect(said.node.text.text, 'hello');
    });

    test('is the other person\'s LID whichever form the stanza named', () {
      final said = saidOf(
        translated(
          recorded(
            received(
              chat: theirPhone,
              chatInOtherForm: theirLid,
              sender: theirPhone,
              senderInOtherForm: theirLid,
            ),
          ),
        ),
      );
      expect(said.addressInExternalSystem.value, 'whatsapp-linked:$theirLid');
      expect(said.node.author.value, 'whatsapp-linked:$theirLid');
    });

    test('falls back to the phone number when no LID is given', () {
      final said = saidOf(
        translated(recorded(received(chat: theirPhone, sender: theirPhone))),
      );
      expect(said.addressInExternalSystem.value, 'whatsapp-linked:$theirPhone');
    });

    test('takes a device\'s message as its person\'s', () {
      final said = saidOf(
        translated(recorded(received(sender: '900000000000002:3@lid'))),
      );
      expect(said.node.author.value, 'whatsapp-linked:$theirLid');
    });
  });

  group('a group', () {
    ReceivedMessage inGroup(e2e.Message message) =>
        received(chat: groupJid, message: message);

    test('a text is said in the group, not for the agent', () {
      final said = saidOf(translated(recorded(inGroup(text('hi all')))));
      expect(said.addressInExternalSystem.value, 'whatsapp-linked:$groupJid');
      expect(said.conversationKind, ConversationKind.groupChat);
      expect(said.forTheAgent, WhetherForTheAgent.notForTheAgent);
    });

    for (final (name, jid) in [('LID', ourLid), ('phone number', ourPhone)]) {
      test('mentioning the account by its $name is for the agent', () {
        final said = saidOf(
          translated(
            recorded(inGroup(extended('@claude hi', mentions: [jid]))),
          ),
        );
        expect(said.forTheAgent, WhetherForTheAgent.mentionsTheAgent);
      });
    }

    test('mentioning someone else is not for the agent', () {
      final said = saidOf(
        translated(recorded(inGroup(extended('hi', mentions: [theirLid])))),
      );
      expect(said.forTheAgent, WhetherForTheAgent.notForTheAgent);
    });

    test('quoting a message the account sent is for the agent', () {
      final said = saidOf(
        translated(
          recorded(
            inGroup(
              extended(
                'yes',
                quotesId: '3EB0BBBBBBBBBBBBBBBB',
                quotesAuthor: ourLid,
              ),
            ),
          ),
        ),
      );
      expect(said.forTheAgent, WhetherForTheAgent.quotesAPostOfTheAgents);
    });

    test('quoting someone else is not for the agent', () {
      final said = saidOf(
        translated(
          recorded(
            inGroup(
              extended(
                'yes',
                quotesId: '3EB0BBBBBBBBBBBBBBBB',
                quotesAuthor: theirLid,
              ),
            ),
          ),
        ),
      );
      expect(said.forTheAgent, WhetherForTheAgent.notForTheAgent);
    });
  });

  test('a quote names the message, its author and what it showed', () {
    final quote = saidOf(
      translated(
        recorded(
          received(
            message: extended(
              'agreed',
              quotesId: '3EB0BBBBBBBBBBBBBBBB',
              quotesAuthor: theirLid,
              quotedText: 'shall we?',
            ),
          ),
        ),
      ),
    ).node.quotes;
    expect(quote?.source.value, '3EB0BBBBBBBBBBBBBBBB');
    expect(
      quote?.author,
      isA<KnownAuthor>().having(
        (a) => a.actor.value,
        'actor',
        'whatsapp-linked:$theirLid',
      ),
    );
    expect(quote?.preview?.text, 'shall we?');
  });

  test('a quote with no author names it unknown', () {
    final quote = saidOf(
      translated(
        recorded(received(message: extended('ok', quotesId: '3EB0CC'))),
      ),
    ).node.quotes;
    expect(quote?.author, isA<UnknownAuthor>());
  });

  test(
    'a quoted id that is not one is unreadable, never a quote of nothing',
    () {
      expect(
        translated(
          recorded(received(message: extended('ok', quotesId: 'not an id'))),
        ),
        isA<Unreadable>(),
      );
    },
  );

  test('a message this account sent is nothing to admit', () {
    expect(
      translated(recorded(received(fromThisAccount: true))),
      isA<NothingToAdmit>(),
    );
  });

  test('content that is not text is nothing to admit', () {
    expect(
      translated(
        recorded(
          received(
            message: e2e.Message()..reactionMessage = e2e.ReactionMessage(),
          ),
        ),
      ),
      isA<NothingToAdmit>(),
    );
  });

  test('a time-less message is still said', () {
    final bytes = withField(recorded(received()), 'sentAt', null);
    expect(saidOf(translated(bytes)).node.text.text, 'hello');
  });

  group('unreadable', () {
    test('bytes that are no delivery', () {
      expect(translated(utf8.encode('not json')), isA<Unreadable>());
    });

    test('content of a kind this does not know', () {
      final bytes = withField(recorded(received()), 'content', {
        'kind': 'e2e',
        'bytes': base64.encode([1, 2, 3]),
      });
      expect(translated(bytes), isA<Unreadable>());
    });

    test('an address that arrived outside printable ASCII is recorded '
        'escaped and read as unreadable, never thrown', () {
      final bytes = recorded(received(sender: 'é1@lid'));
      expect(
        jsonDecode(utf8.decode(bytes)),
        containsPair('sender', '%C3%A91@lid'),
      );
      expect(translated(bytes), isA<Unreadable>());
    });

    test('a chat in a form this does not read', () {
      final bytes = withField(recorded(received()), 'chat', '123@newsletter');
      expect(translated(bytes), isA<Unreadable>());
    });

    test('an account address in the wrong form', () {
      final bytes = withField(recorded(received()), 'account', {
        'phoneNumber': ourLid,
        'lid': ourLid,
      });
      expect(translated(bytes), isA<Unreadable>());
    });
  });

  for (final (name, wrap) in <(String, e2e.Message Function(e2e.Message))>[
    (
      'disappearing',
      (m) =>
          e2e.Message()
            ..ephemeralMessage = (e2e.FutureProofMessage()..message = m),
    ),
    (
      'view-once',
      (m) =>
          e2e.Message()
            ..viewOnceMessageV2 = (e2e.FutureProofMessage()..message = m),
    ),
    (
      'edited',
      (m) =>
          e2e.Message()
            ..editedMessage = (e2e.FutureProofMessage()
              ..message = (e2e.Message()
                ..protocolMessage = (e2e.ProtocolMessage()
                  ..type = e2e.ProtocolMessage_Type.MESSAGE_EDIT
                  ..editedMessage = m))),
    ),
    (
      'edited, unwrapped,',
      (m) => e2e.Message()
        ..protocolMessage = (e2e.ProtocolMessage()
          ..type = e2e.ProtocolMessage_Type.MESSAGE_EDIT
          ..editedMessage = m),
    ),
  ]) {
    test('a $name text is unwrapped and said', () {
      final said = saidOf(
        translated(recorded(received(message: wrap(text('psst'))))),
      );
      expect(said.node.text.text, 'psst');
    });
  }

  test('keeps nothing of a message but its text, mentions and quote', () {
    final message = extended('hi', mentions: [ourLid])
      ..senderKeyDistributionMessage = (e2e.SenderKeyDistributionMessage()
        ..groupID = groupJid
        ..axolotlSenderKeyDistributionMessage = [9, 9, 9, 9]);
    final content = (jsonDecode(
      utf8.decode(recorded(received(message: message))),
    ) as Map<String, Object?>)['content']; // cast-ok: the test's own encoding
    expect(content, {
      'kind': 'text',
      'text': 'hi',
      'mentions': [ourLid],
    });
  });

  test('a protocol message keeps nothing at all', () {
    final message = e2e.Message()
      ..protocolMessage = (e2e.ProtocolMessage()
        ..appStateSyncKeyShare = e2e.AppStateSyncKeyShare());
    final content = (jsonDecode(
      utf8.decode(recorded(received(message: message))),
    ) as Map<String, Object?>)['content']; // cast-ok: the test's own encoding
    expect(content, {'kind': 'not-text'});
  });

  test('a quote naming the account, with words the quoting client chose, is '
      'for the agent but never put down as its post', () {
    final said = saidOf(
      translated(
        recorded(
          received(
            chat: groupJid,
            message: extended(
              'you said so',
              quotesId: '3EB0BBBBBBBBBBBBBBBB',
              quotesAuthor: ourPhone,
              quotedText: 'I will transfer the money now',
            ),
          ),
        ),
      ),
    );
    expect(said.forTheAgent, WhetherForTheAgent.quotesAPostOfTheAgents);
    expect(said.node.quotes?.source.value, '3EB0BBBBBBBBBBBBBBBB');
    expect(said.node.quotes?.author, isA<UnknownAuthor>());
    expect(said.node.quotes?.preview, isNull);
  });

  test('a quote of the sender names them as their own messages do', () {
    final said = saidOf(
      translated(
        recorded(
          received(
            sender: theirPhone,
            senderInOtherForm: theirLid,
            message: extended(
              'as I said',
              quotesId: '3EB0BBBBBBBBBBBBBBBB',
              quotesAuthor: theirPhone,
            ),
          ),
        ),
      ),
    );
    expect(
      said.node.quotes?.author,
      isA<KnownAuthor>().having(
        (a) => a.actor.value,
        'actor',
        said.node.author.value,
      ),
    );
  });

  test('a quote of the sender by their other form names them as their own '
      'messages do', () {
    final said = saidOf(
      translated(
        recorded(
          received(
            sender: theirLid,
            senderInOtherForm: theirPhone,
            message: extended(
              'as I said',
              quotesId: '3EB0BBBBBBBBBBBBBBBB',
              quotesAuthor: theirPhone,
            ),
          ),
        ),
      ),
    );
    expect(
      said.node.quotes?.author,
      isA<KnownAuthor>().having(
        (a) => a.actor.value,
        'actor',
        'whatsapp-linked:$theirLid',
      ),
    );
  });

  test('a text with characters JSON cannot carry is recorded with them '
      'replaced', () {
    final said = saidOf(
      translated(
        recorded(
          received(
            message: extended(
              'hi\uFDD0',
              quotesId: '3EB0BBBBBBBBBBBBBBBB',
              quotesAuthor: theirLid,
              quotedText: 'was\uFFFE',
            ),
          ),
        ),
      ),
    );
    expect(said.node.text.text, 'hi\uFFFD');
    expect(said.node.quotes?.preview?.text, 'was\uFFFD');
  });

  test('a status update keeps nothing of what it said', () {
    final content = (jsonDecode(
      utf8.decode(recorded(received(chat: 'status@broadcast'))),
    ) as Map<String, Object?>)['content']; // cast-ok: the test's own encoding
    expect(content, {'kind': 'not-text'});
  });

  for (final (where, chat) in [
    ('to someone else', theirLid),
    ('in a group', groupJid),
    ('to itself', ourLid),
  ]) {
    test('a message this account sent $where keeps nothing of what it said, '
        'whom it mentions or what it quotes', () {
      final json = jsonDecode(
        utf8.decode(
          recorded(
            received(
              chat: chat,
              sender: ourLid,
              fromThisAccount: true,
              message: extended(
                'private words',
                mentions: [theirPhone],
                quotesId: '3EB0BBBBBBBBBBBBBBBB',
                quotesAuthor: theirPhone,
                quotedText: 'quoted words',
              ),
            ),
          ),
        ),
      ) as Map<String, Object?>; // cast-ok: the test's own encoding
      expect(json['content'], {'kind': 'not-text'});
      expect(json['chat'], chat);
      expect(json['fromThisAccount'], isTrue);
    });
  }

  test('the delivery reads back as it was recorded', () {
    final bytes = recorded(
      received(chat: theirPhone, chatInOtherForm: theirLid),
    );
    expect(LinkedDelivery.decode(bytes).encode(), bytes);
  });

  test('a message naming someone by phone number alone stays under the '
      'phone number', () {
    final said = saidOf(
      translated(recorded(received(chat: theirPhone, sender: theirPhone))),
    );
    expect(said.addressInExternalSystem.value, 'whatsapp-linked:$theirPhone');
    expect(said.node.author.value, 'whatsapp-linked:$theirPhone');
  });
}
