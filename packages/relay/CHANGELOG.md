# Changelog

Tagged `is_whatsapp_relay-vX.Y.Z` (annotated) on main and not
published: infra builds it from the tag. Versions start at 0.10.0 because
`is_whatsapp_relay-v0.9.0` and earlier, tagged in whatsapp_business_connector,
name the Cloud API relay, now `is_whatsapp_business_relay`.

## 0.12.0

- On is_relayed_event_vocabulary 0.13.0: each translated event of a message
  is one `whatsapp-linked-event` entry holding the event, the sha256 of the
  delivery and `translationFormat` 5, written as the start of a chain of its
  own. The delivery itself and the time it arrived are no longer recorded,
  and a message that translates to no event writes nothing.
- Each acknowledged message's delivery is kept for 30 days under its sha256
  in `RAW_DELIVERIES_ROOT` (is_relay's `RawDeliveriesInDayFolders`). The
  copy starts after its entries are written and is never waited on; at most
  8 run at once, the rest wait their turn, and the relay waits for them
  before it stops (`RawDeliveryCopies`). The relay refuses to start (78) without a root it can own
  alone.
- A message the account itself sent is kept without its text, mentions or
  quote, as a status update already was: the agent sees neither.
- What is missing from what was recorded of an acknowledged message is
  reported on stderr (`recordReceived`'s `reportGap`): an unreadable item,
  or a copy that wasn't kept, with the delivery's sha256.
- A translation naming another platform writes nothing; the message is
  acknowledged and reported on stderr with its delivery's sha256.
- A message the translator throws on is acknowledged and reported by the
  error's type (`TranslationThrew`), instead of failing the delivery into a
  restart loop that held every later message and receipt.

## 0.11.0

- Each ending of the connection to WhatsApp is recorded as one
  `whatsapp-linked-disconnected` entry (`LinkedDisconnection`): how it ended,
  its code, whether the relay stopped or connected again, and the raw
  stanza. The sender table must now also let the relay write that kind.

## 0.10.0

- A linked device logged in with whatsapp_client, recording each message it
  receives as one `whatsapp-linked-event` entry before it is acknowledged,
  and `LinkedEventTranslator` saying what each one is. Receives only.
- Built on whatsapp_client v0.1.3. An entry's address and key come from the
  message alone: no learned phone-to-LID pairs and no lookup.
