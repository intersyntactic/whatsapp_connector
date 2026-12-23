# whatsapp_connector

WhatsApp's connector on the linked-device route: a program that is a linked
device of a WhatsApp account, the way WhatsApp Web is, built on
[whatsapp_client](https://github.com/enspyrco/whatsapp_client). The Cloud API
route is [whatsapp_business_connector](https://github.com/intersyntactic/whatsapp_business_connector).

- [`packages/relay`](packages/relay), `is_whatsapp_relay`: records each
  message the linked device receives in the logbook. It never sends.

There is no acting half yet, so no vocabulary package either.
