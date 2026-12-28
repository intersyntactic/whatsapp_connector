# is_whatsapp_relay

WhatsApp's linked-device session: a program that is a linked device of a
WhatsApp account, the way WhatsApp Web is, logged in with
[whatsapp_client](https://github.com/enspyrco/whatsapp_client). Each message
it receives is translated, and each event it holds is recorded in the
logbook as one `whatsapp-linked-event` entry: the event in the docking
station's terms and the sha256 of what the translator read. **It receives
only; it never sends a message.**

## Use a number you can afford to lose

This is not affiliated with, authorized or endorsed by WhatsApp or Meta.
It runs an unofficial client of WhatsApp's multi-device protocol. WhatsApp's
Terms of Service say that if you use the service by automated or other means
in the ways they list, WhatsApp "may take action with respect to your
account, including disabling or suspending your account". Link it only to a
spare number, never your own.

## What it records

- A message is acknowledged to WhatsApp only once each of its entries is
  written. A write that fails ends the session with exit code 1, so WhatsApp
  keeps the message and hands it over again when the session starts again.
  Until then WhatsApp also holds back every receipt for the device, since
  it holds them behind any message the device hasn't acknowledged.
  Each entry is the start of a chain of its own, so a message handed over
  again writes the same entry, which the logbook refuses as a duplicate and
  the relay takes as written.
- Each message it acknowledges is kept for 30 days outside the logbook, in
  `RAW_DELIVERIES_ROOT`, as the bytes the translator read, named by the
  sha256 its entries carry, so a translation can be checked by translating
  them again. A copy starts only after the message's entries are written,
  so one that is handed over again is kept then, and the message never
  waits for it. A copy that fails or takes more than 5 seconds is reported
  on stderr as `RAW DELIVERY NOT KEPT` with the sha256. At most 8 run at
  once and the rest wait their turn within those 5 seconds, and the relay
  waits for them all to be kept or reported before it stops.
- A message the translator finds unreadable, or with nothing to admit,
  writes no entry and is still acknowledged and kept, so no such message
  can stop the session. An unreadable one is reported on stderr by its id,
  part, item and sha256, never by what it said.
- A translation that names an address or actor on another platform is a bug
  in the translator. Nothing of that message is written; the relay reports
  it on stderr with the sha256 of the delivery, and keeps and acknowledges
  it like an unreadable one. So is a message the translator throws on,
  reported by the error's type and the sha256 alone. A bug in this relay's
  own encoding of a message, before there are bytes to keep, is reported as
  `RELAY BUG` with the message's id and is acknowledged too: nothing of it
  is kept, but handing it back would end the session on it at every login
  until a new release. Holding any of these back would stop every later
  message behind one that anyone can send, and WhatsApp also holds back
  every receipt for the device behind a message it hasn't acknowledged.
- The setup messages the account's own phone sends after linking (history
  sync notices, app state keys) are acknowledged with nothing written.
- The translator reads only who sent it where, the text, whom it mentions
  and what it quotes, with the account's own addresses. Those fields are
  all the raw store keeps, and the logbook keeps only the event the
  translator makes of them. Keys the phone shares with its devices (app
  state keys, group sender keys, media keys) never reach either. Disappearing, view-once, edited and captioned texts are unwrapped
  first.
- A text someone else sent is something said. In a one-to-one chat it is
  always for the agent; in a group it is when it mentions the account or
  quotes a message the account sent. A one-to-one chat is named by the
  other person's LID when the message gives it, else by their phone number.
- An entry's address and key come from the message alone, never from what
  the session learned from other messages or asked WhatsApp, so a message
  handed over again is admitted once. A message the phone sends on, when
  this device couldn't read the original, names people by one form only,
  so it can land under a phone number while the same person's other
  messages land under their LID; joining the two is the docking station's
  question, not the relay's.
- A quote that names the account is for the agent, but its author is
  recorded as unknown and its quoted words are dropped: they come from the
  quoting client, which can be anyone's, so they are never put down as the
  agent's own post.
- Every time the connection to WhatsApp ends, the relay records one
  `whatsapp-linked-disconnected` entry: how it ended (`replaced` when
  another login took over, the 440; `device-removed`; `stream-error`;
  `socket-closed`; `socket-failed`; `pings-unanswered`; `unreadable-frame`;
  `send-failed`), the stream error's or websocket's code, whether the relay
  then stopped or connected again, and the stanza WhatsApp ended the stream
  with, base64 of its binary XML. A write that fails is reported on stderr
  and doesn't hold up the reconnect or the exit.
- A message the account itself sent, from its phone or another device, is
  never admitted, so the agent never hears itself. The raw store keeps its
  id, when it was sent and to which chat, but not what it said, whom it
  mentions or what it quotes. A status update is kept the same way. Media,
  polls, reactions and other content are recorded but admit nothing yet.

## Linking and running it

Link a device into a folder once, with whatsapp_client's
`tool/link_device.dart`, scanning the QR code from the phone's Linked devices
screen. Then:

```
WHATSAPP_DEVICE_FOLDER=<the linked device's folder> \
LOGBOOK_SOCKET=<the logbook writer's socket, an absolute path> \
RAW_DELIVERIES_ROOT=<a folder of its own, mode 0700, outside the logbook and its backups> \
  dart run is_whatsapp_relay:whatsapp_relay
```

Only one process may hold the folder, and only one client may be logged in
with its credentials at a time: a second login makes WhatsApp end the first.
The logbook's sender table must let the session's user write
`whatsapp-linked-event` and `whatsapp-linked-disconnected`. Run it under systemd with `Restart=on-failure`,
`RestartPreventExitStatus=3 4 5 6 78` and `RestartSec=60` or more. A
restart after exit 3 would knock off the login that replaced this one, and
after 4, 5, 6 or 78 it would meet the same refusal again. Keep restarts a
minute apart because every restart is a fresh login to WhatsApp, and a
logbook that stays down would otherwise log the device in again every few
seconds, which is the kind of pattern that gets an account flagged.

Exit codes: 0 when stopped, 1 when a message could not be recorded or the
session failed, 3 when another login replaced this one, 4 when the phone
unlinked the device, 5 when WhatsApp refused the client's version, 6 when the
logbook refused an entry, 75 when another process holds the folder, 78 for
bad configuration.
