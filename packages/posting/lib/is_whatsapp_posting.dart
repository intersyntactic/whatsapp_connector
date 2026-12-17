/// The agent's posts to WhatsApp through Meta's Cloud API:
/// [WhatsAppPostRequests] splits a granted post into the text of each
/// message, and gives the rule Meta's answers are read by. The ids a post is
/// addressed by, and [whatsAppPostEndpoint], where a post to one
/// conversation goes, are here too.
library;

export 'src/whatsapp_ids.dart';
export 'src/whatsapp_post_endpoint.dart';
export 'src/whatsapp_post_requests.dart';
