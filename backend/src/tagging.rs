//! Embedded audio tag writing (FLAC / MP3 / M4A and Ogg) via `lofty`.
//!
//! Downloads are tagged host-side through the stateless
//! `ns3_tag_write_audio` FFI call. Writes are staged into a temporary sibling
//! file and swapped in with an atomic rename so a failed write can never leave
//! a partially-tagged download behind.

use std::{
    fs,
    path::{Path, PathBuf},
    sync::atomic::{AtomicU64, Ordering},
};

use base64::{Engine as _, engine::general_purpose::STANDARD as BASE64};
use lofty::{
    config::WriteOptions,
    file::{AudioFile, FileType, TaggedFileExt},
    picture::{MimeType, Picture, PictureType},
    probe::Probe,
    tag::{ItemKey, Tag, TagType},
};
use serde_json::{Value, json};

use crate::error::{Ns3Error, Result};

const MAX_COVER_BYTES: usize = 16 * 1024 * 1024;
const MAX_COVER_BASE64_CHARS: usize = MAX_COVER_BYTES * 2;
const MAX_LYRICS_CHARS: usize = 512 * 1024;

static TEMP_COUNTER: AtomicU64 = AtomicU64::new(0);

/// Metadata fields written into an audio file's primary tag.
#[derive(Debug, Default, Clone)]
pub struct TrackTags {
    pub title: String,
    pub artist: String,
    pub album: String,
    pub album_artist: String,
    pub track_number: u32,
    pub track_total: u32,
    pub disc_number: u32,
    pub disc_total: u32,
    pub release_date: String,
    pub genre: String,
    pub label: String,
    pub composer: String,
    pub copyright: String,
    pub comment: String,
    pub isrc: String,
    pub upc: String,
    pub explicit: bool,
}

impl TrackTags {
    fn from_json(value: &Value) -> Result<Self> {
        let object = value
            .as_object()
            .ok_or_else(|| Ns3Error::new("`track` must be a JSON object"))?;
        let track = Value::Object(object.clone());
        Ok(Self {
            title: first_text(&track, &["name", "title", "track_name", "trackName"]),
            artist: first_text(&track, &["artists", "artist", "track_artist"]),
            album: first_text(&track, &["album_name", "albumName", "album"]),
            album_artist: first_text(&track, &["album_artist", "albumArtist"]),
            track_number: first_u32(
                &track,
                &["track_number", "trackNumber", "track_no", "track"],
            ),
            track_total: first_u32(
                &track,
                &[
                    "total_tracks",
                    "totalTracks",
                    "track_total",
                    "trackTotal",
                    "trackCount",
                ],
            ),
            disc_number: first_u32(&track, &["disc_number", "discNumber", "disc_no"]),
            disc_total: first_u32(
                &track,
                &[
                    "total_discs",
                    "totalDiscs",
                    "disc_total",
                    "discTotal",
                    "discCount",
                ],
            ),
            release_date: first_text(
                &track,
                &["release_date", "releaseDate", "release_year", "year"],
            ),
            genre: first_text(&track, &["genre", "genres"]),
            label: first_text(&track, &["label", "record_label", "publisher"]),
            composer: first_text(&track, &["composer", "composers"]),
            copyright: first_text(&track, &["copyright", "copyright_text"]),
            comment: first_text(&track, &["comment", "comments", "description"]),
            isrc: first_text(&track, &["isrc"]),
            upc: first_text(&track, &["upc", "ean", "barcode"]),
            explicit: first_bool(&track, &["explicit", "is_explicit", "content_rating"]),
        })
    }

    fn is_empty(&self) -> bool {
        self.title.is_empty()
            && self.artist.is_empty()
            && self.album.is_empty()
            && self.album_artist.is_empty()
            && self.track_number == 0
            && self.track_total == 0
            && self.disc_number == 0
            && self.disc_total == 0
            && self.release_date.is_empty()
            && self.genre.is_empty()
            && self.label.is_empty()
            && self.composer.is_empty()
            && self.copyright.is_empty()
            && self.comment.is_empty()
            && self.isrc.is_empty()
            && self.upc.is_empty()
            && !self.explicit
    }
}

/// Cover art supplied as raw bytes plus an optional MIME type.
#[derive(Debug, Clone)]
pub struct CoverInput {
    pub bytes: Vec<u8>,
    pub mime: Option<String>,
}

/// Fully parsed tagging request (from JSON or constructed in tests).
#[derive(Debug, Clone)]
pub struct TagWriteRequest {
    pub path: PathBuf,
    pub track: TrackTags,
    pub cover: Option<CoverInput>,
    pub lyrics: Option<String>,
}

impl TagWriteRequest {
    /// Parse `{path, track, coverPath?, coverBase64?, coverMime?, lyrics?}`.
    pub fn from_json(args: &Value) -> Result<Self> {
        let path = args
            .get("path")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|value| !value.is_empty())
            .ok_or_else(|| Ns3Error::new("missing required string argument `path`"))?;
        let raw_track = args
            .get("track")
            .ok_or_else(|| Ns3Error::new("missing required object argument `track`"))?;
        let track = TrackTags::from_json(raw_track)?;

        let lyrics = args
            .get("lyrics")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|value| !value.is_empty())
            .map(|value| {
                if value.chars().count() > MAX_LYRICS_CHARS {
                    value.chars().take(MAX_LYRICS_CHARS).collect()
                } else {
                    value.to_string()
                }
            });

        let explicit_mime = args
            .get("coverMime")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|value| !value.is_empty())
            .map(str::to_string);

        let cover = if let Some(cover_path) = args
            .get("coverPath")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|value| !value.is_empty())
        {
            let path = Path::new(cover_path);
            let meta = fs::metadata(path)
                .map_err(|error| Ns3Error::new(format!("cover file unavailable: {error}")))?;
            if !meta.is_file() {
                return Err(Ns3Error::new("coverPath is not a file"));
            }
            if meta.len() as usize > MAX_COVER_BYTES {
                return Err(Ns3Error::new("cover image exceeds 16 MiB limit"));
            }
            let bytes = fs::read(path)?;
            Some(CoverInput {
                bytes,
                mime: explicit_mime,
            })
        } else if let Some(raw) = args
            .get("coverBase64")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|value| !value.is_empty())
        {
            if raw.len() > MAX_COVER_BASE64_CHARS {
                return Err(Ns3Error::new("coverBase64 exceeds size limit"));
            }
            let (data, data_mime) = raw
                .strip_prefix("data:")
                .and_then(|rest| rest.split_once(','))
                .map(|(header, payload)| {
                    let mime = if header.len() >= 7
                        && header[header.len() - 7..].eq_ignore_ascii_case(";base64")
                    {
                        &header[..header.len() - 7]
                    } else {
                        header
                    }
                    .trim()
                    .to_string();
                    (payload, Some(mime))
                })
                .unwrap_or((raw, None));
            let cleaned: String = data.chars().filter(|c| !c.is_whitespace()).collect();
            let bytes = BASE64
                .decode(cleaned.as_bytes())
                .map_err(|error| Ns3Error::new(format!("invalid coverBase64: {error}")))?;
            if bytes.len() > MAX_COVER_BYTES {
                return Err(Ns3Error::new("cover image exceeds 16 MiB limit"));
            }
            Some(CoverInput {
                bytes,
                mime: explicit_mime.or(data_mime),
            })
        } else {
            None
        };

        let request = Self {
            path: PathBuf::from(path),
            track,
            cover,
            lyrics,
        };
        if request.track.is_empty() && request.cover.is_none() && request.lyrics.is_none() {
            return Err(Ns3Error::new("no metadata, cover or lyrics to write"));
        }
        Ok(request)
    }
}

fn first_text(value: &Value, keys: &[&str]) -> String {
    for key in keys {
        let Some(raw) = value.get(*key) else {
            continue;
        };
        match raw {
            Value::String(text) => {
                let trimmed = text.trim();
                if !trimmed.is_empty() {
                    return trimmed.to_string();
                }
            }
            Value::Number(number) => return number.to_string(),
            Value::Array(items) => {
                let joined = items
                    .iter()
                    .filter_map(|item| match item {
                        Value::String(text) => Some(text.trim().to_string()),
                        Value::Object(map) => map
                            .get("name")
                            .and_then(Value::as_str)
                            .map(|text| text.trim().to_string()),
                        _ => None,
                    })
                    .filter(|text| !text.is_empty())
                    .collect::<Vec<_>>()
                    .join(", ");
                if !joined.is_empty() {
                    return joined;
                }
            }
            Value::Object(map) => {
                if let Some(name) = map
                    .get("name")
                    .and_then(Value::as_str)
                    .map(str::trim)
                    .filter(|name| !name.is_empty())
                {
                    return name.to_string();
                }
            }
            _ => {}
        }
    }
    String::new()
}

fn first_u32(value: &Value, keys: &[&str]) -> u32 {
    for key in keys {
        let Some(raw) = value.get(*key) else {
            continue;
        };
        match raw {
            Value::Number(number) => {
                if let Some(parsed) = number.as_u64() {
                    return u32::try_from(parsed).unwrap_or(u32::MAX);
                }
                if let Some(parsed) = number.as_f64() {
                    if parsed.is_finite() && parsed > 0.0 {
                        return parsed as u32;
                    }
                }
            }
            Value::String(text) => {
                if let Ok(parsed) = text.trim().parse::<u32>() {
                    return parsed;
                }
            }
            _ => {}
        }
    }
    0
}

fn first_bool(value: &Value, keys: &[&str]) -> bool {
    for key in keys {
        let Some(raw) = value.get(*key) else {
            continue;
        };
        match raw {
            Value::Bool(flag) => return *flag,
            Value::Number(number) => return number.as_i64().unwrap_or(0) != 0,
            Value::String(text) => {
                let normalized = text.trim().to_ascii_lowercase();
                if matches!(normalized.as_str(), "true" | "1" | "explicit") {
                    return true;
                }
                if matches!(normalized.as_str(), "false" | "0" | "clean") {
                    return false;
                }
            }
            _ => {}
        }
    }
    false
}

fn supports_tagging(file_type: FileType) -> bool {
    matches!(
        file_type,
        FileType::Flac | FileType::Mpeg | FileType::Mp4 | FileType::Opus | FileType::Vorbis
    )
}

fn format_name(file_type: FileType) -> &'static str {
    match file_type {
        FileType::Flac => "flac",
        FileType::Mpeg => "mp3",
        FileType::Mp4 => "m4a",
        FileType::Opus => "opus",
        FileType::Vorbis => "ogg",
        FileType::Aac => "aac",
        FileType::Aiff => "aiff",
        FileType::Wav => "wav",
        FileType::Ape => "ape",
        FileType::Mpc => "mpc",
        FileType::WavPack => "wv",
        FileType::Speex => "spx",
        FileType::Dff => "dff",
        FileType::Dsf => "dsf",
        FileType::Custom(name) => name,
        _ => "unknown",
    }
}

fn tag_type_name(tag_type: TagType) -> &'static str {
    match tag_type {
        TagType::Id3v2 => "id3v2",
        TagType::VorbisComments => "vorbis_comments",
        TagType::Mp4Ilst => "mp4_ilst",
        TagType::Id3v1 => "id3v1",
        TagType::Ape => "ape",
        TagType::RiffInfo => "riff_info",
        TagType::AiffText => "aiff_text",
        TagType::DffText => "dff_text",
        TagType::Lyrics3 => "lyrics3",
        TagType::Lyrics3v2 => "lyrics3v2",
        _ => "other",
    }
}

fn sniff_mime(bytes: &[u8]) -> Option<MimeType> {
    if bytes.starts_with(&[0x89, b'P', b'N', b'G', 0x0D, 0x0A, 0x1A, 0x0A]) {
        return Some(MimeType::Png);
    }
    if bytes.starts_with(&[0xFF, 0xD8, 0xFF]) {
        return Some(MimeType::Jpeg);
    }
    if bytes.starts_with(b"GIF87a") || bytes.starts_with(b"GIF89a") {
        return Some(MimeType::Gif);
    }
    if bytes.starts_with(b"BM") {
        return Some(MimeType::Bmp);
    }
    if bytes.starts_with(&[b'I', b'I', 0x2A, 0x00]) || bytes.starts_with(&[b'M', b'M', 0x00, 0x2A])
    {
        return Some(MimeType::Tiff);
    }
    if bytes.len() >= 12 && &bytes[0..4] == b"RIFF" && &bytes[8..12] == b"WEBP" {
        return Some(MimeType::from_str("image/webp"));
    }
    None
}

fn build_picture(cover: &CoverInput) -> std::result::Result<Picture, String> {
    if cover.bytes.is_empty() {
        return Err("cover image is empty".to_string());
    }
    if cover.bytes.len() > MAX_COVER_BYTES {
        return Err("cover image exceeds 16 MiB limit".to_string());
    }
    let mime = sniff_mime(&cover.bytes).or_else(|| {
        cover
            .mime
            .as_deref()
            .map(str::trim)
            .filter(|value| value.to_ascii_lowercase().starts_with("image/"))
            .map(MimeType::from_str)
    });
    let Some(mime) = mime else {
        return Err("unsupported cover image format".to_string());
    };
    Ok(Picture::unchecked(cover.bytes.clone())
        .pic_type(PictureType::CoverFront)
        .mime_type(mime)
        .description("Cover")
        .build())
}

fn insert_text(tag: &mut Tag, fields: &mut Vec<String>, key: ItemKey, name: &str, value: &str) {
    let trimmed = value.trim();
    if trimmed.is_empty() {
        return;
    }
    if tag.insert_text(key, trimmed.to_string()) {
        fields.push(name.to_string());
    }
}

fn write_lyrics(tag: &mut Tag, fields: &mut Vec<String>, lyrics: &str) -> bool {
    let text = lyrics.trim();
    if text.is_empty() {
        return false;
    }
    let key = match tag.tag_type() {
        TagType::Id3v2 => ItemKey::UnsyncLyrics,
        _ => ItemKey::Lyrics,
    };
    if tag.insert_text(key, text.to_string()) {
        fields.push("lyrics".to_string());
        return true;
    }
    // Some tag types only expose the other lyrics mapping.
    let fallback = match key {
        ItemKey::Lyrics => ItemKey::UnsyncLyrics,
        _ => ItemKey::Lyrics,
    };
    if tag.insert_text(fallback, text.to_string()) {
        fields.push("lyrics".to_string());
        return true;
    }
    false
}

fn apply_track_tags(tag: &mut Tag, track: &TrackTags, fields: &mut Vec<String>) {
    insert_text(tag, fields, ItemKey::TrackTitle, "title", &track.title);
    insert_text(tag, fields, ItemKey::TrackArtist, "artist", &track.artist);
    insert_text(tag, fields, ItemKey::AlbumTitle, "album", &track.album);
    insert_text(
        tag,
        fields,
        ItemKey::AlbumArtist,
        "album_artist",
        &track.album_artist,
    );
    if track.track_number > 0 {
        insert_text(
            tag,
            fields,
            ItemKey::TrackNumber,
            "track_number",
            &track.track_number.to_string(),
        );
    }
    if track.track_total > 0 {
        insert_text(
            tag,
            fields,
            ItemKey::TrackTotal,
            "track_total",
            &track.track_total.to_string(),
        );
    }
    if track.disc_number > 0 {
        insert_text(
            tag,
            fields,
            ItemKey::DiscNumber,
            "disc_number",
            &track.disc_number.to_string(),
        );
    }
    if track.disc_total > 0 {
        insert_text(
            tag,
            fields,
            ItemKey::DiscTotal,
            "disc_total",
            &track.disc_total.to_string(),
        );
    }
    insert_text(
        tag,
        fields,
        ItemKey::RecordingDate,
        "release_date",
        &track.release_date,
    );
    insert_text(tag, fields, ItemKey::Genre, "genre", &track.genre);
    insert_text(tag, fields, ItemKey::Label, "label", &track.label);
    insert_text(tag, fields, ItemKey::Composer, "composer", &track.composer);
    insert_text(
        tag,
        fields,
        ItemKey::CopyrightMessage,
        "copyright",
        &track.copyright,
    );
    insert_text(tag, fields, ItemKey::Comment, "comment", &track.comment);
    insert_text(tag, fields, ItemKey::Isrc, "isrc", &track.isrc);
    insert_text(tag, fields, ItemKey::Barcode, "upc", &track.upc);
    if track.explicit {
        insert_text(tag, fields, ItemKey::ParentalAdvisory, "explicit", "1");
    }
}

fn is_cover_like(picture: &Picture) -> bool {
    picture.pic_type() == PictureType::CoverFront
        || picture.pic_type() == PictureType::Other
        || picture.pic_type() == PictureType::Media
}

fn read_tagged(path: &Path) -> Result<lofty::file::TaggedFile> {
    Probe::open(path)
        .map_err(|error| Ns3Error::new(format!("cannot open audio file: {error}")))?
        .guess_file_type()
        .map_err(|error| Ns3Error::new(format!("cannot detect audio format: {error}")))?
        .read()
        .map_err(|error| Ns3Error::new(format!("cannot parse audio file: {error}")))
}

fn temp_path_for(path: &Path) -> Result<PathBuf> {
    let parent = match path.parent() {
        Some(parent) if !parent.as_os_str().is_empty() => parent,
        _ => Path::new("."),
    };
    let name = path
        .file_name()
        .and_then(|value| value.to_str())
        .filter(|value| !value.is_empty())
        .ok_or_else(|| Ns3Error::new("audio path has no file name"))?;
    let counter = TEMP_COUNTER.fetch_add(1, Ordering::Relaxed);
    Ok(parent.join(format!(
        ".{name}.ns3tag-{}-{counter}.tmp",
        std::process::id()
    )))
}

fn tag_string(tag: &Tag, key: ItemKey) -> String {
    tag.get_strings(key)
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .collect::<Vec<_>>()
        .join(", ")
}

fn tag_first_string(tag: &Tag, keys: &[ItemKey]) -> String {
    for key in keys {
        let text = tag_string(tag, *key);
        if !text.is_empty() {
            return text;
        }
    }
    String::new()
}

fn parse_leading_u32(value: &str) -> u32 {
    let digits: String = value
        .trim()
        .chars()
        .take_while(|character| character.is_ascii_digit())
        .collect();
    digits.parse::<u32>().unwrap_or(0)
}

fn tag_number(tag: &Tag, keys: &[ItemKey]) -> u32 {
    for key in keys {
        let value = tag.get_string(*key).unwrap_or("");
        let parsed = parse_leading_u32(value);
        if parsed > 0 {
            return parsed;
        }
    }
    0
}

fn tag_explicit(tag: &Tag) -> bool {
    let Some(value) = tag.get_string(ItemKey::ParentalAdvisory) else {
        return false;
    };
    let normalized = value.trim().to_ascii_lowercase();
    !matches!(
        normalized.as_str(),
        "" | "0" | "2" | "false" | "clean" | "none" | "no"
    )
}

fn pick_cover_picture(tag: &Tag) -> Option<&Picture> {
    tag.pictures()
        .iter()
        .find(|picture| is_cover_like(picture))
        .or_else(|| tag.pictures().first())
}

/// Read embedded metadata, cover and lyrics from an audio file.
pub fn read_tags(path: &Path) -> Result<Value> {
    let metadata = fs::metadata(path)
        .map_err(|error| Ns3Error::new(format!("audio file unavailable: {error}")))?;
    if !metadata.is_file() {
        return Err(Ns3Error::new("audio path is not a file"));
    }
    if metadata.len() == 0 {
        return Err(Ns3Error::new("audio file is empty"));
    }

    let tagged = read_tagged(path)?;
    let file_type = tagged.file_type();
    let properties = tagged.properties();
    let Some(tag) = tagged.primary_tag().or_else(|| tagged.first_tag()) else {
        return Ok(json!({
            "path": path.to_string_lossy(),
            "format": format_name(file_type),
            "tagType": "",
            "durationMs": properties.duration().as_millis() as u64,
            "title": "",
            "artist": "",
            "album": "",
            "albumArtist": "",
            "trackNumber": 0,
            "trackTotal": 0,
            "discNumber": 0,
            "discTotal": 0,
            "releaseDate": "",
            "genre": "",
            "label": "",
            "composer": "",
            "copyright": "",
            "comment": "",
            "isrc": "",
            "upc": "",
            "explicit": false,
            "lyrics": "",
            "hasCover": false,
            "hasLyrics": false,
            "coverMime": "",
            "coverBase64": "",
            "pictures": 0,
        }));
    };

    let lyrics = tag_first_string(tag, &[ItemKey::UnsyncLyrics, ItemKey::Lyrics]);
    let cover = pick_cover_picture(tag);
    let cover_mime = cover
        .map(|picture| picture.mime_type().map(|mime| mime.as_str().to_string()))
        .unwrap_or(None)
        .unwrap_or_default();
    let cover_base64 = cover
        .filter(|picture| !picture.data().is_empty() && picture.data().len() <= MAX_COVER_BYTES)
        .map(|picture| BASE64.encode(picture.data()))
        .unwrap_or_default();

    Ok(json!({
        "path": path.to_string_lossy(),
        "format": format_name(file_type),
        "tagType": tag_type_name(tag.tag_type()),
        "durationMs": properties.duration().as_millis() as u64,
        "bitrateKbps": properties.overall_bitrate().unwrap_or(0),
        "sampleRate": properties.sample_rate().unwrap_or(0),
        "bitDepth": properties.bit_depth().unwrap_or(0),
        "channels": properties.channels().unwrap_or(0),
        "title": tag_string(tag, ItemKey::TrackTitle),
        "artist": tag_string(tag, ItemKey::TrackArtist),
        "album": tag_string(tag, ItemKey::AlbumTitle),
        "albumArtist": tag_first_string(tag, &[ItemKey::AlbumArtist]),
        "trackNumber": tag_number(tag, &[ItemKey::TrackNumber]),
        "trackTotal": tag_number(tag, &[ItemKey::TrackTotal]),
        "discNumber": tag_number(tag, &[ItemKey::DiscNumber]),
        "discTotal": tag_number(tag, &[ItemKey::DiscTotal]),
        "releaseDate": tag_first_string(
            tag,
            &[ItemKey::RecordingDate, ItemKey::Year, ItemKey::ReleaseDate],
        ),
        "genre": tag_string(tag, ItemKey::Genre),
        "label": tag_first_string(tag, &[ItemKey::Label, ItemKey::Publisher]),
        "composer": tag_string(tag, ItemKey::Composer),
        "copyright": tag_string(tag, ItemKey::CopyrightMessage),
        "comment": tag_string(tag, ItemKey::Comment),
        "isrc": tag_first_string(tag, &[ItemKey::Isrc]),
        "upc": tag_first_string(tag, &[ItemKey::Barcode]),
        "explicit": tag_explicit(tag),
        "lyrics": lyrics,
        "hasLyrics": !lyrics.is_empty(),
        "hasCover": cover.is_some(),
        "coverMime": cover_mime,
        "coverBase64": cover_base64,
        "pictures": tag.pictures().len(),
    }))
}

/// Write tags/cover/lyrics into the audio file at `path`, swapping atomically.
pub fn write_tags(request: &TagWriteRequest) -> Result<Value> {
    let path = request.path.as_path();
    let metadata = fs::symlink_metadata(path)
        .map_err(|error| Ns3Error::new(format!("audio file unavailable: {error}")))?;
    if metadata.file_type().is_symlink() {
        return Err(Ns3Error::new("refusing to write tags through a symlink"));
    }
    if !metadata.is_file() {
        return Err(Ns3Error::new("audio path is not a file"));
    }
    if metadata.len() == 0 {
        return Err(Ns3Error::new("audio file is empty"));
    }

    let tmp = temp_path_for(path)?;
    let result = write_tags_staged(request, path, &tmp);
    if result.is_err() {
        let _ = fs::remove_file(&tmp);
    }
    result
}

fn write_tags_staged(request: &TagWriteRequest, path: &Path, tmp: &Path) -> Result<Value> {
    fs::copy(path, tmp)?;

    let mut tagged = read_tagged(tmp)?;
    let file_type = tagged.file_type();
    let format = format_name(file_type).to_string();
    if !supports_tagging(file_type) {
        return Err(Ns3Error::new(format!(
            "unsupported audio format for tagging: {format}"
        )));
    }

    let tag_type = tagged.primary_tag_type();
    if tagged.primary_tag().is_none() {
        tagged.insert_tag(Tag::new(tag_type));
    }

    let mut warnings = Vec::new();
    let cover_picture = match &request.cover {
        Some(cover) => match build_picture(cover) {
            Ok(picture) => Some(picture),
            Err(message) => {
                warnings.push(message);
                None
            }
        },
        None => None,
    };

    let mut fields = Vec::new();
    let mut has_cover = false;
    let mut has_lyrics = false;
    {
        let tag = tagged
            .primary_tag_mut()
            .ok_or_else(|| Ns3Error::new("audio format has no writable tag"))?;
        apply_track_tags(tag, &request.track, &mut fields);
        if let Some(lyrics) = &request.lyrics {
            if !write_lyrics(tag, &mut fields, lyrics) {
                warnings.push("lyrics key unsupported by this tag format".to_string());
            } else {
                has_lyrics = true;
            }
        }
        if let Some(picture) = cover_picture {
            tag.remove_picture_type(PictureType::CoverFront);
            tag.push_picture(picture);
            fields.push("cover".to_string());
            has_cover = true;
        }
    }

    if fields.is_empty() {
        return Err(Ns3Error::new("no supported tag fields were written"));
    }

    tagged
        .save_to_path(tmp, WriteOptions::default())
        .map_err(|error| Ns3Error::new(format!("failed to write tags: {error}")))?;

    // Verify the staged file is readable before swapping it into place.
    let verified = read_tagged(tmp)?;
    let verify_tag = verified
        .primary_tag()
        .ok_or_else(|| Ns3Error::new("tags missing after write"))?;
    if !request.track.title.is_empty()
        && verify_tag.get_string(ItemKey::TrackTitle) != Some(request.track.title.as_str())
    {
        return Err(Ns3Error::new("title verification failed after write"));
    }
    // MP4 `covr` atoms do not preserve picture type and read back as Other.
    if has_cover
        && !verify_tag.pictures().iter().any(|p| {
            p.pic_type() == PictureType::CoverFront
                || (tag_type == TagType::Mp4Ilst && is_cover_like(p))
        })
    {
        return Err(Ns3Error::new("cover verification failed after write"));
    }

    fs::rename(tmp, path)
        .map_err(|error| Ns3Error::new(format!("failed to finalize tagged audio file: {error}")))?;

    let bytes = fs::metadata(path).map(|meta| meta.len()).unwrap_or(0);
    Ok(json!({
        "path": path.to_string_lossy(),
        "format": format,
        "tagType": tag_type_name(tag_type),
        "fields": fields,
        "hasCover": has_cover,
        "hasLyrics": has_lyrics,
        "bytes": bytes,
        "warnings": warnings,
    }))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::AtomicU32;

    static TEST_COUNTER: AtomicU32 = AtomicU32::new(0);

    fn temp_dir(name: &str) -> PathBuf {
        let unique = TEST_COUNTER.fetch_add(1, Ordering::Relaxed);
        let dir = std::env::temp_dir().join(format!(
            "ns3-tagging-{name}-{}-{unique}",
            std::process::id()
        ));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn fixture(name: &str) -> PathBuf {
        Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("tests/assets")
            .join(name)
    }

    fn sample_track() -> TrackTags {
        TrackTags {
            title: "Test Song".to_string(),
            artist: "Test Artist".to_string(),
            album: "Test Album".to_string(),
            album_artist: "Album Artist".to_string(),
            track_number: 3,
            track_total: 12,
            disc_number: 1,
            disc_total: 2,
            release_date: "2024-05-10".to_string(),
            genre: "Pop".to_string(),
            label: "Test Label".to_string(),
            composer: "Composer".to_string(),
            copyright: "© 2024 Test".to_string(),
            comment: "hello".to_string(),
            isrc: "USRC17607839".to_string(),
            upc: "012345678905".to_string(),
            explicit: true,
        }
    }

    fn png_bytes() -> Vec<u8> {
        // 1x1 transparent PNG.
        BASE64
            .decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")
            .unwrap()
    }

    fn run_format(fixture_name: &str, expected_format: &str) {
        let dir = temp_dir(expected_format);
        let path = dir.join(expected_format);
        fs::copy(fixture(fixture_name), &path).unwrap();

        let request = TagWriteRequest {
            path: path.clone(),
            track: sample_track(),
            cover: Some(CoverInput {
                bytes: png_bytes(),
                mime: Some("image/png".to_string()),
            }),
            lyrics: Some("[00:01.00] Hello world\n[00:02.50] Second line".to_string()),
        };
        let result = write_tags(&request).expect("tag write should succeed");
        assert_eq!(result["format"], expected_format);
        assert_eq!(result["hasCover"], true);
        assert_eq!(result["hasLyrics"], true);
        assert!(result["fields"].as_array().unwrap().len() >= 10);

        let tagged = read_tagged(&path).unwrap();
        let tag = tagged.primary_tag().expect("primary tag");
        assert_eq!(tag.get_string(ItemKey::TrackTitle), Some("Test Song"));
        assert_eq!(tag.get_string(ItemKey::TrackArtist), Some("Test Artist"));
        assert_eq!(tag.get_string(ItemKey::AlbumTitle), Some("Test Album"));
        assert_eq!(tag.get_string(ItemKey::AlbumArtist), Some("Album Artist"));
        assert_eq!(tag.get_string(ItemKey::TrackNumber), Some("3"));
        assert_eq!(tag.get_string(ItemKey::TrackTotal), Some("12"));
        assert_eq!(tag.get_string(ItemKey::DiscNumber), Some("1"));
        assert_eq!(tag.get_string(ItemKey::DiscTotal), Some("2"));
        assert_eq!(tag.get_string(ItemKey::Genre), Some("Pop"));
        assert!(
            tag.get_string(ItemKey::Label).is_some()
                || tag.get_string(ItemKey::Publisher).is_some()
        );
        assert_eq!(tag.get_string(ItemKey::Composer), Some("Composer"));
        assert_eq!(tag.get_string(ItemKey::Isrc), Some("USRC17607839"));
        assert_eq!(
            tag.get_string(ItemKey::CopyrightMessage),
            Some("© 2024 Test")
        );
        assert_eq!(tag.get_string(ItemKey::Comment), Some("hello"));
        if tag.tag_type() != TagType::VorbisComments {
            assert_eq!(tag.get_string(ItemKey::ParentalAdvisory), Some("1"));
        }
        assert!(tag.get_string(ItemKey::RecordingDate).is_some());
        let cover = tag
            .pictures()
            .iter()
            .find(|picture| {
                picture.pic_type() == PictureType::CoverFront
                    || picture.pic_type() == PictureType::Other
            })
            .expect("front cover");
        assert_eq!(cover.data(), png_bytes().as_slice());
        let lyrics_key = match tag.tag_type() {
            TagType::Id3v2 => ItemKey::UnsyncLyrics,
            _ => ItemKey::Lyrics,
        };
        assert!(
            tag.get_string(lyrics_key)
                .unwrap_or("")
                .contains("Hello world")
        );

        // Original temp files are cleaned up.
        let leftovers: Vec<_> = fs::read_dir(&dir)
            .unwrap()
            .filter_map(|entry| entry.ok())
            .map(|entry| entry.file_name().to_string_lossy().to_string())
            .filter(|name| name.contains(".ns3tag-"))
            .collect();
        assert!(leftovers.is_empty(), "leftover temp files: {leftovers:?}");
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn tags_flac_with_cover_and_lyrics() {
        run_format("full_test.flac", "flac");
    }

    #[test]
    fn tags_mp3_with_cover_and_lyrics() {
        run_format("full_test.mp3", "mp3");
    }

    #[test]
    fn tags_m4a_with_cover_and_lyrics() {
        run_format("m4a_codec_aac.m4a", "m4a");
    }

    #[test]
    fn unsupported_or_invalid_file_leaves_original_untouched() {
        let dir = temp_dir("invalid");
        let path = dir.join("audio.webm");
        let original = b"not really an audio file".to_vec();
        fs::write(&path, &original).unwrap();
        let request = TagWriteRequest {
            path: path.clone(),
            track: sample_track(),
            cover: None,
            lyrics: None,
        };
        let error = write_tags(&request).expect_err("webm must be rejected");
        let message = error.to_string();
        assert!(
            message.contains("cannot detect")
                || message.contains("cannot parse")
                || message.contains("unsupported")
                || message.contains("format"),
            "unexpected error: {message}"
        );
        assert_eq!(fs::read(&path).unwrap(), original);
        let leftovers = fs::read_dir(&dir)
            .unwrap()
            .filter_map(|entry| entry.ok())
            .count();
        assert_eq!(leftovers, 1, "temp file was not cleaned up");
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn reads_written_tags_cover_and_lyrics_back() {
        let dir = temp_dir("read-back");
        let path = dir.join("read.flac");
        fs::copy(fixture("full_test.flac"), &path).unwrap();
        let request = TagWriteRequest {
            path: path.clone(),
            track: sample_track(),
            cover: Some(CoverInput {
                bytes: png_bytes(),
                mime: Some("image/png".to_string()),
            }),
            lyrics: Some("[00:01.00] Hello world".to_string()),
        };
        write_tags(&request).expect("write");

        let read = read_tags(&path).expect("read tags");
        assert_eq!(read["format"], "flac");
        assert_eq!(read["title"], "Test Song");
        assert_eq!(read["artist"], "Test Artist");
        assert_eq!(read["album"], "Test Album");
        assert_eq!(read["albumArtist"], "Album Artist");
        assert_eq!(read["trackNumber"], 3);
        assert_eq!(read["trackTotal"], 12);
        assert_eq!(read["discNumber"], 1);
        assert_eq!(read["discTotal"], 2);
        assert_eq!(read["genre"], "Pop");
        assert_eq!(read["isrc"], "USRC17607839");
        assert_eq!(read["upc"], "012345678905");
        // VorbisComments has no parental-advisory field; it is only stored in
        // formats that support it (ID3v2/MP4).
        assert_eq!(read["explicit"], false);
        assert_eq!(read["hasCover"], true);
        assert_eq!(read["hasLyrics"], true);
        assert_eq!(read["coverMime"], "image/png");
        assert_eq!(
            BASE64
                .decode(read["coverBase64"].as_str().unwrap())
                .unwrap(),
            png_bytes()
        );
        assert!(read["lyrics"].as_str().unwrap().contains("Hello world"));
        assert!(read["durationMs"].as_u64().unwrap() > 0);

        let missing = read_tags(&dir.join("absent.flac")).expect_err("missing file");
        assert!(missing.to_string().contains("unavailable"));
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn parses_camel_case_request_and_base64_cover() {
        let dir = temp_dir("json");
        let path = dir.join("song.flac");
        fs::copy(fixture("full_test.flac"), &path).unwrap();
        let request = TagRequestBuilder::build(path.clone(), png_bytes());
        let parsed = TagWriteRequest::from_json(&request).expect("parse request");
        assert_eq!(parsed.track.title, "JSON Song");
        assert_eq!(parsed.track.artist, "JSON Artist");
        assert_eq!(parsed.track.track_number, 2);
        assert_eq!(parsed.track.track_total, 9);
        assert_eq!(parsed.track.explicit, true);
        assert!(parsed.cover.is_some());
        assert_eq!(parsed.lyrics.as_deref(), Some("[00:01.00] line"));
        let result = write_tags(&parsed).expect("write");
        assert_eq!(result["format"], "flac");
        let tagged = read_tagged(&path).unwrap();
        let tag = tagged.primary_tag().unwrap();
        assert_eq!(tag.get_string(ItemKey::TrackTitle), Some("JSON Song"));
        let _ = fs::remove_dir_all(&dir);
    }

    struct TagRequestBuilder;

    impl TagRequestBuilder {
        fn build(path: PathBuf, cover: Vec<u8>) -> Value {
            json!({
                "path": path.to_string_lossy(),
                "track": {
                    "name": "JSON Song",
                    "artists": "JSON Artist",
                    "albumName": "JSON Album",
                    "trackNumber": 2,
                    "totalTracks": 9,
                    "explicit": true,
                },
                "coverBase64": BASE64.encode(cover),
                "coverMime": "image/png",
                "lyrics": "[00:01.00] line",
            })
        }
    }
}
