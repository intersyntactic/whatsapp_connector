import 'dart:convert';

import 'package:characters/characters.dart';
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart'
    show
        PostContent,
        PostText,
        PostsWithPinnedBodyFields,
        WritesPinnedBodyPostRequests;
import 'package:is_node_vocabulary/is_node_vocabulary.dart' show TrajectoryId;
import 'package:is_web_address_vocabulary/is_web_address_vocabulary.dart'
    show Origin, WebPath;
import 'package:is_web_request_vocabulary/is_web_request_vocabulary.dart'
    show
        CreationReadingRule,
        JsonFieldName,
        JsonIndex,
        JsonKey,
        JsonPath,
        RefusingStatus;

import 'whatsapp_ids.dart';

/// The Graph API version every post names. Moving it means moving the
/// web request driver's sign-in, which is pinned to the same path.
const graphVersion = 'v27.0';

/// Where every Cloud API request goes.
final graphOrigin = Origin.parse('https://graph.facebook.com')!;

/// The one path a post from [from] is sent to:
/// `/v27.0/<phone number id>/messages`.
WebPath whatsAppMessagesPath(PhoneNumberId from) =>
    WebPath.parse('/$graphVersion/${from.value}/messages')!;

/// The `text` of each Cloud API message that makes one post from [from],
/// and how Meta's answers are read. Pure: no token, no sending.
///
/// Each piece is the object Meta's `text` field takes, written as a JSON
/// string, `{"body":"<text>"}`, which Meta reads the same as the object.
/// That keeps the body flat, so the flight director's pinned-body request
/// carries it in its one text field.
///
/// A post longer than [piece] UTF-16 code units is split into several
/// messages, only between user-perceived characters (grapheme clusters), at
/// the last whitespace past halfway when there is one. Counting code units
/// keeps every piece within Meta's 4096 whichever unit Meta counts, since a
/// code point or a character is never more than one code unit. The footer
/// ends the last message, or is a message of its own when it won't fit
/// there.
final class WhatsAppPostRequests implements WritesPinnedBodyPostRequests {
  const WhatsAppPostRequests(this.from);

  /// The writer for [to]'s number; null unless [to] is a Cloud API
  /// messages address, `https://graph.facebook.com/v27.0/<id>/messages`.
  static WhatsAppPostRequests? forEndpoint(PostsWithPinnedBodyFields to) {
    if (to.origin != graphOrigin) return null;
    final match = _messagesPath.firstMatch(to.path.value);
    return switch (PhoneNumberId.parse(match?.group(1) ?? '')) {
      final from? => WhatsAppPostRequests(from),
      null => null,
    };
  }

  static final _messagesPath = RegExp(
    '^/${RegExp.escape(graphVersion)}/([0-9]+)/messages\$',
  );

  /// The business number every post is sent from.
  final PhoneNumberId from;

  /// The most UTF-16 code units one message carries: Meta's limit on a
  /// text message's body.
  static const piece = 4096;

  /// The most messages one post becomes, as Teams' posting caps it. A post
  /// that needs more is drawn as none, which the flight director refuses as
  /// not fitting its endpoint.
  static const maxMessages = 10;

  @override
  Set<({Origin origin, WebPath path})> get addresses => {
    (origin: graphOrigin, path: whatsAppMessagesPath(from)),
  };

  /// The `text` of each message that posts [content] in [to]'s
  /// conversation, in order, each `{"body":"<piece>"}` with the piece's
  /// [piece] limit counted on the piece, not on the JSON around it. The
  /// flight director puts each in a body with [to]'s pinned fields and
  /// nothing else. Whitespace at a cut is dropped, and a piece that
  /// [PostText.parse] calls blank is not sent. More than [maxMessages]
  /// pieces draw none.
  @override
  List<PostText> draw(
    PostsWithPinnedBodyFields to,
    TrajectoryId trajectory,
    PostContent content,
  ) => switch (pieces(content)) {
    final ps when ps.length > maxMessages => const [],
    final ps => [
      for (final p in ps)
        // `{"body":…}` is never blank, so it always parses.
        PostText.parse(jsonEncode({'body': p.value}))!,
    ],
  };

  /// [content]'s text as the pieces of each message, before each is put in
  /// its `{"body": …}`: [split]'s pieces, with the footer joined onto the
  /// last when both fit in one message, and as messages of its own when
  /// they don't.
  static List<PostText> pieces(PostContent content) {
    final out = split(content.text.value);
    if (content.footer case final footer?) {
      final joined = switch (out) {
        [..., final last] => PostText.parse('${last.value}\n\n${footer.value}'),
        [] => null,
      };
      if (joined != null && joined.value.length <= piece) {
        out.last = joined;
      } else {
        out.addAll(split(footer.value));
      }
    }
    return out;
  }

  /// A 2xx names the message it posted at `messages[0].id`. Meta answers a
  /// request it refused, and sent nothing for, with a 4xx and an `error`
  /// object; [_refusing] are those. A 5xx, a dropped connection or a 2xx
  /// with no id may have posted.
  @override
  CreationReadingRule get readingRule => _readingRule;

  static final _readingRule = CreationReadingRule.of(
    refusingStatuses: _refusing,
    createdAt: JsonPath([
      JsonKey(JsonFieldName.parse('messages')!),
      JsonIndex.of(0)!,
      JsonKey(JsonFieldName.parse('id')!),
    ]),
  )!;

  /// Bad request (including Meta's rate limits, which it answers with a
  /// 400 and code 130429), unauthorised, forbidden, not found, and too many
  /// requests.
  static final _refusing = [
    for (final code in const [400, 401, 403, 404, 429])
      RefusingStatus.parse(code)!,
  ];

  /// [s] in pieces of at most [piece] code units, cut only between grapheme
  /// clusters: at the last whitespace past halfway when there is one, and
  /// after the last cluster that fits otherwise. A cluster longer than a
  /// whole message, the one thing cut inside a character, is cut between
  /// code points, never inside a surrogate pair. Whitespace at a piece's
  /// ends is dropped, and so is a piece left blank. Blank [s] gives no
  /// pieces.
  static List<PostText> split(String s) {
    final clusters = s.characters.toList();
    final pieces = <PostText>[];
    var start = 0;
    while (true) {
      while (start < clusters.length && _isGap(clusters[start])) {
        start++;
      }
      if (start == clusters.length) return pieces;
      if (clusters[start].length > piece) {
        pieces.addAll(_cutBetweenCodePoints(clusters[start]));
        start++;
        continue;
      }
      var end = start;
      var size = 0;
      int? gapPastHalfway;
      while (end < clusters.length) {
        if (size > piece ~/ 2 && _isGap(clusters[end])) gapPastHalfway = end;
        final next = size + clusters[end].length;
        if (next > piece) break;
        size = next;
        end++;
      }
      if (end < clusters.length && gapPastHalfway != null) {
        end = gapPastHalfway;
      }
      // clusters[start] is not a gap, so this stops before reaching it.
      var last = end;
      while (_isGap(clusters[last - 1])) {
        last--;
      }
      if (PostText.parse(clusters.sublist(start, last).join()) case final p?) {
        pieces.add(p);
      }
      start = end;
    }
  }

  /// [cluster], longer than one message, cut into runs of whole code points
  /// of at most [piece] code units, leaving out any run that is blank.
  static Iterable<PostText> _cutBetweenCodePoints(String cluster) sync* {
    final run = StringBuffer();
    for (final rune in cluster.runes) {
      final c = String.fromCharCode(rune);
      if (run.length + c.length > piece) {
        if (PostText.parse(run.toString()) case final p?) yield p;
        run.clear();
      }
      run.write(c);
    }
    if (PostText.parse(run.toString()) case final p?) yield p;
  }

  /// Whether [cluster] is whitespace that post text also calls blank, so a
  /// cut may drop it.
  static bool _isGap(String cluster) =>
      cluster.trim().isEmpty && PostText.parse(cluster) == null;
}
