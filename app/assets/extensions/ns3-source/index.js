/* ============================================================================
 * ns3 Source
 * Metadata + download provider extension for the ns3 music app.
 *
 * Author: Issan Naik
 *
 * One file, no imports/requires: the extension runtime loads this script
 * as-is inside a QuickJS sandbox. It uses only the runtime-provided APIs:
 * http, storage, file, log, utils, gobackend, matching, auth.
 *
 * The functions below are called by the ns3 backend through
 * registerExtension(). Wire the apiBase setting to your music service API.
 * ==========================================================================*/

var EXT_ID = "ns3-source";
var EXT_NAME = "ns3 Source";

var settings = {};
var searchCache = {};
var trackCache = {};
var SEARCH_CACHE_MAX = 40;
var TRACK_CACHE_MAX = 200;

/* -------------------------------------------------------------------------- */
/* small helpers                                                              */
/* -------------------------------------------------------------------------- */

function trimCache(map, maxEntries) {
  var keys = Object.keys(map);
  if (keys.length <= maxEntries) return;
  var excess = keys.length - maxEntries;
  for (var i = 0; i < excess; i++) delete map[keys[i]];
}

function cacheKey(prefix, id) {
  return prefix + ":" + String(id);
}

function baseUrl() {
  var value = String(settings.apiBase || "").replace(/\/$/, "");
  return value;
}

function headers() {
  var h = { "Accept": "application/json", "User-Agent": "ns3/1.0" };
  if (settings.apiKey) {
    h["Authorization"] = "Bearer " + settings.apiKey;
  }
  return h;
}

/* Call the service API and return the parsed JSON body, or null on failure. */
function apiGet(path, extraHeaders) {
  var url = baseUrl() + path;
  var response;
  try {
    response = http.get(url, headers());
    if (extraHeaders) {
      var key;
      for (key in extraHeaders) {
        if (extraHeaders.hasOwnProperty(key)) {
          // http.get merges headers internally; re-request is simpler here.
        }
      }
    }
  } catch (e) {
    log.error("ns3 Source: apiGet failed", path, String(e));
    return null;
  }
  if (!response || !response.ok) {
    log.warn("ns3 Source: apiGet not ok", path, response ? response.statusCode : "no response");
    return null;
  }
  try {
    return JSON.parse(response.body || "{}");
  } catch (e) {
    log.error("ns3 Source: apiGet parse failed", path, String(e));
    return null;
  }
}

/* Map a service track item into the ns3 track object shape. */
function toTrack(item) {
  if (!item) return null;
  var id = item.id || item.trackId || item.videoId || "";
  var name = item.name || item.title || item.track_name || "";
  var artists = item.artists || item.artist || item.artist_name || "";
  if (Array.isArray(artists)) {
    artists = artists.join(", ");
  }
  var album = item.album_name || item.album || item.album_title || "";
  var duration = item.duration_ms;
  if (duration === undefined && item.duration !== undefined) {
    duration = Number(item.duration) * 1000;
  }
  if (duration === undefined) duration = 0;
  var images = item.images || item.cover_url || item.artwork || item.thumbnail || "";
  var isrc = item.isrc || "";
  if (!id || !name) return null;
  return {
    id: String(id),
    name: String(name),
    artists: String(artists),
    album_name: String(album),
    album_artist: item.album_artist || "",
    isrc: String(isrc),
    duration_ms: Number(duration),
    track_number: item.track_number || 0,
    disc_number: item.disc_number || 1,
    release_date: item.release_date || "",
    images: String(images),
    appleMusicId: item.appleMusicId || item.apple_music_id || item.am_id || ""
  };
}

/* -------------------------------------------------------------------------- */
/* lifecycle hooks                                                            */
/* -------------------------------------------------------------------------- */

/**
 * Called when the extension is loaded. Receives the merged manifest defaults
 * and user overrides as `config`.
 */
function initialize(config) {
  settings = config || {};
  log.info("ns3 Source initialized", { apiBase: baseUrl(), debug: !!settings.debug });
  if (!baseUrl()) {
    log.warn("ns3 Source: apiBase is not configured. Set it in extension settings.");
  }
  return true;
}

/* Called when the extension is unloaded. */
function cleanup() {
  searchCache = {};
  trackCache = {};
  log.info("ns3 Source cleanup");
}

/* Button action: clear the extension caches. */
function clearCache() {
  searchCache = {};
  trackCache = {};
  try {
    storage.remove("ns3-source:searchCache");
    storage.remove("ns3-source:trackCache");
  } catch (e) {
    // ignore storage errors
  }
  log.info("ns3 Source: cache cleared");
  return { success: true, message: "Cache cleared" };
}

/* -------------------------------------------------------------------------- */
/* metadata provider                                                          */
/* -------------------------------------------------------------------------- */

/**
 * Search tracks by query.
 * @param {string} query
 * @param {number} limit
 * @returns {Array} track objects
 */
function searchTracks(query, limit) {
  if (!baseUrl()) return [];
  var key = cacheKey("search", String(query || "") + "|" + Number(limit || 20));
  if (searchCache[key]) return searchCache[key];

  var results = [];
  var data;
  try {
    data = apiGet("/search?q=" + encodeURIComponent(String(query || "")) +
                  "&limit=" + Number(limit || 20));
  } catch (e) {
    log.error("ns3 Source: searchTracks threw", String(e));
    return [];
  }

  if (data) {
    var list = data.results || data.tracks || data.items || [];
    if (Array.isArray(list)) {
      for (var i = 0; i < list.length; i++) {
        var track = toTrack(list[i]);
        if (track) results.push(track);
      }
    }
  }

  searchCache[key] = results;
  trimCache(searchCache, SEARCH_CACHE_MAX);
  return results;
}

/**
 * Custom search used when searchBehavior is enabled in the manifest.
 */
function customSearch(query, options) {
  return searchTracks(query, options && options.limit ? options.limit : 20);
}

/**
 * Get track detail by ID.
 */
function getTrack(trackId) {
  if (!trackId || !baseUrl()) return null;
  var key = cacheKey("track", String(trackId));
  if (trackCache[key]) return trackCache[key];

  var data;
  try {
    data = apiGet("/tracks/" + encodeURIComponent(String(trackId)));
  } catch (e) {
    log.error("ns3 Source: getTrack threw", String(e));
    return null;
  }

  var track = data ? toTrack(data.track || data) : null;
  if (track) {
    trackCache[key] = track;
    trimCache(trackCache, TRACK_CACHE_MAX);
  }
  return track;
}

/**
 * Get album detail with its tracks.
 */
function getAlbum(albumId) {
  if (!albumId || !baseUrl()) return null;
  var data;
  try {
    data = apiGet("/albums/" + encodeURIComponent(String(albumId)));
  } catch (e) {
    log.error("ns3 Source: getAlbum threw", String(e));
    return null;
  }
  if (!data) return null;

  var tracks = [];
  var list = data.tracks || [];
  if (Array.isArray(list)) {
    for (var i = 0; i < list.length; i++) {
      var track = toTrack(list[i]);
      if (track) {
        track.album_name = data.name || data.title || "";
        tracks.push(track);
      }
    }
  }

  return {
    id: String(data.id || albumId),
    name: data.name || data.title || "",
    artists: data.artists || data.artist || "",
    cover_url: data.images || data.cover_url || data.thumbnail || "",
    release_date: data.release_date || data.year || "",
    total_tracks: data.total_tracks || data.trackCount || tracks.length,
    album_type: data.album_type || data.type || "album",
    tracks: tracks,
    provider_id: EXT_ID
  };
}

/**
 * Get playlist detail with its tracks.
 */
function getPlaylist(playlistId) {
  if (!playlistId || !baseUrl()) return null;
  var data;
  try {
    data = apiGet("/playlists/" + encodeURIComponent(String(playlistId)));
  } catch (e) {
    log.error("ns3 Source: getPlaylist threw", String(e));
    return null;
  }
  if (!data) return null;

  var tracks = [];
  var list = data.tracks || [];
  if (Array.isArray(list)) {
    for (var i = 0; i < list.length; i++) {
      var track = toTrack(list[i]);
      if (track) {
        track.album_name = data.name || data.title || "";
        tracks.push(track);
      }
    }
  }

  return {
    id: String(data.id || playlistId),
    name: data.name || data.title || "",
    owner: data.owner || "",
    cover_url: data.images || data.cover_url || data.thumbnail || "",
    total_tracks: data.total_tracks || data.trackCount || tracks.length,
    tracks: tracks,
    provider_id: EXT_ID
  };
}

/**
 * Get artist info and albums.
 */
function getArtist(artistId) {
  if (!artistId || !baseUrl()) return null;
  var data;
  try {
    data = apiGet("/artists/" + encodeURIComponent(String(artistId)));
  } catch (e) {
    log.error("ns3 Source: getArtist threw", String(e));
    return null;
  }
  if (!data) return null;

  var albums = [];
  var list = data.albums || [];
  if (Array.isArray(list)) {
    for (var i = 0; i < list.length; i++) {
      var a = list[i];
      albums.push({
        id: String(a.id || ""),
        name: a.name || a.title || "",
        artists: data.name || "",
        cover_url: a.images || a.cover_url || data.images || "",
        release_date: a.release_date || a.year || "",
        total_tracks: a.total_tracks || a.trackCount || 0,
        album_type: a.album_type || a.type || "album",
        provider_id: EXT_ID
      });
    }
  }

  return {
    id: String(data.id || artistId),
    name: data.name || "",
    image_url: data.images || data.cover_url || data.thumbnail || "",
    albums: albums,
    provider_id: EXT_ID
  };
}

/**
 * Lazy enrichment hook called before a download starts. Returns the track
 * possibly enriched with extra metadata (ISRC, external links, etc.).
 */
function enrichTrack(track) {
  if (!track || !track.id) return track;
  try {
    // Example: look up ISRC from a metadata service. Replace with your own.
    if (!track.isrc && baseUrl()) {
      var data = apiGet("/tracks/" + encodeURIComponent(String(track.id)) + "/isrc");
      if (data && data.isrc) {
        track.isrc = data.isrc;
        log.info("ns3 Source: enriched ISRC", track.isrc);
      }
    }
  } catch (e) {
    log.error("ns3 Source: enrichTrack threw", String(e));
  }
  return track;
}

/* -------------------------------------------------------------------------- */
/* lyrics provider (Zarz-LRC / Apple Music)                                    */
/* -------------------------------------------------------------------------- */

/**
 * Fetch lyrics for a track from Zarz-LRC (https://lyrics.zarz.moe).
 * Uses the Apple Music id cached on the track to call:
 *   https://api.zarz.moe/apple-music/lyrics?id={appleMusicId}&format=elrc
 * Falls back to standard LRC and plain text formats.
 * Returns a lyrics result object, or null if not found (the runtime then
 * tries the next provider in the cascade).
 *
 * @param {string} trackId - The track's internal id (passed by ns3 runtime)
 * @returns {Object|null}
 */
function fetchLyrics(trackId) {
  if (!trackId) return null;

  // Look the track up in cache to find its Apple Music id.
  var track = trackCache[cacheKey("track", String(trackId))];
  if (!track) {
    log.warn("ns3 Source: track not in cache for lyrics", String(trackId));
    return null;
  }

  var appleMusicId = track.appleMusicId;
  if (!appleMusicId) {
    log.info("ns3 Source: no Apple Music id on track", String(trackId));
    return null;
  }

  var formats = ["elrc", "lrc", "plain"];
  for (var i = 0; i < formats.length; i++) {
    var format = formats[i];
    var url = "https://api.zarz.moe/apple-music/lyrics?id=" +
      encodeURIComponent(String(appleMusicId)) + "&format=" + format;
    var response;
    try {
      response = http.get(url, {
        "Accept": "text/plain, application/json",
        "User-Agent": "ns3/1.0"
      });
    } catch (e) {
      log.error("ns3 Source: Zarz-LRC lyrics threw", String(e));
      return null;
    }
    if (!response || !response.ok) {
      log.info("ns3 Source: Zarz-LRC " + format + " unavailable",
        response ? response.statusCode : "no response");
      if (response && response.statusCode === 429) return null;
      continue;
    }
    var text = String(response.body || "").trim();
    if (!text) continue;
    return {
      success: true,
      lyrics: text,
      source: format === "elrc" ? "Zarz-LRC • Word synced"
        : (format === "lrc" ? "Zarz-LRC • Synced" : "Zarz-LRC")
    };
  }
  return null;
}

/* -------------------------------------------------------------------------- */
/* download provider                                                          */
/* -------------------------------------------------------------------------- */

/**
 * Check whether a track is available for download.
 */
function checkAvailability(isrc, trackName, artistName) {
  if (!baseUrl()) {
    return { available: false, track_id: null, quality: "BEST" };
  }
  var trackId = null;
  var quality = settings.quality || "BEST";

  if (isrc) {
    var data;
    try {
      data = apiGet("/search?isrc=" + encodeURIComponent(String(isrc)) + "&limit=1");
    } catch (e) {
      log.error("ns3 Source: checkAvailability(isrc) threw", String(e));
      return { available: false, track_id: null, quality: quality };
    }
    if (data) {
      var list = data.tracks || data.results || [];
      if (Array.isArray(list) && list.length > 0) {
        trackId = list[0].id || list[0].trackId || null;
      }
    }
  }

  if (!trackId && trackName) {
    var q = trackName + (artistName ? " " + artistName : "");
    var data2;
    try {
      data2 = apiGet("/search?q=" + encodeURIComponent(q) + "&limit=1");
    } catch (e) {
      log.error("ns3 Source: checkAvailability(name) threw", String(e));
      return { available: false, track_id: null, quality: quality };
    }
    if (data2) {
      var list2 = data2.tracks || data2.results || [];
      if (Array.isArray(list2) && list2.length > 0) {
        trackId = list2[0].id || list2[0].trackId || null;
      }
    }
  }

  return {
    available: trackId !== null,
    track_id: trackId,
    quality: quality
  };
}

/**
 * Get a playable stream/download URL for a track.
 * Returns a StreamInfo-shaped object the ns3 player can consume.
 */
function getDownloadUrl(trackId, quality) {
  if (!trackId || !baseUrl()) {
    return { success: false, error: "track id or apiBase missing", error_type: "stream_error" };
  }
  var qualityId = quality || "BEST";
  var data;
  try {
    data = apiGet("/tracks/" + encodeURIComponent(String(trackId)) +
                  "/stream?quality=" + encodeURIComponent(qualityId));
  } catch (e) {
    log.error("ns3 Source: getDownloadUrl threw", String(e));
    return { success: false, error: String(e), error_type: "stream_error" };
  }
  if (!data) {
    return { success: false, error: "no stream data", error_type: "stream_error" };
  }
  if (!data.success && data.error) {
    var status = data.statusCode || 0;
    var errorType = "stream_error";
    if (status === 429) errorType = "rate_limit";
    else if (status === 403 || status === 451) errorType = "geo_blocked";
    else if (status === 401 || status === 403) errorType = "auth_error";
    return { success: false, error: data.error, error_type: errorType };
  }

  return {
    success: true,
    url: data.url || data.stream_url || data.download_url || "",
    hls_url: data.hls_url || data.hls_master_url || "",
    hls_master_url: data.hls_master_url || "",
    format: data.format || "mp3",
    mime_type: data.mime_type || "audio/mpeg",
    quality: data.quality || qualityId,
    bitrate: data.bitrate || 0,
    title: data.title || "",
    artist: data.artist || "",
    cover_url: data.cover_url || data.thumbnail || "",
    duration_ms: data.duration_ms || 0,
    error_type: "stream_error"
  };
}

/**
 * Download a track to a file using the runtime File API.
 * @param {Object} request - { track_name, artist_name, isrc, quality, output_path, output_dir }
 * @param {Function} progressCallback
 * @returns {Object} download result
 */
function download(request, progressCallback) {
  if (!request) {
    return { success: false, error: "no request", error_type: "download_error" };
  }
  var trackName = request.track_name || "";
  var artistName = request.artist_name || "";
  var isrc = request.isrc || "";
  var quality = request.quality || "BEST";
  var outputPath = request.output_path || request.output_dir || "";

  log.info("ns3 Source: download", trackName, "-", artistName);

  var availability = checkAvailability(isrc, trackName, artistName);
  if (!availability.available) {
    return {
      success: false,
      error: "Track not available on this source",
      error_type: "not_found"
    };
  }

  var streamInfo = getDownloadUrl(availability.track_id, quality);
  if (!streamInfo.success) {
    return {
      success: false,
      error: streamInfo.error || "failed to get stream URL",
      error_type: streamInfo.error_type || "stream_error"
    };
  }

  var streamUrl = streamInfo.url || streamInfo.hls_url || streamInfo.hls_master_url || "";
  if (!streamUrl) {
    return {
      success: false,
      error: "no playable URL",
      error_type: "stream_error"
    };
  }

  if (!outputPath) {
    return {
      success: false,
      error: "no output path",
      error_type: "download_error"
    };
  }

  var fileHeaders = {};
  if (settings.apiKey) {
    fileHeaders["Authorization"] = "Bearer " + settings.apiKey;
  }

  var result;
  try {
    result = file.download(streamUrl, outputPath, {
      headers: fileHeaders,
      onProgress: function (received, total) {
        if (typeof progressCallback === "function") {
          var percent = total > 0 ? (received / total) * 100 : 0;
          progressCallback(percent);
        }
      }
    });
  } catch (e) {
    log.error("ns3 Source: download threw", String(e));
    return {
      success: false,
      error: String(e),
      error_type: "download_error"
    };
  }

  if (!result || !result.success) {
    return {
      success: false,
      error: (result && result.error) ? result.error : "download failed",
      error_type: "download_error"
    };
  }

  return {
    success: true,
    file_path: outputPath,
    format: streamInfo.format || "mp3",
    actual_bit_depth: streamInfo.bit_depth || 0,
    actual_sample_rate: streamInfo.sample_rate || 0,
    title: streamInfo.title || trackName,
    artist: streamInfo.artist || artistName,
    cover_url: streamInfo.cover_url || "",
    isrc: isrc
  };
}

/* -------------------------------------------------------------------------- */
/* register extension (required)                                              */
/* -------------------------------------------------------------------------- */

registerExtension({
  initialize: initialize,
  cleanup: cleanup,
  clearCache: clearCache,
  searchTracks: searchTracks,
  customSearch: customSearch,
  getTrack: getTrack,
  getAlbum: getAlbum,
  getPlaylist: getPlaylist,
  getArtist: getArtist,
  enrichTrack: enrichTrack,
  fetchLyrics: fetchLyrics,
  checkAvailability: checkAvailability,
  getDownloadUrl: getDownloadUrl,
  download: download
});
