import '../../companion/companion_host_memory_transport.dart';
import '../../companion/companion_light.dart';
import '../../companion/companion_memory_worker.dart';
import '../../l10n/l10n.dart';

/// The room selection is captured before dispatch. Neither provider error text
/// nor arbitrary server codes belong in the bubble.
String companionAdaptFailure(L10n l10n, CompanionHostMemoryTransport host, CompanionAuxiliaryError error) {
  final status = error.httpStatus;
  final failure = companionHostFailure(error.code, httpStatus: status);
  if (failure == CompanionHostFailure.busy) return l10n.companionLightBusy;
  if (failure == CompanionHostFailure.selectionChanged) return l10n.companionHostSelectionChanged;
  final reason = switch (error.code) {
    'invalid-request' ||
    'companion/invalid-request' ||
    'companion/auxiliary-invalid-request' => l10n.companionAdaptInvalidInput,
    'MISSING_CREDENTIAL' => l10n.companionAdaptCredential,
    'INVALID_CREDENTIAL' => l10n.chatErrApiKey,
    'AUTH' => status == 401 ? l10n.chatErrApiKey : l10n.chatErrForbidden,
    'INVALID_REQUEST' => l10n.companionAdaptRequestRejected,
    'QUOTA' => l10n.chatErrBalance,
    'ACCOUNT_QUOTA' => l10n.chatErrAccountQuota,
    'CONTEXT_WINDOW_EXCEEDED' => l10n.companionAdaptTooLarge,
    'CLIENT_UPGRADE_REQUIRED' => l10n.chatErrEngineOutdated,
    'MODEL_UNSUPPORTED' || 'UNKNOWN_MODEL' || 'MISSING_MODEL' => l10n.chatErrModelUnsupported,
    'UNSUPPORTED_REASONING_EFFORT' => l10n.chatErrReasoningEffortUnsupported,
    'TIMEOUT' => l10n.chatErrModelTimeout,
    'TRANSPORT' || 'transport-error' => l10n.chatErrModelConnection,
    'SERVER' => l10n.chatErrModelUnavailable,
    _ when error.configuration || failure == CompanionHostFailure.unavailable => l10n.companionAdaptUnavailable,
    _ => l10n.companionAdaptUnknown,
  };
  return l10n.companionAdaptModelRejected(
    '${host.provider} / ${host.model}',
    status != null && status >= 400 ? '$reason (HTTP $status)' : reason,
  );
}
