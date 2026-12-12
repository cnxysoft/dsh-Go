// Fitting a model to her with the person's own AI (docs/design/companion.md).
//
// The stage reports what the model is (its probe: parameters with the names
// the editor gave them, expressions, motions, what the rules already linked).
// When something only judgement can settle is left — which parameter turns
// the head, which expression is shy, where the head is — the person's model
// is asked once and answers with an adapter: data only, never code. Every
// part of the answer is checked against the probe before it's written to
// `character/adapter.json`, which the stage wears at once (stage.js
// `adapter`). Nothing of the model itself is sent: names and numbers only.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:dsh_client/dsh_client.dart' show companionAgentRequestMaxBytes, encodeCompanionAuxiliaryRequest;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'companion_adapt_contract.dart';
import 'companion_host_memory_transport.dart';
import 'companion_light.dart';
import 'companion_memory_worker.dart';

export 'companion_adapt_contract.dart';

class CompanionAdaptError implements Exception {
  const CompanionAdaptError(this.reason);

  /// `too-large`: the request exceeds the Host limit;
  /// `unreadable`: the answer had no adapter in it; `empty`: nothing usable;
  /// `truncated`/`blank`/`refused`: the Host reported why an answer could not
  /// be read, so the page can say which happened instead of guessing.
  final String reason;

  @override
  String toString() => 'CompanionAdaptError($reason)';
}

/// Asks the person's model (the light route) and checks its answer.
/// Throws [CompanionLightError] for the request, [CompanionAdaptError] for
/// an answer that can't be used.
Future<Map<String, Object?>> companionAdaptAsk({
  required http.Client client,
  required String apiKey,
  required CompanionProbe probe,
  String? note,
  Map<String, Object?>? current,
  CompanionAdaptEvidence evidence = const CompanionAdaptEvidence(),
  void Function()? onSent,
  void Function(CompanionUsage usage)? onUsage,
  void Function(Map<String, Object?> usage, {required bool partial})? onUsageSettled,
}) async {
  final text = StringBuffer();
  await for (final delta in streamCompanionReply(
    client: client,
    apiKey: apiKey,
    system: companionAdaptSystem,
    lines: [CompanionLine.user(companionAdaptRequest(probe, note: note, current: current, evidence: evidence))],
    maxTokens: 3000,
    onSent: onSent,
    onUsage: onUsage,
    onUsageSettled: onUsageSettled,
  )) {
    text.write(delta);
  }
  return companionAdaptFromText(text.toString(), probe: probe, evidence: evidence);
}

/// Reads one answer and checks it against [probe]; throws
/// [CompanionAdaptError] when it carries no usable adapter.
Map<String, Object?> companionAdaptFromText(
  String text, {
  required CompanionProbe probe,
  CompanionAdaptEvidence evidence = const CompanionAdaptEvidence(),
}) {
  final answer = companionAdaptJson(text);
  if (answer == null) throw const CompanionAdaptError('unreadable');
  final (:adapter, dropped: _) = companionAdapterCheck(answer, probe, evidence: evidence);
  if (companionAdapterEmpty(adapter)) throw const CompanionAdaptError('empty');
  return adapter;
}

/// Asks through her own route instead of the phone's DeepSeek client: a Host
/// session's model (third-party providers included) when one is open, the
/// phone's direct route otherwise. The answer is checked like
/// [companionAdaptAsk]'s; transport errors reach the caller so the page can
/// tell "no model" from "it failed".
Future<Map<String, Object?>> companionAdaptAskOn({
  required CompanionMemoryTransport transport,
  required CompanionProbe probe,
  Future<void>? cancelled,
  String? note,
  Map<String, Object?>? current,
  CompanionAdaptEvidence evidence = const CompanionAdaptEvidence(),
  void Function()? onSent,
  void Function(CompanionUsage usage)? onUsage,
  void Function(Map<String, Object?> usage, {required bool partial})? onUsageSettled,
}) async {
  final random = Random.secure();
  final id = List.generate(16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  final requestId = 'adapt-$id';
  const category = 'followup';
  const maxTokens = 3000;
  bool fits(String input) {
    if (transport is! CompanionHostMemoryTransport) return true;
    final body = encodeCompanionAuxiliaryRequest(
      transport.capability,
      requestId: requestId,
      kind: category,
      system: companionAdaptSystem,
      input: input,
      maxTokens: maxTokens,
    );
    return body.length <= companionAgentRequestMaxBytes;
  }

  final input = companionAdaptHostRequest(probe, fits: fits, note: note, current: current, evidence: evidence);
  if (input == null) throw const CompanionAdaptError('too-large');
  final done = Completer<void>();
  Map<String, Object?>? pendingUsage;
  try {
    final reply = await transport.call(
      requestId: requestId,
      reservedModel: companionLightModel,
      category: category,
      system: companionAdaptSystem,
      input: input,
      maxTokens: maxTokens,
      cancelled: cancelled == null ? done.future : Future.any([done.future, cancelled]),
      onDispatchUncertain: () {},
      onSent: () => onSent?.call(),
      // The Host can deliver a receipt before its error proves no dispatch.
      onUsage: (raw) => pendingUsage = raw,
    );
    // A cut-off answer may still look like a complete JSON object after the
    // parser slices from the first brace to the last, so refuse the finish the
    // Host reports before reading it. A refusal or an empty answer carries no
    // adapter either; naming each lets the page say which happened.
    if (reply.terminal == 'max_tokens') throw const CompanionAdaptError('truncated');
    if (reply.terminal == 'refusal') throw const CompanionAdaptError('refused');
    if (reply.text.trim().isEmpty) throw const CompanionAdaptError('blank');
    return companionAdaptFromText(reply.text, probe: probe, evidence: evidence);
  } on CompanionAuxiliaryError catch (error) {
    if (error.notSent) pendingUsage = null;
    if (error.code == 'request-limit' || error.httpStatus == 413) throw const CompanionAdaptError('too-large');
    rethrow;
  } finally {
    // The phone route closes its HTTP client when this resolves; the Host
    // route treats it as a late abort, which is harmless after an answer.
    done.complete();
    final raw = pendingUsage;
    if (raw != null) {
      final receipt = CompanionUsage.fromReceipt(raw);
      onUsage?.call(receipt);
      onUsageSettled?.call(CompanionUsage.normalizedTelemetry(raw) ?? receipt.telemetry, partial: !receipt.complete);
    }
  }
}

/// `character/adapter.json` of the pack at [pack].
File companionAdapterFile(Directory pack) => File('${pack.path}/character/adapter.json');

Future<Map<String, Object?>?> companionAdapterRead(Directory pack) async {
  try {
    final decoded = jsonDecode(await companionAdapterFile(pack).readAsString());
    return decoded is Map ? decoded.cast<String, Object?>() : null;
  } on Object {
    return null;
  }
}

/// Writes [adapter] for the model at [probe] (with its moc3's fingerprint,
/// so it can be matched to the same model later).
Future<void> companionAdapterWrite(Directory pack, CompanionProbe probe, Map<String, Object?> adapter) async {
  final file = companionAdapterFile(pack);
  final fingerprint = await companionMocFingerprint(pack, probe);
  final temp = File('${file.path}.part');
  await temp.writeAsString(jsonEncode({...adapter, 'moc': ?fingerprint}), flush: true);
  await temp.rename(file.path);
}

Future<void> companionAdapterRemove(Directory pack) async {
  final file = companionAdapterFile(pack);
  if (await file.exists()) await file.delete();
}

/// The moc3's sha256, or null when it can't be read.
Future<String?> companionMocFingerprint(Directory pack, CompanionProbe probe) async {
  if (probe.moc.isEmpty || probe.moc.split('/').contains('..')) return null;
  try {
    return (await sha256.bind(File('${pack.path}/character/${probe.moc}').openRead()).first).toString();
  } on Object {
    return null;
  }
}

/// Whether the person has said yes to a fitting once (an offer, or the menu):
/// until then nothing goes out on its own.
const _consentKey = 'companion_adapt_consented';

Future<bool> companionAdaptConsented() async {
  try {
    return (await SharedPreferences.getInstance()).getBool(_consentKey) ?? false;
  } on Object {
    return false;
  }
}

Future<void> companionAdaptSetConsented(bool yes) async =>
    (await SharedPreferences.getInstance()).setBool(_consentKey, yes);

/// Whether models are fitted on their own when they arrive (on unless turned off).
const _autoKey = 'companion_adapt_auto';

Future<bool> companionAdaptAuto() async {
  try {
    return (await SharedPreferences.getInstance()).getBool(_autoKey) ?? true;
  } on Object {
    return true;
  }
}

Future<void> companionAdaptSetAuto(bool on) async => (await SharedPreferences.getInstance()).setBool(_autoKey, on);

/// An automatic try happens once per model, whatever came of it.
String _triedKey(String fingerprint) => 'companion_adapt_tried_$fingerprint';

Future<bool> companionAdaptTried(String fingerprint) async {
  try {
    return (await SharedPreferences.getInstance()).getBool(_triedKey(fingerprint)) ?? false;
  } on Object {
    return false;
  }
}

Future<void> companionAdaptMarkTried(String fingerprint) async {
  try {
    await (await SharedPreferences.getInstance()).setBool(_triedKey(fingerprint), true);
  } on Object {
    // Then it may try again next time.
  }
}
