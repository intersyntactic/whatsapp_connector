# WhatsApp's connector

WhatsApp for intersyntactic. A message to the business number on Meta's
Cloud API, one-to-one or in a group, is recorded in the logbook with what it
means, so it can start or join a conversation with an agent.

A connector knows one outside platform and is named for it alone. This one
has a relay, which takes Meta's webhooks in, and a posting half, which draws
the agent's posts as request bodies for the flight director to check against
WhatsApp's signed-off post shape. It sends nothing itself.
The linked-device route is still to be built; its earlier code can be read
at the tag `is_whatsapp_connector-v0.8.0`.

## How a message travels

```
Meta ──▶ whatsapp-relay ──▶ logbook ──▶ docking station ──▶ trajectory
         (is_whatsapp_relay: (keeps each   (reads what the
          checks and          POST whole)   translator said)
          translates)
```

## The packages

This repo is a pub workspace: the root `pubspec.yaml` lists the members, and
they resolve together into one `pubspec.lock`.

| Package | Folder | Holds |
|---|---|---|
| `is_whatsapp_posting` | `packages/posting` | `whatsAppCloudShape`, WhatsApp's post shape as data for sign-off, and `drawWhatsAppPost`, also run as the `whatsapp-post-drawing` program: a granted post drawn into the body of each Cloud API request, or a refusal to draw it. Reading grants from the logbook is not built yet. [Its README](packages/posting/README.md). |
| `is_whatsapp_relay` | `packages/relay` | The `whatsapp-relay` program, the public entry point for Meta's webhooks: each POST's signature and business number checked, its bytes parsed, and `WhatsAppEventTranslator` saying what each message in it is. [Its README](packages/relay/README.md) says how to run it. |
| `is_whatsapp_vocabulary` | `packages/vocabulary` | What the relay and the posting half agree on: the ids a post is addressed by, and `whatsAppPostEndpoint`, the values a conversation's posts pin. [Its README](packages/vocabulary/README.md). |

## The linked-device route can get a WhatsApp account banned

This repo is not affiliated with, authorized or endorsed by WhatsApp or
Meta. The linked-device route, when it is built, runs an unofficial WhatsApp
client. WhatsApp's Terms of Service say that if you use the service by
automated or other means in the ways they list, WhatsApp "may take action
with respect to your account, including disabling or suspending your
account". Use only a number you can afford to lose. The Cloud API is Meta's
official Business API, governed by Meta's business terms instead.

## Checking it

```
dart pub get
dart analyze --fatal-infos
(cd packages/relay && dart test && dart run tool/mutate.dart)
(cd packages/posting && dart test)
(cd packages/vocabulary && dart test)
```
