/// Source identifier used by the bundled Apple Music extension.
const String kAppleMusicSource = 'ns3-apple-music';

/// True when [source] belongs to the Apple Music online-only provider.
///
/// Apple Music tracks must never enter offline download, disk cache, session
/// restore, or persisted metadata/lyrics paths. Preview playback is disabled;
/// only full Widevine DRM streams are allowed.
bool isAppleMusicSource(String? source) =>
    (source ?? '').trim() == kAppleMusicSource;

/// Sources that are strictly online-streaming and must bypass all local
/// download/cache persistence.
bool isOnlineOnlySource(String? source) => isAppleMusicSource(source);
