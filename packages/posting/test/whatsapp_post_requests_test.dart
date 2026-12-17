import 'dart:convert';

import 'package:checked_json/checked_json.dart' show JsonObject, JsonValue;
import 'package:is_account_vocabulary/is_account_vocabulary.dart' show Account;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart';
import 'package:is_node_vocabulary/is_node_vocabulary.dart' show TrajectoryId;
import 'package:is_node_vocabulary/testing.dart' show fixtureEntryId;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';
import 'package:is_web_address_vocabulary/is_web_address_vocabulary.dart'
    show WebPath;
import 'package:is_web_request_vocabulary/is_web_request_vocabulary.dart';
import 'package:is_whatsapp_posting/is_whatsapp_posting.dart';
import 'package:test/test.dart';

/// The wire contract with the Cloud API's `/messages`: what is sent, and how
/// each answer is read.
void main() {
  final number = PhoneNumberId.parse('1279664105233186')!;
  final writer = WhatsAppPostRequests(number);
  final trajectory = TrajectoryId.startedBy(fixtureEntryId('seed'));
  final toGroup = whatsAppPostEndpoint(
    number,
    ToGroup(GroupId.parse('HBgLMTY1MDM4Nzk0MzkVAgASGBQzQTRB')!),
  );
  final toPerson = whatsAppPostEndpoint(
    number,
    ToPerson(WhatsAppPhoneNumber.parse('61400000000')!),
  );

  List<PostText> draw(
    String text, {
    String? footer,
    PostsWithPinnedBodyFields? to,
  }) => writer.draw(
    to ?? toGroup,
    trajectory,
    PostContent(
      text: PostText.parse(text)!,
      footer: footer == null ? null : PostText.parse(footer),
    ),
  );

  /// The message text a drawn [piece] carries, read back from its JSON.
  String bodyOf(PostText piece) =>
      JsonObject.decode(piece.value).string('body');

  /// The body the flight director sends for [piece] to [to]: Meta's wire.
  JsonObject sent(PostText piece, {PostsWithPinnedBodyFields? to}) =>
      (to ?? toGroup).pinned.postBody(piece);

  test('it writes to its number\'s /messages on graph.facebook.com, and '
      'nowhere else', () {
    const url = 'https://graph.facebook.com/v27.0/1279664105233186/messages';
    expect(writer.addresses.map((a) => '${a.origin}${a.path.value}'), [url]);
    expect('${toGroup.origin}${toGroup.path.value}', url);
    expect(
      writer.addresses.contains((origin: toPerson.origin, path: toPerson.path)),
      isTrue,
    );
  });

  group('a person is named by phone number, digits only', () {
    test('8 to 15 digits, not starting with 0, are a phone number', () {
      for (final n in ['61400000', '61400000000', '123456789012345']) {
        expect(WhatsAppPhoneNumber.parse(n)?.value, n, reason: n);
      }
    });

    test('a user id, a +, spaces, letters or the wrong length are not', () {
      for (final n in [
        'AU.1234567890123456789',
        'US.13491208655302741918',
        '+61400000000',
        '61 400 000 000',
        '6140000000a',
        '0400000000',
        '6140000',
        '1234567890123456',
        '',
        '61400000000\n',
      ]) {
        expect(WhatsAppPhoneNumber.parse(n), isNull, reason: n);
      }
    });
  });

  test('a drawn piece is {"body": text}, and decodes back to it', () {
    final [r] = draw('the milk is on the list');
    expect(jsonDecode(r.value), {'body': 'the milk is on the list'});
  });

  test('a post to a group is Meta\'s shape, text as a JSON string', () {
    final [r] = draw('hi all');
    expect(sent(r).asUncheckedMap(), {
      'messaging_product': 'whatsapp',
      'recipient_type': 'group',
      'to': 'HBgLMTY1MDM4Nzk0MzkVAgASGBQzQTRB',
      'type': 'text',
      'text': '{"body":"hi all"}',
    });
  });

  test('a post to one person names them by phone number', () {
    final [r] = draw('hi', to: toPerson);
    expect(sent(r, to: toPerson).asUncheckedMap(), {
      'messaging_product': 'whatsapp',
      'recipient_type': 'individual',
      'to': '61400000000',
      'type': 'text',
      'text': '{"body":"hi"}',
    });
  });

  test('text that JSON escapes still decodes to exactly what was said', () {
    const said = 'a "quote", a \\ and a\nnew line';
    final [r] = draw(said);
    expect(bodyOf(r), said);
  });

  test('a long post splits at whitespace, in order, every piece fits', () {
    final line = '${'x' * 99}\n';
    final text = line * 100; // 10,000 code units
    final rs = draw(text);
    expect(rs.length, 3);
    for (final r in rs) {
      expect(bodyOf(r).length, lessThanOrEqualTo(WhatsAppPostRequests.piece));
    }
    expect(rs.map(bodyOf).join('\n'), text.trimRight());
  });

  test('the limit counts the text, not the JSON around it', () {
    final [r] = draw('y' * 4096);
    expect(bodyOf(r).length, 4096);
    expect(r.value.length, greaterThan(4096));
  });

  test('pieces count UTF-16 code units, and never split a character', () {
    // Each 🛒 is two code units: 3000 of them are 6000 units.
    final text = '🛒' * 3000;
    final rs = draw(text);
    expect(rs.length, 2);
    for (final r in rs) {
      final body = bodyOf(r);
      expect(body.length, lessThanOrEqualTo(4096));
      expect(body.runes.every((c) => c == 0x1F6D2), isTrue);
    }
    expect(rs.map(bodyOf).join(), text);
  });

  test('an emoji sequence stays whole across a cut', () {
    const family = '👩‍👩‍👧'; // one grapheme, several code points
    final text = '${'z' * 4094}$family';
    final rs = draw(text);
    expect(rs.map(bodyOf), ['z' * 4094, family]);
  });

  test('a post of exactly 10 messages is drawn whole', () {
    final text = ('a' * 4096 + ' ') * 10;
    final rs = draw(text);
    expect(rs.length, WhatsAppPostRequests.maxMessages);
    expect(rs.map(bodyOf).toSet(), {'a' * 4096});
  });

  test('a post that needs 11 messages is drawn as none', () {
    final text = ('a' * 4096 + ' ') * 11;
    expect(draw(text), isEmpty);
  });

  test('a footer that pushes a post past 10 messages draws none', () {
    final text = ('a' * 4096 + ' ') * 10;
    expect(draw(text, footer: 'model: x'), isEmpty);
  });

  test('the footer ends the last message when it fits', () {
    final [r] = draw('done', footer: 'model: x');
    expect(bodyOf(r), 'done\n\nmodel: x');
  });

  test('the footer is a message of its own when it won\'t fit', () {
    final rs = draw('w' * 4090, footer: 'model: x');
    expect(rs.map(bodyOf), ['w' * 4090, 'model: x']);
  });

  test('a writer is found for a Cloud messages endpoint, and only one', () {
    expect(WhatsAppPostRequests.forEndpoint(toGroup)?.from, number);
    final notMessages = PostsWithPinnedBodyFields.at(
      origin: graphOrigin,
      path: WebPath.parse('/v27.0/1279664105233186')!,
      pinned: toGroup.pinned,
    )!;
    expect(WhatsAppPostRequests.forEndpoint(notMessages), isNull);
  });

  group('Meta\'s answer, read by the rule the grant carries', () {
    // Each status is parsed from a code in its own class's range.
    T status<T extends ResponseStatus>(int code) =>
        ResponseStatus.parse(code)! as T;
    WebResponse answered(String body) =>
        SuccessfulResponse(status(200), body: TextBody(body));
    WebResponse sentAs(String id) => answered(
      '{"messaging_product":"whatsapp","contacts":[{"input":"x","wa_id":"x"}],'
      '"messages":[{"id":"$id"}]}',
    );

    /// What [responses] posted, read through a grant of as many pieces, as
    /// the flight director reads them.
    Outcome<List<PostedMessage>> read(List<WebResponse> responses) =>
        GrantToPostWithPinnedBody.of(
          toGroup,
          asAccount: Account.parse('cart')!,
          pieces: [for (final _ in responses) PostText.parse('hi')!],
          readingRule: writer.readingRule,
        )!.outcomeOf([for (final r in responses) Ran(r)]);

    List<String> ids(List<PostedMessage> posted) => [
      for (final p in posted) (p as PostedWithPinnedBodyFields).id.value,
    ];

    test('each messages[0].id is a message posted, in order', () {
      final o = read([sentAs('wamid.A'), sentAs('wamid.B')]);
      expect(ids((o as Ran<List<PostedMessage>>).output), [
        'wamid.A',
        'wamid.B',
      ]);
    });

    test('a 4xx Meta answers with an error posted nothing', () {
      for (final code in [400, 401, 403, 404, 429]) {
        expect(read([UnsuccessfulResponse(status(code))]), isA<NothingRan>());
      }
    });

    test('a refusal after a message posted keeps that message', () {
      final o = read([sentAs('wamid.A'), UnsuccessfulResponse(status(400))]);
      expect(ids((o as StoppedPartway<List<PostedMessage>>).done!), [
        'wamid.A',
      ]);
    });

    test('anything else may have posted', () {
      for (final r in [
        answered('{"messages":[]}'),
        answered('{"messaging_product":"whatsapp"}'),
        answered('not json'),
        SuccessfulResponse(status(200)),
        UnsuccessfulResponse(status(500)),
      ]) {
        expect(read([r]), isA<StoppedPartway<List<PostedMessage>>>());
      }
    });

    test('the rule survives the logbook\'s JSON', () {
      expect(
        CreationReadingRule.fromJson(
          JsonValue.decode(jsonEncode(writer.readingRule.toJson())),
        ),
        writer.readingRule,
      );
    });
  });
}
