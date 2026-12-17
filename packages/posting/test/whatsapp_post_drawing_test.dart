import 'dart:convert';

import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart'
    show encodePostEndpoint;
import 'package:is_whatsapp_posting/is_whatsapp_posting.dart';
import 'package:test/test.dart';

import '../bin/whatsapp_post_drawing.dart' as program;

const trajectory =
    '0101010101010101010101010101010101010101010101010101010101010101';

/// whatsapp-post-drawing's contract with the loop that runs it: the `text`
/// of each message it prints for a post.
void main() {
  final toGroup = jsonEncode(
    encodePostEndpoint(
      whatsAppPostEndpoint(
        PhoneNumberId.parse('1279664105233186')!,
        ToGroup(GroupId.parse('HBgLMTY1MDM4Nzk0MzkVAgASGBQzQTRB')!),
      ),
    ),
  );

  Future<(int, String, String)> draw(String text, {String? endpoint}) async {
    final (out, err) = (StringBuffer(), StringBuffer());
    final code = await program.run(
      ['--post-endpoint', endpoint ?? toGroup, '--trajectory', trajectory],
      input: Stream.value(utf8.encode(text)),
      out: out,
      err: err,
    );
    return (code, out.toString(), err.toString());
  }

  test('it prints each message\'s text as {"body": …}', () async {
    final (code, out, err) = await draw('eggs and milk');
    expect((code, err), (0, ''));
    expect(jsonDecode(out), ['{"body":"eggs and milk"}']);
  });

  test(
    'an endpoint that isn\'t a Cloud /messages address is a usage error',
    () async {
      final (code, out, err) = await draw(
        'hi',
        endpoint: jsonEncode({'not': 'an endpoint'}),
      );
      expect((code, out), (64, ''));
      expect(err, contains('--post-endpoint'));
    },
  );

  test('nothing to say is refused', () async {
    final (code, out, _) = await draw('   \n');
    expect((code, out), (65, ''));
  });
}
