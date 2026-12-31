import 'dart:typed_data';

import 'package:asl_flutter/asl_flutter.dart';

import 'contracts.dart';

/// Optional platform features for the home bar's agent and voice mode. Kept
/// out of [PlatformServices] (like TerminalToolPlatform) so test platforms and
/// hosts without them still implement the shared contract.
abstract class AgentPlatform {
  /// How to run [argv] inside Arch (through tl-exec, no tab), or null when
  /// the userland isn't installed. [AslCommand.workingDirectory] is Arch's
  /// root folder on the phone.
  Future<AslCommand?> userlandExec(List<String> argv, {String? cwd});

  /// Android speech: `['listen', '<seconds>']` returns what was heard,
  /// `['say', text]` speaks. ok false with the reason when it fails.
  Future<({bool ok, String text})> speech(List<String> args);

  /// Stops anything being spoken now.
  Future<void> speechStop();

  /// The phone's microphone and speaker for agy's live voice: a mic server on
  /// 127.0.0.1:4713 (ANTIGRAVITY_MIC). On starts it (call audio), off stops it.
  /// False when it couldn't start.
  Future<bool> agyAudio(bool on);

  /// Mutes agy's mic link (it sends silence; the call stays up) or unmutes it.
  Future<void> agyAudioMute(bool on);

  /// A short beep through the call audio: agy's live voice is listening now.
  Future<void> voiceReadyTone();

  /// Whether the screen is on (the launcher may start with it off: a restart
  /// in the background).
  Future<bool> screenInteractive();
}

/// Optional native share-sheet bridge for files created in the Linux rootfs.
abstract class AgentFeedbackSharePlatform {
  Future<bool> shareFeedbackFile(String path);
}

/// Durable read state for feedback files, kept outside the Linux home so an
/// agent cannot accidentally overwrite it with a note.
abstract class AgentFeedbackPrefsPlatform {
  Future<Set<String>> openedFeedbackNotes();
  Future<void> setOpenedFeedbackNotes(Set<String> names);
}

/// Optional bridge used by `phone ask` while the home voice session is on.
/// Kept separate so desktop and test implementations need no Android channel.
abstract class PhoneAskVoicePlatform {
  Future<void> setPhoneVoiceState({required bool active, required bool live});

  /// A live agy call owns the microphone. This receives its next user turn.
  void setLivePhoneAskHandler(
    Future<String?> Function(Map<Object?, Object?> ask)? handler,
  );
}

/// `phone voice off|status` from the agent, through the phone bridge.
abstract class PhoneVoiceControlPlatform {
  /// [handler] gets "off" or "status" and returns what `phone voice` prints
  /// ("on", "off", "voice off", "voice is off"); null when nothing handles it.
  void setPhoneVoiceHandler(Future<String> Function(String action)? handler);
}

/// `phone inbox`: messages other agents left for the home agent. The phone side
/// keeps them, and deals with the owner itself when a turn doesn't settle one.
abstract class AgentInboxPlatform {
  /// [handler] is called when new messages wait.
  void setInboxHandler(void Function()? handler);

  /// The messages that wait for a turn (maps: id, from, summary, need,
  /// options, urgent).
  Future<List<Map<Object?, Object?>>> inboxPending();

  /// A turn with [ids] starts; returns those it should still carry.
  Future<List<int>> inboxTurnStarted(List<int> ids);

  /// That turn ended, well or not (or couldn't start).
  Future<void> inboxTurnEnded(List<int> ids);
}

/// Calls from agents (`phone talk`): the phone's side rings, shows the call and
/// carries the texts. Optional, like [AgentPlatform].
abstract class AgentCallPlatform {
  /// [handler] gets the call's events (maps with `event`): ringing (from),
  /// answered, say (text), end (text), mute (on), stopped.
  void setAgentCallHandler(
    Future<void> Function(Map<Object?, Object?> event)? handler,
  );

  /// Tells the phone's side: up (what it speaks with, when not the server),
  /// heard (what the user said), hungUp (the user said bye), ended (why).
  Future<void> agentCallEvent(String event, [String text = '']);
}

/// Optional safety net for a typed home-agent turn that accidentally leaves a
/// question in the hidden home bar while another app is foregrounded.
abstract class AgentQuestionPlatform {
  /// The app currently in front according to Accessibility, or null when that
  /// cannot be known.
  Future<String?> foregroundPackage();

  /// Shows the standard phone-ask text overlay. Null means it was dismissed,
  /// timed out, or could not be shown.
  Future<String?> askAgentQuestion(String question);
}

/// The phone's mic and speaker for a custom voice server over SSH (it hears and
/// speaks; the phone only carries the sound). Optional, like [AgentPlatform].
abstract class SpeechAudioPlatform {
  /// Call mode on; the mic (16 kHz s16 mono, voice communication with the
  /// echo canceller and noise suppressor where the phone has them) and the
  /// speaker (24 kHz s16 mono). False when the mic can't open.
  Future<bool> speechAudioStart();

  /// Plays [pcm] (24 kHz s16 mono) after what's already queued.
  Future<void> speechAudioPlay(Uint8List pcm);

  /// Whether [speechAudioPlayOpus] works here (the phone has an Opus decoder).
  Future<bool> speechAudioOpus();

  /// Plays Opus voice (24 kHz mono; packets, each a uint16 LE length then the
  /// packet) after what's already queued.
  Future<void> speechAudioPlayOpus(Uint8List packets);

  /// Stops playing at once and drops what's queued (the user talked over it).
  Future<void> speechAudioFlush();

  /// Mic and speaker off, call mode off.
  Future<void> speechAudioStop();

  /// The mic's sound, a [Uint8List] every 40 ms, and whether the speaker is
  /// playing, a [bool] each time that changes.
  Stream<Object> get speechAudioEvents;
}

/// A voice button outside the app (a headset's, or the side button's long
/// press, through the digital assistant role) turns voice mode on and off.
/// Optional, like [AgentPlatform]. The press arrives as the platform event
/// `voiceTrigger`.
/// The app's own speech listen for voice mode: like `speech listen`, and it
/// emits `voiceSpeech:start` when the user starts speaking and
/// `voiceSpeech:end` when they stop (the rail line shows "you're speaking").
abstract class VoiceListenPlatform {
  /// Listens up to [seconds]; ok with the text heard, or not ok with why.
  Future<({bool ok, String text})> voiceListen(int seconds);
}

abstract class VoiceTriggerPlatform {
  /// Whether the launcher can be the digital assistant app and answer the
  /// voice button at all (off: it isn't offered as one).
  Future<void> setVoiceTrigger(bool on);

  /// Voice mode is on or off: while on, the phone keeps the mic with the
  /// screen locked, and a headset's voice button turns it off.
  Future<void> voiceActive(bool on);

  /// The voice pill over other apps ("display over other apps"): voice on or
  /// off, its phase, muted, working, and ARGB colours. Shown by the platform
  /// only while voice is on and the launcher is behind another app. Answers
  /// whether the user allowed drawing over other apps.
  Future<bool> voicePill(Map<String, Object?> state);
}

/// The answer to a request typed at home (voice off) that arrives with the
/// launcher behind another app.
abstract class AutoPillPlatform {
  /// Brings the answer to the user over the app in front: `shown` ([text], the
  /// whole turn, in the card out of the pill), `notified` (no right to draw
  /// over apps: a notification with [reply], what the agent said; tapped,
  /// it comes back as the event `voicePill:historyAt:<microseconds>` of [at],
  /// when the request was logged), `busy` (another card is open there; the
  /// event `voicePill:cardClosed` says when it closed) or `waits` (nobody can
  /// see it there now).
  Future<String> pillAnswer({
    required String title,
    required String text,
    required String reply,
    required String request,
    DateTime? at,
  });
}

/// The card over other apps that grows out of the voice pill there (the
/// over-app twin of the home blob). Each call shows only while another app is
/// in front and drawing over apps is allowed, and answers whether it showed.
abstract class OverAppPillPlatform {
  /// Long press on the pill over another app: the history list, oldest first
  /// (as the home history lists it). Each row: `kind` (entry or canvas),
  /// `title`, `subtitle` and `state` (done, failed, running). A tapped row
  /// comes back as the event `voicePill:historyOpen:<index>`.
  Future<bool> pillHistory(List<Map<String, Object?>> rows);

  /// A canvas from history ([events]: its `agentShow:` events), reopened in
  /// the card, with the way back to the list.
  Future<bool> pillShowCanvas(List<String> events, String title);

  /// A message in full: the agent's reply or a command's output. [detail]:
  /// opened from the history list (with the way back). [reply]: the agent's
  /// reply arriving by itself (it waits while something else is open there).
  /// [live]: an entry still running, opened from history; [pillUpdateText]
  /// sends it again as it grows.
  Future<bool> pillShowText({
    required String title,
    required String text,
    bool mono = true,
    bool detail = false,
    bool reply = false,
    bool live = false,
  });

  /// The running entry opened from history ([pillShowText] with `live`)
  /// grew: its whole [text] now; [live] false once it finished. Answers false
  /// when the card no longer shows it (closed, back at the list, another row).
  Future<bool> pillUpdateText({
    required String title,
    required String text,
    bool mono = true,
    bool live = true,
  });

  /// Fresher rows for the over-app history list ([pillHistory]'s shape): an
  /// entry finished while its card was open, so Back returns to a list that
  /// no longer shows it running. False when no history is open there.
  Future<bool> pillHistoryRows(List<Map<String, Object?>> rows);
}

/// A photo from the image task's camera: where the agent can read it in Linux
/// (an absolute path), the caption burned into it (the user's instruction),
/// and where it is in the phone's gallery.
class CameraShot {
  const CameraShot({
    required this.path,
    this.caption = '',
    this.galleryUri,
    this.fromGallery = false,
    this.file,
  });

  final String path;
  final String caption;
  final String? galleryUri;

  /// Chosen from the phone's gallery ("Choose from gallery" in the home chat)
  /// rather than just taken with the camera; the agent is told so.
  final bool fromGallery;

  /// The same photo as a path the app itself can read (for a preview); null
  /// when only [path] (in Linux) is known.
  final String? file;

  /// This photo with the user's [caption] (the caption step after the gallery).
  CameraShot withCaption(String caption) => CameraShot(
    path: path,
    caption: caption.trim(),
    galleryUri: galleryUri,
    fromGallery: fromGallery,
    file: file,
  );

  static CameraShot? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final path = raw['path'];
    if (path is! String || path.isEmpty) return null;
    final caption = raw['caption'];
    final gallery = raw['galleryUri'];
    return CameraShot(
      path: path,
      caption: caption is String ? caption.trim() : '',
      galleryUri: gallery is String && gallery.isNotEmpty ? gallery : null,
    );
  }
}

/// The image task's full-screen camera (the camera button by the home bar's
/// mic and in the voice pill). Optional, like [AgentPlatform].
abstract class CameraTaskPlatform {
  /// Opens the camera; the captioned photo once sent, null when closed.
  Future<CameraShot?> takePhotoTask();

  /// Android's photo picker (one image) for the home chat's "Choose from
  /// gallery": the picked photo is copied into Linux (~/images, like the
  /// camera's); answers it uncaptioned ([CameraShot.fromGallery], with
  /// [CameraShot.file] for the preview), null when closed.
  Future<CameraShot?> pickGalleryPhoto();
}

/// API keys for the direct-API agent, kept encrypted on the device (Android
/// keystore). Never logged and never part of exported settings.
abstract class ApiKeyStore {
  Future<void> setApiKey(String provider, String key);
  Future<String?> getApiKey(String provider);
  Future<void> deleteApiKey(String provider);
  Future<bool> hasApiKey(String provider);
}

/// Optional Android bridge for Feature 1 (Named task accessibility recording
/// with floating Stop/Cancel pill) and Feature 2 (AlarmManager scheduled tasks).
abstract class TaskAutomationPlatform {
  /// Begins recording accessibility actions for [taskName], puts the launcher in
  /// the background, and shows the floating `"Recording <taskName>"` pill.
  /// Returns null when recording started, or a human-readable error string.
  Future<String?> startTaskRecording({
    required String slug,
    required String taskName,
  });

  /// Stops an active task recording if one is running.
  Future<Map<String, Object?>?> stopTaskRecording({bool cancel = false});

  /// Callback invoked when the user taps **Stop** or **Cancel** on the floating
  /// recording indicator.
  void setTaskRecordingListener(
    void Function(Map<String, Object?> payload)? listener,
  );

  /// Syncs the scheduled tasks list to native storage and registers/updates
  /// `AlarmManager` exact alarms.
  Future<void> syncScheduledTasks(List<Map<String, Object?>> tasks);

  /// Reads the native scheduled tasks state (reflecting any background or boot
  /// runs / missed runs that happened while Flutter was not attached).
  Future<List<Map<String, Object?>>> loadScheduledTasks();

  /// Whether Android allows exact alarms (`AlarmManager.canScheduleExactAlarms`).
  Future<bool> canScheduleExactAlarms();

  /// Opens the system exact-alarm permission screen when needed (Android 12+).
  Future<bool> requestExactAlarmPermission();

  /// Triggers a scheduled task run natively (posting start/end notifications
  /// and holding a wake lock, identical to an alarm trigger).
  Future<void> runScheduledTaskNow(String scheduleId);

  /// Registers the Dart executor that carries out a scheduled task through
  /// `HomeAgent` and returns `{ok: bool, summary: String}`.
  void setScheduledTaskRunner(
    Future<({bool ok, String summary})> Function(Map<String, Object?> schedule)?
    runner,
  );
}
