# Changelog

is_whatsapp_posting is tagged `is_whatsapp_posting-vX.Y.Z` (annotated) on
main and not published: the flight director takes it as a git dependency on
its tag.

## 0.1.0

- `WhatsAppPostRequests`, a pinned-body post writer for the Cloud API's
  `/v27.0/<phone number id>/messages`: pieces of at most 4096 UTF-16 code
  units, cut between characters, each drawn as the JSON string
  `{"body":"<piece>"}` for Meta's `text`; at most 10 messages a post; read by
  `messages[0].id`, with a 400, 401, 403, 404 or 429 as nothing posted.
- `whatsAppPostEndpoint`, pinning `messaging_product`, `recipient_type`, `to`
  and `type`. A person is named only by a digits-only `WhatsAppPhoneNumber`,
  a group by its `GroupId`.
- The `whatsapp-post-drawing` program.
