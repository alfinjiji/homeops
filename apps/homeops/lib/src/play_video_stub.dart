import 'api_client.dart';
import 'models_media.dart';

/// Browsers cannot stream an authenticated video into a player, so the web app
/// offers to save it instead.
const canPlayVideo = false;

Future<String?> playVideo(
  ApiClient api,
  MediaItem item,
  bool Function(int received) onProgress,
) async => 'Videos cannot be played in the browser.';
