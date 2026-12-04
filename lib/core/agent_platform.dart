import 'contracts.dart';

import 'package:asl_flutter/asl_flutter.dart';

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

  /// A short beep through the call audio: agy's live voice is listening now.
  Future<void> voiceReadyTone();

  /// Whether the screen is on (the launcher may start with it off: a restart
  /// in the background).
  Future<bool> screenInteractive();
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
