# Changelog

Tagged `is_whatsapp_relay-vX.Y.Z` (annotated) on main and not
published: infra builds it from the tag. Versions start at 0.10.0 because
`is_whatsapp_relay-v0.9.0` and earlier, tagged in whatsapp_business_connector,
name the Cloud API relay, now `is_whatsapp_business_relay`.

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
