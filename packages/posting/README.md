# is_whatsapp_posting

How the agent's posts reach people in WhatsApp through Meta's Cloud API,
described and never sent:

- `whatsAppPostEndpoint(from, recipient)` is where a post to one
  conversation goes: a POST to
  `https://graph.facebook.com/v27.0/<phone number id>/messages` whose body
  pins `messaging_product`, `recipient_type`, `to` and `type`, so no post can
  reach another conversation. A person is named only by a
  `WhatsAppPhoneNumber`, 8 to 15 digits and nothing else, never by a user
  id: Meta strips non-digits from `to` and sends to the number that is
  left, so `AU.1234567890123456789` would reach a stranger. A group is
  named by its `GroupId`.
- `WhatsAppPostRequests` splits a post into the `text` of each message, for
  the flight director to grant and a web request driver to sign and send.
  Each piece is at most 4096 UTF-16 code units, cut only between
  characters, and a post becomes at most 10 messages (`maxMessages`); one
  that would need more is drawn as none, which the flight director refuses.
  Each piece is written as the JSON string `{"body":"<piece>"}`, which
  Meta reads the same as the object. That keeps the body flat:

  ```
  {"messaging_product":"whatsapp","recipient_type":"group","to":"<group id>",
   "type":"text","text":"{\"body\":\"<piece>\"}"}
  ```

  Its `readingRule` reads `messages[0].id` as the message posted, and a
  400, 401, 403, 404 or 429 as posted nothing.
- The program `whatsapp-post-drawing` prints those pieces for a post read
  from stdin.

It holds no Meta token: the web request driver's sign-in does. It is part of
[whatsapp_connector](https://github.com/intersyntactic/whatsapp_connector),
not published, and taken by the flight director as a git dependency on its
tag.
