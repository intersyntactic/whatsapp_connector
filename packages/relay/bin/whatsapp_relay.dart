/// Runs the linked-device session: logs the linked device in from its
/// folder, records each message it receives in the logbook, and stays
/// connected, connecting again when the connection drops. It never sends a
/// message.
///
///   WHATSAPP_DEVICE_FOLDER=/path   the linked device's folder, an absolute
///                                  path, linked first with
///                                  whatsapp_client's tool/link_device.dart;
///                                  only this process may hold it
///   LOGBOOK_SOCKET=/path           the logbook writer's socket, an absolute
///                                  path; its sender table must let this
///                                  user send `whatsapp-linked-event`
///   RAW_DELIVERIES_ROOT=/path      where each delivery's bytes are kept for
///                                  30 days under their sha256: a folder of
///                                  its own, mode 0700, owned by this user,
///                                  outside the logbook and its backups
///
/// A message is acknowledged to WhatsApp only once its entry is written. If
/// a write fails the session ends with exit code 1, so the message stays on
/// WhatsApp's server and comes again when systemd starts it again.
///
/// Exit codes: 0 when stopped (SIGINT or SIGTERM), 1 when a message could
/// not be recorded or the session failed, 3 when another login with these
/// credentials replaced this one, 4 when the phone unlinked this device,
/// 5 when WhatsApp refused this client's version, 6 when the logbook refused
/// an entry (its sender table, most likely), 75 when another process holds
/// the folder, 78 for bad configuration. Only 1 and 75 are worth a restart.
library;

import 'dart:async';
import 'dart:io';

import 'package:is_logbook_client/is_logbook_client.dart';
import 'package:is_relay/is_relay.dart'
    show Opened, RawDeliveriesInDayFolders, RootRefused;
import 'package:is_whatsapp_relay/is_whatsapp_relay.dart';
import 'package:whatsapp_client/whatsapp_client.dart';

/// [jid] with all but the last four characters of its user cut, enough to
/// tell which account is linked without printing a number tied to a phone.
String _lastFour(Jid jid) {
  final user = jid.user;
  return '…${user.substring(user.length < 4 ? 0 : user.length - 4)}'
      '@${jid.server.wire}';
}

Never _abort(String why) {
  stderr.writeln('abort: $why');
  exit(78);
}

Future<void> main() async {
  final env = Platform.environment;
  final folderPath = env['WHATSAPP_DEVICE_FOLDER'] ?? '';
  if (!folderPath.startsWith('/')) {
    _abort('WHATSAPP_DEVICE_FOLDER is not an absolute path');
  }
  final socketPath = env['LOGBOOK_SOCKET'] ?? '';
  if (!socketPath.startsWith('/') || socketPath.contains('\x00')) {
    _abort('LOGBOOK_SOCKET is not an absolute path');
  }

  final rawDeliveries = switch (RawDeliveriesInDayFolders.openFromEnvironment(
    env,
  )) {
    Opened(:final store) => store,
    RootRefused(:final reason) => _abort(
      '${RawDeliveriesInDayFolders.rootVariable}: ${reason.why}',
    ),
  };

  final device = await DeviceFolder.open(Directory(folderPath));
  if (device == null) {
    stderr.writeln('abort: $folderPath is held by another process');
    exit(75);
  }
  final saved = await device.credentials.load();
  final account = saved?.account;
  if (saved == null || account == null) {
    _abort('no linked device in $folderPath; link one first');
  }

  final copies = RawDeliveryCopies(rawDeliveries);
  final writer = LogbookWriter(socketPath);
  final client = await Client.start(
    credentials: saved,
    save: device.credentials.save,
    receiver: (
      sessions: device.sessions,
      senderKeys: device.senderKeys,
      ownSenderKeys: device.ownSenderKeys,
      deliver: recordReceived(
        account: addressesOf(account),
        write: writer.write,
        copies: copies,
        reportGap: (id, part, gap) =>
            stderr.writeln('message $id part $part: $gap'),
      ),
    ),
    askPhoneToResend: true,
    reconnect: true,
  );
  stdout.writeln('whatsapp linked session as ${_lastFour(account.lid)}');

  final stopSignals = [
    for (final signal in [ProcessSignal.sigint, ProcessSignal.sigterm])
      signal.watch().listen((_) => unawaited(client.close())),
  ];
  var code = 0;
  await for (final event in client.events) {
    if (_report(event) case final line?) stderr.writeln(line);
    if (event case ConnectionLost(:final end)) {
      await _recordEnding(writer, end, sessionEnded: false);
    }
    if (event case ClientEnded(:final end)) {
      await _recordEnding(writer, end, sessionEnded: true);
    }
    switch (_endsWith(event)) {
      case final exitCode?:
        code = exitCode;
        unawaited(client.close());
      case null:
        break;
    }
  }
  // Their messages are acknowledged, so they won't come again. The stop
  // signals are still watched, so a second one doesn't cut this short.
  await copies.settled;
  for (final watching in stopSignals) {
    await watching.cancel();
  }
  exit(code);
}

/// Records [end] in the logbook. A write that fails is reported and
/// nothing more: the relay connects again or stops either way.
Future<void> _recordEnding(
  LogbookWriter writer,
  ConnectionEnd end, {
  required bool sessionEnded,
}) async {
  final result = await recordDisconnection(
    LinkedDisconnection.of(end, at: DateTime.now(), sessionEnded: sessionEnded),
    write: writer.write,
  );
  switch (result) {
    case Written() || AlreadyRecorded():
      return;
    case NotTip() || WriteRefused() || WriteFailed() || Unanswered():
      stderr.writeln('ending not recorded: ${result.runtimeType}');
  }
}

/// The exit code [event] ends the session with, or null when it carries on.
/// Ending on a failed record is what brings the message back: WhatsApp
/// hands it over again at the next login.
int? _endsWith(ClientEvent event) => switch (event) {
  // The logbook refused the entry, as it will every time: restarting would
  // only meet the same message and the same refusal.
  DeliverFailed(error: NotRecorded(result: WriteRefused())) => 6,
  DeliverFailed() || ClientFailed() => 1,
  LoginRefused(:final answer) when answer.deviceRemoved => 4,
  LoginRefused(:final answer)
      when answer.reason == LoginRefusalReason.clientOutdated =>
    5,
  LoginRefused() => 1,
  ClientEnded(end: StreamReplacedEnd()) => 3,
  ClientEnded(end: DeviceRemovedEnd()) => 4,
  ClientEnded(end: StreamErrorEnd()) => 1,
  LoggedIn() ||
  PreKeysCounted() ||
  PreKeysUploaded() ||
  MarkedActive() ||
  MessageReceipted() ||
  SenderKeyKept() ||
  OneTimePreKeyUsed() ||
  RetryReceiptSent() ||
  GivenPreKeysRetired() ||
  MessageAbandoned() ||
  MessageUnavailable() ||
  PhoneAskedToResend() ||
  OfflineQueueSent() ||
  MessageNotRead() ||
  MessageRefused() ||
  IdentityChanged() ||
  ReceiptArrived() ||
  MessageResent() ||
  NodeUnhandled() ||
  ClientTrouble() ||
  ConnectionLost() ||
  ReconnectFailed() ||
  ClientEnded() => null,
};

/// One line for [event], naming ids and kinds, never what anyone wrote; null
/// for the routine ones.
String? _report(ClientEvent event) => switch (event) {
  LoggedIn() => 'logged in',
  MessageRefused(:final id) => 'message $id refused',
  ClientTrouble(:final doing, :final error) =>
    'trouble $doing: ${error.runtimeType}',
  LoginRefused(:final answer) => 'login refused: $answer',
  DeliverFailed(:final id, :final part, :final error) =>
    'message $id part $part not recorded: ${error.runtimeType}',
  ClientFailed(:final error) => 'client failed: ${error.runtimeType}',
  ConnectionLost(:final end) => 'connection lost, connecting again: $end',
  ReconnectFailed(:final error) =>
    'could not connect again yet: ${withoutPort(error)}',
  ClientEnded(:final end) => 'ended: $end',
  MessageNotRead(:final id, :final reason) =>
    'message $id left on the server: ${reason.name}',
  MessageAbandoned(:final id, :final retries) =>
    'gave up on message $id after $retries retries',
  PreKeysCounted() ||
  PreKeysUploaded() ||
  MarkedActive() ||
  MessageReceipted() ||
  SenderKeyKept() ||
  OneTimePreKeyUsed() ||
  RetryReceiptSent() ||
  GivenPreKeysRetired() ||
  MessageUnavailable() ||
  PhoneAskedToResend() ||
  OfflineQueueSent() ||
  IdentityChanged() ||
  ReceiptArrived() ||
  MessageResent() ||
  NodeUnhandled() => null,
};
