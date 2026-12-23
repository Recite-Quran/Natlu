/// Maglis: recite together over free peer-to-peer WebRTC.
///
/// The app imports this file and nothing below it. In return Maglis knows
/// nothing about the Mushaf, the recitation engines or any screen: it takes
/// words and cursors, and gives back [HighlightPacket]s through the callbacks
/// of [MaglisController].
///
/// ```
/// app ─ MaglisController   who recites, what is cleared, who follows
///         └ MaglisNetworkEngine   who is in the room, relaying, heartbeat
///             ├ MaglisLink        one direct WebRTC connection per person
///             ├ MaglisAudio       the microphone and everyone's voice
///             └ MaglisSignaling   introductions: Nostr relays, Cloudflare in reserve
/// ```
library;

export 'maglis_controller.dart' show MaglisController;
export 'maglis_lifecycle.dart' show MaglisLifecycle;
export 'maglis_packet.dart' show MaglisCursor, QuranWordId;
export 'network/maglis_platform.dart' show MaglisPlatform;
export 'network/maglis_relay_fleet.dart' show MaglisJoinResult;
export 'network/maglis_signal.dart'
    show formatMaglisCode, normalizeArabicDigits;
