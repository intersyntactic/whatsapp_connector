/// How a granted WhatsApp post is drawn into the bodies of the Cloud API
/// requests that send it: generic over the post shape the grant carries,
/// so a variant signed off after this was built draws all the same.
library;

import 'package:characters/characters.dart';
import 'package:checked_json/checked_json.dart' show JsonObject;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart'
    show
        AddressSource,
        AnswerToPostGrant,
        BodyNode,
        DrawnPost,
        EscapeTable,
        ListNode,
        LiteralNode,
        ObjectNode,
        PinnedNode,
        PostContent,
        PostEndpoint,
        PostShape,
        PostText,
        RefusedToDraw,
        TemplateName,
        TemplateNode,
        TextNode,
        TrajectoryNode,
        WhyNotDrawn;
import 'package:is_node_vocabulary/is_node_vocabulary.dart'
    show EntryId, TrajectoryId;

/// The answer to the post granted at [post] in [trajectory]: [content]
/// drawn into one body per message under [shape], to [to], or a refusal.
///
/// Every body fills the shape's body template: its literals as they are,
/// each pinned value from [to] (the relay's, never this program's), the
/// trajectory's id, and one piece of text in its one text slot, escaped by
/// that slot's table. The text and the footer are cut separately, after
/// each `\r\n` and lone `\r` becomes `\n`, so every slot is a contiguous run
/// of one of them, as the flight director checks. The footer is always
/// messages of its own: a slot joining it to the text would straddle the
/// two, which the check refuses.
///
/// A piece is at most the slot's `maxLength` UTF-16 code units, escaped. A
/// long text is cut only between grapheme clusters, at the last whitespace
/// past halfway when there is one; a cluster longer than a whole message,
/// the one thing cut inside a character, is cut between code points.
/// Whitespace at a cut is dropped, and a piece left blank is not sent.
///
/// [WhyNotDrawn.unknownShape] when [shape] isn't WhatsApp's, its body has
/// other than exactly one text slot or holds a list, a template names
/// itself, or [to] isn't an endpoint the shape takes. [WhyNotDrawn.tooLong]
/// when the post needs more messages than [PostShape.maxRequestsPerPost],
/// or one code point escapes longer than a message.
AnswerToPostGrant drawWhatsAppPost({
  required PostShape shape,
  required PostEndpoint to,
  required TrajectoryId trajectory,
  required EntryId post,
  required PostContent content,
}) {
  RefusedToDraw refuse(WhyNotDrawn why) =>
      RefusedToDraw(trajectory: trajectory, post: post, why: why);

  final body = _bodyObject(shape);
  final slot = switch (body == null ? null : _textSlots(shape, body, {})) {
    [final only?] => only,
    _ => null,
  };
  if (shape.platform != AddressSource.whatsapp ||
      to.platform != AddressSource.whatsapp ||
      !shape.admitsPins(to.pinMap) ||
      body == null ||
      slot == null) {
    return refuse(WhyNotDrawn.unknownShape);
  }
  final table = _escaper(shape.escapeTables[slot.escape]!); // resolved by of
  final pieces = <String>[];
  for (final source in [content.text, ?content.footer]) {
    final cut = _cut(_withLineFeeds(source.value), slot.maxLength, table);
    if (cut == null) return refuse(WhyNotDrawn.tooLong);
    pieces.addAll(cut);
  }
  if (pieces.length > shape.maxRequestsPerPost) {
    return refuse(WhyNotDrawn.tooLong);
  }
  final bodies = [
    for (final piece in pieces)
      JsonObject.of(
        _fillObject(body, shape, (
          text: table.escape(piece),
          to: to,
          trajectory: trajectory,
        )),
      ),
  ];
  // The text is never blank, so there is at least one piece.
  return DrawnPost.of(trajectory: trajectory, post: post, bodies: bodies)!;
}

/// The object every body is, reached through the body template and any
/// template it only names; null when it isn't an object. PostShape.of
/// refuses a template that only names templates round a loop.
ObjectNode? _bodyObject(PostShape shape) {
  var node = shape.templates[shape.body]!; // PostShape.of resolves it
  while (node is TemplateNode) {
    node = shape.templates[node.name]!;
  }
  return node is ObjectNode ? node : null;
}

/// The text slots in [node], following templates, with a null for each part
/// a generic drawing can't fill: a list, or a template reached again inside
/// itself, [inside] being the templates already entered.
List<TextNode?> _textSlots(
  PostShape shape,
  BodyNode node,
  Set<TemplateName> inside,
) => switch (node) {
  TextNode() => [node],
  LiteralNode() || PinnedNode() || TrajectoryNode() => [],
  ListNode() => [null],
  ObjectNode(:final fields) => [
    for (final field in fields.values) ..._textSlots(shape, field, inside),
  ],
  TemplateNode(:final name) =>
    inside.contains(name)
        ? [null]
        : _textSlots(shape, shape.templates[name]!, {...inside, name}),
};

typedef _Filling = ({String text, PostEndpoint to, TrajectoryId trajectory});

/// [node]'s fields filled in as plain JSON.
Map<String, Object?> _fillObject(
  ObjectNode node,
  PostShape shape,
  _Filling f,
) => {
  for (final MapEntry(:key, :value) in node.fields.entries)
    key: _fill(shape, value, f),
};

/// [node] filled in as plain JSON. Only called on a body [_textSlots]
/// accepted, so there is no list and every pin is in the endpoint.
Object? _fill(PostShape shape, BodyNode node, _Filling f) => switch (node) {
  LiteralNode(:final value) => value.toJson(),
  ObjectNode() => _fillObject(node, shape, f),
  PinnedNode(:final name) => f.to.pinned(name),
  TextNode() => f.text,
  TrajectoryNode() => f.trajectory.hex,
  TemplateNode(:final name) => _fill(shape, shape.templates[name]!, f),
  ListNode() => null,
};

/// [text] with each `\r\n` and lone `\r` as `\n`, as the flight director
/// reads the approved text before comparing.
String _withLineFeeds(String text) =>
    text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');

/// An escape table as a function on text, and the escaped length of each
/// character.
typedef _Escaper = ({String Function(String) escape, int Function(int) size});

_Escaper _escaper(EscapeTable table) {
  final byRune = {
    for (final (from, to) in table.replacements) from.runes.single: to,
  };
  String escapeRune(int rune) => byRune[rune] ?? String.fromCharCode(rune);
  return (
    escape: (text) => text.runes.map(escapeRune).join(),
    size: (rune) => escapeRune(rune).length,
  );
}

/// [s] cut into pieces whose escaped form is at most [max] code units, as
/// [drawWhatsAppPost] describes; null when one code point alone escapes
/// longer than [max]. Blank [s] gives no pieces.
List<String>? _cut(String s, int max, _Escaper table) {
  int sizeOf(String cluster) =>
      cluster.runes.fold(0, (n, r) => n + table.size(r));
  final clusters = s.characters.toList();
  final pieces = <String>[];
  var start = 0;
  while (true) {
    while (start < clusters.length && _isGap(clusters[start])) {
      start++;
    }
    if (start == clusters.length) return pieces;
    if (sizeOf(clusters[start]) > max) {
      final runs = _cutBetweenCodePoints(clusters[start], max, table);
      if (runs == null) return null;
      pieces.addAll(runs);
      start++;
      continue;
    }
    var end = start;
    var size = 0;
    int? gapPastHalfway;
    while (end < clusters.length) {
      if (size > max ~/ 2 && _isGap(clusters[end])) gapPastHalfway = end;
      final next = size + sizeOf(clusters[end]);
      if (next > max) break;
      size = next;
      end++;
    }
    if (end < clusters.length && gapPastHalfway != null) end = gapPastHalfway;
    // clusters[start] is not a gap, so this stops before reaching it.
    var last = end;
    while (_isGap(clusters[last - 1])) {
      last--;
    }
    final piece = clusters.sublist(start, last).join();
    if (PostText.parse(piece) != null) pieces.add(piece);
    start = end;
  }
}

/// [cluster], longer than one message, cut into runs of whole code points
/// of at most [max] escaped code units, leaving out any run that is blank;
/// null when one code point alone is longer.
List<String>? _cutBetweenCodePoints(String cluster, int max, _Escaper table) {
  final runs = <String>[];
  final run = StringBuffer();
  var size = 0;
  void flush() {
    if (PostText.parse(run.toString()) != null) runs.add(run.toString());
    run.clear();
    size = 0;
  }

  for (final rune in cluster.runes) {
    final n = table.size(rune);
    if (n > max) return null;
    if (size + n > max) flush();
    run.writeCharCode(rune);
    size += n;
  }
  flush();
  return runs;
}

/// Whether [cluster] is whitespace that post text also calls blank, so a
/// cut may drop it.
bool _isGap(String cluster) =>
    cluster.trim().isEmpty && PostText.parse(cluster) == null;
