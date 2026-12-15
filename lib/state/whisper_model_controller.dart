import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/veil_bundle.dart';
import '../data/whisper_model_store.dart';
import '../core/profile_model_work.dart';
import 'profile_model_work.dart';
import 'identity_scoped_prefs.dart';
import 'providers.dart';
import 'whisper_ffi.dart';
import 'transcription_controller.dart';

/// Injectable so tests drive the controller without a network.
final whisperModelStoreProvider = Provider<WhisperModelStore>(
  (ref) => WhisperModelStore(),
);

/// Whether this platform has a whisper build at all.
///
/// A provider rather than a direct call into the FFI statics, so the decision
/// "is transcription possible here" can be answered in a test that has no
/// native library — and so the controller does not reach into a static class
/// to make it.
final whisperNativeProbeProvider = Provider<Future<bool> Function()>(
  (ref) => () async {
    await WhisperTranscriber.ensureResolved();
    return WhisperTranscriber.nativeReady();
  },
);

enum WhisperModelPhase { absent, downloading, ready, failed }

class WhisperModelState {
  const WhisperModelState({
    this.phase = WhisperModelPhase.absent,
    this.progress,
    this.error,
    this.resumeFraction,
  });

  final WhisperModelPhase phase;

  /// 0..1 once the transfer reports, null before the first tick. The store
  /// always knows the fraction (the size is pinned), so null here means "not
  /// started yet", never "cannot tell".
  final double? progress;
  final String? error;

  /// How much of an interrupted attempt is already on disk, 0..1, or null if
  /// there is nothing to resume. Shown so the offer can say "continue" rather
  /// than "download 57 MB" — a person on mobile data decides differently when
  /// they know most of it is already there.
  final double? resumeFraction;

  bool get isBusy => phase == WhisperModelPhase.downloading;
  bool get isReady => phase == WhisperModelPhase.ready;
}

/// Owns the on-demand speech model: whether it is here, fetching it, and
/// dropping it again.
///
/// The model is deliberately not in the build (57 MiB, 63% of the download,
/// for a feature most people never touch), so the app has to be able to say
/// "not yet" without that reading as "broken".
class WhisperModelController extends Notifier<WhisperModelState> {
  late ProfileModelWork _work;
  int _epoch = 0;
  ProfileModelTask? _begin({String? lane}) {
    final epoch = _epoch;
    return _work.begin(lane: lane, stillCurrent: () => epoch == _epoch);
  }

  bool _current(ProfileModelTask task) => ref.mounted && task.current;

  /// Set by [cancel], read by the store between chunks.
  bool _cancelRequested = false;

  /// One automatic attempt per session. A person who declines by leaving is
  /// not asked again on the next screen; a deliberate retry is a tap away.
  bool _autoAttempted = false;
  @override
  WhisperModelState build() {
    _work = ref.read(profileModelWorkProvider);
    _epoch++;
    _autoAttempted = false;
    ref.onDispose(() => _epoch++);
    // After build, not during: refresh() consults `state`, and reading it
    // while the provider is still being created is a circular read.
    Future.microtask(refresh);
    return const WhisperModelState();
  }

  WhisperModelStore get _store => ref.read(whisperModelStoreProvider);

  Future<void> refresh() {
    if (!ref.mounted) return Future.value();
    final task = _begin();
    if (task == null) return Future.value();
    return task.run(() => _refreshOwned(task));
  }

  Future<void> _refreshOwned(ProfileModelTask task) async {
    // A download in flight must not be overwritten by a stale probe.
    if (state.isBusy) return;
    final store = _store;
    final installed = await store.isInstalled();
    if (!_current(task)) return;
    final pending = installed ? 0 : await store.pendingBytes();
    // The screen can be gone by now — the initial probe is scheduled from
    // build() and a person can leave before a disk check returns. Assigning
    // state to a disposed provider throws, and that exception would reach the
    // error report as a fault nobody caused.
    if (!_current(task)) return;
    // And a download may have STARTED during those two awaits: the check at
    // the top of this method was true when it ran and is not any more. That
    // is not hypothetical — build() schedules this probe and the session
    // start kicks off the background fetch immediately after, so the probe's
    // stale answer would land on top of a running transfer and the UI would
    // show an offer for a download already in progress.
    if (state.isBusy) return;
    state = WhisperModelState(
      phase: installed ? WhisperModelPhase.ready : WhisperModelPhase.absent,
      resumeFraction: pending > 0
          ? pending / WhisperModelStore.expectedBytes
          : null,
    );
  }

  /// Record that this profile is willing to have the model fetched on its own.
  ///
  /// Tapping Download IS the agreement — nobody should be asked twice for the
  /// same thing — so the deliberate path sets it and the automatic path reads
  /// it.
  Future<void> _rememberAutoFetchConsent(ProfileModelTask task) async {
    try {
      final prefs = await ref.read(prefsProvider.future);
      if (!_current(task)) return;
      await prefs.setBool(
        identityScopedPrefKey(kWhisperAutoFetchPrefKey),
        true,
      );
    } catch (_) {
      // Best-effort: failing to remember the answer costs one extra tap next
      // time, and is not a reason to fail the download the person asked for.
    }
  }

  Future<bool> _hasAutoFetchConsent() async {
    try {
      final prefs = await ref.read(prefsProvider.future);
      return prefs.getBool(identityScopedPrefKey(kWhisperAutoFetchPrefKey)) ??
          false;
    } catch (_) {
      // Unreadable preferences mean we do not know the answer, and "we do not
      // know" is not consent.
      return false;
    }
  }

  Future<bool> download() {
    if (!ref.mounted || state.isBusy) return Future.value(false);
    final task = _begin(lane: 'speech');
    if (task == null) return Future.value(false);
    return task.run(() => _downloadOwned(task));
  }

  Future<bool> _downloadOwned(ProfileModelTask task) async {
    // Pressing twice must not start two 57 MiB transfers.
    if (state.isBusy) return false;
    // Reaching here means a person chose it, on purpose, from Settings or from
    // under a voice message. That is the consent the automatic path waits for.
    final consent = _begin();
    if (consent != null) {
      unawaited(consent.run(() => _rememberAutoFetchConsent(consent)));
    }
    _cancelRequested = false;
    state = const WhisperModelState(phase: WhisperModelPhase.downloading);
    final result = await _store.download(
      isCancelled: () => _cancelRequested || !task.current,
      onProgress: (progress) {
        if (_current(task) && state.isBusy) {
          state = WhisperModelState(
            phase: WhisperModelPhase.downloading,
            progress: progress,
          );
        }
      },
    );
    if (!_current(task)) return false;
    if (result.succeeded) {
      // The transcriber caches the resolved path and would keep answering
      // "no model" with one sitting right there.
      WhisperTranscriber.forgetResolved();
      // The first-run offer may already have closed while downloading.
      ref.invalidate(transcriptionAvailableProvider);
      ref.invalidate(transcriptionNativeReadyProvider);
      state = const WhisperModelState(phase: WhisperModelPhase.ready);
      return true;
    }
    if (result.wasCancelled) {
      // Not an error: back to the offer, which will now say "continue".
      final fraction = await _pendingFraction();
      if (!_current(task)) return false;
      state = WhisperModelState(resumeFraction: fraction);
      return false;
    }
    // Keep the resume marker: a failed transport attempt usually left bytes.
    final fraction = await _pendingFraction();
    if (!_current(task)) return false;
    state = WhisperModelState(
      phase: WhisperModelPhase.failed,
      error: result.error,
      resumeFraction: fraction,
    );
    return false;
  }

  /// Install the speech model from a .veilaudio file — picked from disk, or
  /// received in a chat — rather than fetched over the internet.
  ///
  /// This has a guarantee the translation import cannot offer: the right hash
  /// is KNOWN. WhisperModelStore pins it, so a bundle from a stranger is
  /// checked against what this build expects, not merely against its own
  /// claim about itself. A substituted model carrying a manifest of its own
  /// gets no further than the line below, and it gets there before 57 MiB have
  /// been written.
  Future<bool> importBundle(String path) {
    if (!ref.mounted || state.isBusy) return Future.value(false);
    final task = _begin(lane: 'speech');
    if (task == null) return Future.value(false);
    return task.run(() => _importOwned(path, task));
  }

  Future<bool> _importOwned(String path, ProfileModelTask task) async {
    final VeilBundleInfo info;
    try {
      info = await inspectBundle(File(path));
    } on VeilBundleException catch (e) {
      if (!_current(task)) return false;
      final fraction = await _pendingFraction();
      if (!_current(task)) return false;
      state = WhisperModelState(
        phase: WhisperModelPhase.failed,
        error: e.message,
        resumeFraction: fraction,
      );
      return false;
    }
    if (!_current(task)) return false;
    if (info.kind != kBundleSpeech) {
      final fraction = await _pendingFraction();
      if (!_current(task)) return false;
      state = WhisperModelState(
        phase: WhisperModelPhase.failed,
        error: 'this is a ${info.kind} bundle, not a speech model',
        resumeFraction: fraction,
      );
      return false;
    }
    if (info.files.single.sha256 != WhisperModelStore.expectedSha256) {
      final fraction = await _pendingFraction();
      if (!_current(task)) return false;
      state = WhisperModelState(
        phase: WhisperModelPhase.failed,
        error: 'this is not the speech model this build expects',
        resumeFraction: fraction,
      );
      return false;
    }

    state = const WhisperModelState(phase: WhisperModelPhase.downloading);
    final root = await _store.modelDirectory();
    if (!_current(task)) return false;
    final result = await installBundle(
      File(path),
      modelsRoot: root,
      onProgress: (progress) {
        if (_current(task) && state.isBusy) {
          state = WhisperModelState(
            phase: WhisperModelPhase.downloading,
            progress: progress,
          );
        }
      },
    );
    if (!_current(task)) return false;
    if (!result.succeeded) {
      final fraction = await _pendingFraction();
      if (!_current(task)) return false;
      state = WhisperModelState(
        phase: WhisperModelPhase.failed,
        error: result.error,
        resumeFraction: fraction,
      );
      return false;
    }
    // The transcriber caches the resolved path and would keep answering
    // "no model" with one sitting right there.
    WhisperTranscriber.forgetResolved();
    await refresh();
    return _current(task);
  }

  /// Fetch the model in the background if it is missing.
  ///
  /// Nobody should have to know a speech model exists, let alone go looking
  /// for it in Settings: transcription either works or it does not. So this
  /// runs once when the session opens and quietly puts the model in place.
  ///
  /// Quietly is the operative word. The person did not ask for this, so a
  /// failure produces no dialog and no toast — the state simply stays
  /// "absent", and the offer in Settings and under a voice message is there
  /// for anyone who wants to retry deliberately.
  ///
  /// Three things stop it before it starts: a download already running (the
  /// person got there first), a model already installed, and a platform with
  /// no whisper build at all — on iOS there is none, and 57 MB that cannot
  /// help is worse than no transcription.
  Future<void> ensureDownloadedInBackground() {
    if (!ref.mounted) return Future.value();
    final task = _begin();
    if (task == null) return Future.value();
    return task.run(() => _ensureDownloadedOwned(task));
  }

  Future<void> _ensureDownloadedOwned(ProfileModelTask task) async {
    if (_autoAttempted || state.isBusy) return;
    _autoAttempted = true;
    // Nobody asked for this, and it is not free of consequence: ~57 MiB from a
    // public CDN tells that CDN this device runs xVeil, from this IP, at this
    // minute, with a traffic shape distinctive enough to recognise again
    // (audit XV-05). The deliberate offer in Settings and under a voice
    // message is unchanged — tapping it is the agreement, and from then on
    // this path may run without asking again.
    if (!await _hasAutoFetchConsent()) return;
    if (!_current(task)) return;
    if (!await ref.read(whisperNativeProbeProvider)()) return;
    if (!_current(task)) return;
    if (await _store.isInstalled()) {
      if (_current(task)) {
        state = const WhisperModelState(phase: WhisperModelPhase.ready);
      }
      return;
    }
    if (!_current(task)) return;
    await download();
  }

  /// Ask the running transfer to stop. It finishes the chunk in flight and
  /// keeps what it has, so the next tap resumes rather than restarts.
  void cancel() {
    if (ref.mounted && state.isBusy) _cancelRequested = true;
  }

  Future<double?> _pendingFraction() async {
    final pending = await _store.pendingBytes();
    return pending > 0 ? pending / WhisperModelStore.expectedBytes : null;
  }

  Future<void> remove() {
    if (!ref.mounted || state.isBusy) return Future.value();
    final task = _begin(lane: 'speech');
    if (task == null) return Future.value();
    return task.run(() => _removeOwned(task));
  }

  Future<void> _removeOwned(ProfileModelTask task) async {
    await _store.remove();
    WhisperTranscriber.forgetResolved();
    if (!_current(task)) return;
    state = const WhisperModelState();
  }
}

final whisperModelControllerProvider =
    NotifierProvider<WhisperModelController, WhisperModelState>(
      WhisperModelController.new,
    );
