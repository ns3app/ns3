//! Loads a real extension package and calls it through the Rust runtime.
//!
//! cargo run --example probe -- ../../ns3-stream/ns3-stream.ns3ext /tmp/ns3-probe-data

use std::path::PathBuf;

use ns3_core::ExtensionHost;
use serde_json::json;

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let extension = args
        .get(1)
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("../../ns3-stream/ns3-stream.ns3ext"));
    let data_dir = args
        .get(2)
        .map(PathBuf::from)
        .unwrap_or_else(|| std::env::temp_dir().join("ns3-probe-data"));

    let host = ExtensionHost::load(&extension, &data_dir).expect("load extension");
    println!("extension: {}", host.manifest().display_name);
    println!("initialize: {}", host.initialize_result());

    let query = std::env::var("QUERY").unwrap_or_else(|_| "arijit singh".to_string());
    let search = host
        .call("customSearch", &[json!(query), json!({})])
        .expect("customSearch");
    let items = search.as_array().cloned().unwrap_or_default();
    println!("search results for '{query}': {}", items.len());
    for item in items.iter() {
        println!(
            "  [{}] {} - {}",
            item.get("item_type")
                .and_then(|v| v.as_str())
                .unwrap_or("?"),
            item.get("name").and_then(|v| v.as_str()).unwrap_or("?"),
            item.get("artists").and_then(|v| v.as_str()).unwrap_or("")
        );
    }

    let tracks = host
        .call("searchTracks", &[json!("tum hi ho"), json!(3)])
        .expect("searchTracks");
    println!(
        "tracks: {}",
        serde_json::to_string_pretty(&tracks).unwrap_or_default()
    );

    if let Some(album_id) = items
        .iter()
        .find(|item| item.get("item_type").and_then(|v| v.as_str()) == Some("album"))
        .and_then(|item| item.get("id"))
        .and_then(|v| v.as_str())
    {
        let album = host.call("getAlbum", &[json!(album_id)]).expect("getAlbum");
        println!(
            "album: {} ({} tracks)",
            album.get("name").and_then(|v| v.as_str()).unwrap_or("?"),
            album
                .get("tracks")
                .and_then(|v| v.as_array())
                .map(|tracks| tracks.len())
                .unwrap_or(0)
        );
    }

    let track_id = std::env::var("TRACK_ID").unwrap_or_else(|_| "FOA9iyxsW_A".to_string());
    let track = host
        .call("getTrack", &[json!(&track_id)])
        .expect("getTrack");
    println!("track: {track}");

    let url_result = host
        .call(
            "handleURL",
            &[json!(format!(
                "https://music.youtube.com/watch?v={track_id}"
            ))],
        )
        .expect("handleURL");
    println!(
        "handleURL type: {}",
        url_result
            .get("type")
            .and_then(|v| v.as_str())
            .unwrap_or("?")
    );

    let stream = host
        .call("getDownloadUrl", &[json!(&track_id), json!("BEST")])
        .expect("getDownloadUrl");
    println!("getDownloadUrl: {stream}");
}
