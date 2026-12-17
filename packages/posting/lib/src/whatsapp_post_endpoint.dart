/// Where a post to one Cloud API conversation goes, and the body fields that
/// keep it there.
library;

import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart'
    show BodyFieldName, PinnedBodyFields, PostsWithPinnedBodyFields;

import 'whatsapp_ids.dart';
import 'whatsapp_post_requests.dart';

/// Who a post goes to: one person, by phone number, or a group. Never a
/// user id: there is no recipient for one, since Meta would read its
/// digits as a phone number.
sealed class WhatsAppRecipient {
  const WhatsAppRecipient();
}

/// One person, by a [WhatsAppPhoneNumber], the only way to name them.
final class ToPerson extends WhatsAppRecipient {
  const ToPerson(this.number);
  final WhatsAppPhoneNumber number;
}

/// A group, by its [GroupId], which Meta checks exists.
final class ToGroup extends WhatsAppRecipient {
  const ToGroup(this.group);
  final GroupId group;
}

/// Posts from [from] to [recipient]: a POST to
/// `https://graph.facebook.com/v27.0/<from>/messages` whose body pins
/// `messaging_product`, `recipient_type`, `to` and `type`, with each piece
/// [WhatsAppPostRequests] draws in `text`. Meta takes `text` as an object or
/// as that object written as a JSON string, so the body is flat:
///
///     {"messaging_product": "whatsapp", "recipient_type": "group",
///      "to": "<group id>", "type": "text", "text": "{\"body\":\"<text>\"}"}
PostsWithPinnedBodyFields whatsAppPostEndpoint(
  PhoneNumberId from,
  WhatsAppRecipient recipient,
) {
  final (kind, to) = switch (recipient) {
    ToPerson(:final number) => ('individual', number.value),
    ToGroup(:final group) => ('group', group.value),
  };
  // Every name and value here is fixed or already checked, so neither parse
  // can refuse them.
  return PostsWithPinnedBodyFields.at(
    origin: graphOrigin,
    path: whatsAppMessagesPath(from),
    pinned: PinnedBodyFields.pinning({
      _name('messaging_product'): 'whatsapp',
      _name('recipient_type'): kind,
      _name('to'): to,
      _name('type'): 'text',
    }, textField: _name('text'))!,
  )!;
}

BodyFieldName _name(String s) => BodyFieldName.parse(s)!;
