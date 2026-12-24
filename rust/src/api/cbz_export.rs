use anyhow::{Context, Result};
use once_cell::sync::Lazy;
use std::collections::HashMap;
use std::fs::File;
use std::io::{Read, Write};
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;
use std::time::SystemTime;
use zip::write::SimpleFileOptions;
use crate::api::download_engine::compress_page;
use crate::api::storage::get_downloaded_chapters;
use crate::frb_generated::StreamSink;

const MAX_OPEN_ARCHIVES: usize = 3;
const COMIC_INFO_NAME: &str = "ComicInfo.xml";
const IMAGE_EXTENSIONS: [&str; 6] = [".jpg", ".jpeg", ".png", ".webp", ".avif", ".gif"];

static RECOMPRESS_CANCELLED: AtomicBool = AtomicBool::new(false);
// Concurrent recompress runs share the cancellation flag, so only one run may
// own it at a time.
static RECOMPRESS_RUN: Lazy<tokio::sync::Mutex<()>> = Lazy::new(|| tokio::sync::Mutex::new(()));

struct RecompressCancelReset;

impl Drop for RecompressCancelReset {
    fn drop(&mut self) {
        RECOMPRESS_CANCELLED.store(false, Ordering::SeqCst);
    }
}

struct CachedArchive {
    archive: zip::ZipArchive<File>,
    names: Vec<String>,
    file_len: u64,
    modified: Option<SystemTime>,
    last_used: u64,
}

struct ArchiveCache {
    entries: HashMap<String, CachedArchive>,
    tick: u64,
}

static ARCHIVE_CACHE: Lazy<Mutex<ArchiveCache>> = Lazy::new(|| {
    Mutex::new(ArchiveCache {
        entries: HashMap::new(),
        tick: 0,
    })
});

pub async fn export_chapter_as_cbz(
    manga_slug: String,
    volume: String,
    number: String,
    app_dir: String,
    output_path: String,
) -> Result<String> {
    let manga_dir = format!("{}/manga/{}", app_dir, manga_slug);
    let source_cbz = format!("{}/v{}_c{}.cbz", manga_dir, volume, number);
    let legacy_dir = format!("{}/v{}_c{}", manga_dir, volume, number);

    if Path::new(&source_cbz).exists() {
        if paths_refer_to_same_file(&source_cbz, &output_path) {
            anyhow::bail!("Output path points at the downloaded archive: {}", output_path);
        }
        export_from_archive(&source_cbz, &manga_slug, &volume, &number, &output_path)?;
        return Ok(output_path);
    }

    if Path::new(&legacy_dir).exists() {
        export_from_directory(&legacy_dir, &manga_slug, &volume, &number, &output_path)?;
        return Ok(output_path);
    }

    anyhow::bail!(
        "Chapter is not downloaded: neither {} nor {} exists",
        source_cbz,
        legacy_dir
    );
}

pub async fn export_manga_as_cbz(
    manga_slug: String,
    manga_id: i64,
    app_dir: String,
    output_dir: String,
) -> Result<Vec<String>> {
    let chapters = get_downloaded_chapters(manga_id).await?;
    let mut exported_files = Vec::new();

    tokio::fs::create_dir_all(&output_dir).await.context("Failed to create output directory")?;

    for chapter in chapters {
        let output_path = format!("{}/{} - v{} c{}.cbz", output_dir, manga_slug, chapter.volume, chapter.number);
        match export_chapter_as_cbz(
            manga_slug.clone(),
            chapter.volume.clone(),
            chapter.number.clone(),
            app_dir.clone(),
            output_path.clone(),
        ).await {
            Ok(path) => exported_files.push(path),
            Err(e) => {
                eprintln!("Failed to export v{} c{}: {}", chapter.volume, chapter.number, e);
            }
        }
    }

    Ok(exported_files)
}

/// Pixel size of a page image. Zeroes mean the header was not recognised, and
/// the reader then falls back to a portrait estimate for that page.
pub struct CbzPageSize {
    pub width: i64,
    pub height: i64,
}

pub fn get_cbz_page_count(cbz_path: String) -> Result<i64> {
    with_open_archive(&cbz_path, |_archive, names| Ok(names.len() as i64))
}

/// Reads only the image headers, which is what the reader needs to reserve the
/// exact height of every page before any of them is decoded. Full pages can be
/// multi-megabyte webtoon strips, so decoding them just to learn the aspect ratio
/// would stall the first frame of a chapter.
pub fn get_cbz_page_sizes(cbz_path: String) -> Result<Vec<CbzPageSize>> {
    with_open_archive(&cbz_path, |archive, names| {
        let mut sizes = Vec::with_capacity(names.len());
        for name in names {
            let mut entry = archive
                .by_name(name)
                .with_context(|| format!("Failed to find page {} in CBZ", name))?;
            let mut header = Vec::with_capacity(8192);
            let mut chunk = [0u8; 8192];
            let mut found = None;
            while header.len() < 256 * 1024 {
                let read = entry.read(&mut chunk)?;
                if read == 0 {
                    break;
                }
                header.extend_from_slice(&chunk[..read]);
                if let Some(size) = image_dimensions(&header) {
                    found = Some(size);
                    break;
                }
            }
            let (width, height) = found.unwrap_or((0, 0));
            sizes.push(CbzPageSize {
                width: width as i64,
                height: height as i64,
            });
        }
        Ok(sizes)
    })
}

/// Title and author extracted from `ComicInfo.xml`. Missing fields stay empty so
/// callers can fall back to the file name.
pub struct CbzComicInfo {
    pub title: String,
    pub author: String,
}

pub fn get_cbz_comic_info(cbz_path: String) -> Result<CbzComicInfo> {
    with_open_archive(&cbz_path, |archive, _names| {
        let mut target: Option<String> = None;
        for index in 0..archive.len() {
            let name = match archive.by_index_raw(index) {
                Ok(entry) => entry.name().to_string(),
                Err(_) => continue,
            };
            let base = name.rsplit('/').next().unwrap_or(name.as_str());
            if !base.eq_ignore_ascii_case(COMIC_INFO_NAME) {
                continue;
            }
            // Prefer the file at the archive root; a nested one is only a fallback.
            if name.eq_ignore_ascii_case(COMIC_INFO_NAME) {
                target = Some(name);
                break;
            }
            if target.is_none() {
                target = Some(name);
            }
        }

        let Some(name) = target else {
            return Ok(CbzComicInfo {
                title: String::new(),
                author: String::new(),
            });
        };

        let mut entry = archive
            .by_name(&name)
            .with_context(|| format!("Failed to read {} from CBZ", name))?;
        let mut bytes = Vec::new();
        entry.read_to_end(&mut bytes)?;
        let xml = String::from_utf8_lossy(&bytes);
        Ok(CbzComicInfo {
            title: first_non_empty(&[
                xml_tag_text(&xml, "Title"),
                xml_tag_text(&xml, "Series"),
            ]),
            author: first_non_empty(&[
                xml_tag_text(&xml, "Writer"),
                xml_tag_text(&xml, "Penciller"),
            ]),
        })
    })
}

fn first_non_empty(values: &[String]) -> String {
    values
        .iter()
        .find(|value| !value.is_empty())
        .cloned()
        .unwrap_or_default()
}

fn xml_tag_text(xml: &str, tag: &str) -> String {
    let lower = xml.to_ascii_lowercase();
    let open = format!("<{}>", tag.to_ascii_lowercase());
    let close = format!("</{}>", tag.to_ascii_lowercase());
    let Some(start) = lower.find(&open) else {
        return String::new();
    };
    let content_start = start + open.len();
    let Some(relative_end) = lower[content_start..].find(&close) else {
        return String::new();
    };
    let raw = xml[content_start..content_start + relative_end].trim();
    let text = if raw.starts_with("<![CDATA[") && raw.ends_with("]]>") {
        &raw[9..raw.len() - 3]
    } else {
        raw
    };
    unescape_xml_text(text)
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
}

fn unescape_xml_text(value: &str) -> String {
    let mut out = String::with_capacity(value.len());
    let mut rest = value;
    while let Some(amp) = rest.find('&') {
        out.push_str(&rest[..amp]);
        let candidate = &rest[amp..];
        let entity_end = candidate
            .find(';')
            .filter(|&end| end > 1 && end <= 10);
        let Some(end) = entity_end else {
            out.push('&');
            rest = &candidate[1..];
            continue;
        };
        let entity = &candidate[1..end];
        let decoded = match entity {
            "amp" => Some('&'),
            "lt" => Some('<'),
            "gt" => Some('>'),
            "quot" => Some('"'),
            "apos" => Some('\''),
            _ => {
                let code = entity
                    .strip_prefix("#x")
                    .or_else(|| entity.strip_prefix("#X"))
                    .and_then(|hex| u32::from_str_radix(hex, 16).ok())
                    .or_else(|| {
                        entity
                            .strip_prefix('#')
                            .and_then(|dec| dec.parse::<u32>().ok())
                    });
                code.and_then(char::from_u32)
            }
        };
        match decoded {
            Some(ch) => {
                out.push(ch);
                rest = &candidate[end + 1..];
            }
            None => {
                out.push('&');
                rest = &candidate[1..];
            }
        }
    }
    out.push_str(rest);
    out
}

fn image_dimensions(bytes: &[u8]) -> Option<(u32, u32)> {
    if bytes.len() >= 24 && bytes.starts_with(&[0x89, b'P', b'N', b'G', 0x0D, 0x0A, 0x1A, 0x0A]) {
        let width = u32::from_be_bytes(bytes[16..20].try_into().ok()?);
        let height = u32::from_be_bytes(bytes[20..24].try_into().ok()?);
        return (width > 0 && height > 0).then_some((width, height));
    }
    if bytes.len() >= 10 && bytes.starts_with(b"GIF8") {
        let width = u16::from_le_bytes(bytes[6..8].try_into().ok()?) as u32;
        let height = u16::from_le_bytes(bytes[8..10].try_into().ok()?) as u32;
        return (width > 0 && height > 0).then_some((width, height));
    }
    if bytes.starts_with(&[0xFF, 0xD8]) {
        return jpeg_dimensions(bytes);
    }
    if bytes.len() >= 12 && &bytes[0..4] == b"RIFF" && &bytes[8..12] == b"WEBP" {
        return webp_dimensions(bytes);
    }
    if bytes.len() >= 12 && (&bytes[4..12] == b"ftypavif" || &bytes[4..12] == b"ftypavis") {
        return avif_dimensions(bytes);
    }
    None
}

fn jpeg_dimensions(bytes: &[u8]) -> Option<(u32, u32)> {
    let mut index = 2;
    while index + 9 <= bytes.len() {
        if bytes[index] != 0xFF {
            index += 1;
            continue;
        }
        let marker = bytes[index + 1];
        if marker == 0xD8 || marker == 0x01 || (0xD0..=0xD7).contains(&marker) {
            index += 2;
            continue;
        }
        if marker == 0xDA || marker == 0xD9 {
            return None;
        }
        let length = u16::from_be_bytes([bytes[index + 2], bytes[index + 3]]) as usize;
        let is_sof = matches!(
            marker,
            0xC0..=0xC3 | 0xC5..=0xC7 | 0xC9..=0xCB | 0xCD..=0xCF
        );
        if is_sof {
            let height = u16::from_be_bytes([bytes[index + 5], bytes[index + 6]]) as u32;
            let width = u16::from_be_bytes([bytes[index + 7], bytes[index + 8]]) as u32;
            return (width > 0 && height > 0).then_some((width, height));
        }
        if length < 2 {
            return None;
        }
        index += 2 + length;
    }
    None
}

fn webp_dimensions(bytes: &[u8]) -> Option<(u32, u32)> {
    let mut index = 12;
    while index + 8 <= bytes.len() {
        let tag = &bytes[index..index + 4];
        let size = u32::from_le_bytes(bytes[index + 4..index + 8].try_into().ok()?) as usize;
        let data = bytes.get(index + 8..)?;
        match tag {
            b"VP8X" if data.len() >= 10 => {
                let width = 1 + u32::from_le_bytes([data[4], data[5], data[6], 0]);
                let height = 1 + u32::from_le_bytes([data[7], data[8], data[9], 0]);
                return (width > 1 && height > 1).then_some((width, height));
            }
            b"VP8 " if data.len() >= 10 && data[3..6] == [0x9D, 0x01, 0x2A] => {
                let width = (u16::from_le_bytes([data[6], data[7]]) & 0x3FFF) as u32;
                let height = (u16::from_le_bytes([data[8], data[9]]) & 0x3FFF) as u32;
                return (width > 0 && height > 0).then_some((width, height));
            }
            b"VP8L" if data.len() >= 5 && data[0] == 0x2F => {
                let bits = u32::from_le_bytes([data[1], data[2], data[3], data[4]]);
                let width = (bits & 0x3FFF) + 1;
                let height = ((bits >> 14) & 0x3FFF) + 1;
                return Some((width, height));
            }
            _ => {}
        }
        index += 8 + size + (size & 1);
    }
    None
}

fn avif_dimensions(bytes: &[u8]) -> Option<(u32, u32)> {
    let offset = bytes.windows(4).position(|window| window == b"ispe")?;
    if offset + 16 > bytes.len() {
        return None;
    }
    let width = u32::from_be_bytes(bytes[offset + 8..offset + 12].try_into().ok()?);
    let height = u32::from_be_bytes(bytes[offset + 12..offset + 16].try_into().ok()?);
    (width > 0 && height > 0).then_some((width, height))
}

pub fn read_cbz_page(cbz_path: String, page_index: i64) -> Result<Vec<u8>> {
    with_open_archive(&cbz_path, |archive, names| {
        let target = names
            .get(page_index as usize)
            .ok_or_else(|| anyhow::anyhow!("Page index {} out of range (total: {})", page_index, names.len()))?;

        let mut entry = archive
            .by_name(target)
            .with_context(|| format!("Failed to find page {} in CBZ", target))?;
        let mut buf = Vec::new();
        entry.read_to_end(&mut buf)?;
        Ok(buf)
    })
}

pub struct CbzPageSlice {
    pub bytes: Vec<u8>,
    pub height: i64,
}

pub struct CbzPageSlices {
    pub width: i64,
    pub height: i64,
    pub slices: Vec<CbzPageSlice>,
}

/// Splits a tall page into vertical strips at original resolution. Android GPU
/// textures cap around 4096 px, so decoding the full strip scales its width down
/// to fit and makes downloaded pages look compressed. Lossless WebP keeps every
/// pixel while each strip stays inside the texture limit.
fn split_page_for_display(data: Vec<u8>, max_slice_height: i64) -> CbzPageSlices {
    let (header_width, header_height) = image_dimensions(&data).unwrap_or((0, 0));
    let max_height = max_slice_height.clamp(256, 16384) as u32;

    let fallback = || CbzPageSlices {
        width: header_width as i64,
        height: header_height as i64,
        slices: vec![CbzPageSlice {
            bytes: data.clone(),
            height: header_height as i64,
        }],
    };

    if header_width == 0 || header_height <= max_height {
        return fallback();
    }

    let Ok(image) = image::load_from_memory(&data) else {
        return fallback();
    };
    let width = image.width();
    let height = image.height();
    if width == 0 || height <= max_height {
        return CbzPageSlices {
            width: width as i64,
            height: height as i64,
            slices: vec![CbzPageSlice {
                bytes: data,
                height: height as i64,
            }],
        };
    }

    let mut slices = Vec::new();
    let mut top = 0;
    while top < height {
        let slice_height = max_height.min(height - top);
        let crop = image.crop_imm(0, top, width, slice_height);
        let mut encoded = Vec::new();
        if encode_lossless_webp(&crop, &mut encoded).is_err() {
            return fallback();
        }
        slices.push(CbzPageSlice {
            bytes: encoded,
            height: slice_height as i64,
        });
        top += slice_height;
    }

    CbzPageSlices {
        width: width as i64,
        height: height as i64,
        slices,
    }
}

pub fn read_cbz_page_for_display(
    cbz_path: String,
    page_index: i64,
    max_slice_height: i64,
) -> Result<CbzPageSlices> {
    let bytes = read_cbz_page(cbz_path, page_index)?;
    Ok(split_page_for_display(bytes, max_slice_height))
}

fn encode_lossless_webp(image: &image::DynamicImage, out: &mut Vec<u8>) -> Result<()> {
    use image::ImageEncoder;
    let encoder = image::codecs::webp::WebPEncoder::new_lossless(out);
    if image.color().has_alpha() {
        let rgba = image.to_rgba8();
        encoder
            .write_image(rgba.as_raw(), rgba.width(), rgba.height(), image::ExtendedColorType::Rgba8)
            .context("Failed to encode lossless WebP page slice")?;
    } else {
        let rgb = image.to_rgb8();
        encoder
            .write_image(rgb.as_raw(), rgb.width(), rgb.height(), image::ExtendedColorType::Rgb8)
            .context("Failed to encode lossless WebP page slice")?;
    }
    Ok(())
}

fn lock_cache() -> std::sync::MutexGuard<'static, ArchiveCache> {
    ARCHIVE_CACHE.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// Drops the cached handle for a path. Windows refuses to delete or replace a file
/// that still has an open handle, so callers that remove downloaded chapters must
/// evict the entry first.
pub(crate) fn invalidate_archive_cache(cbz_path: &str) {
    lock_cache().entries.remove(cbz_path);
}

/// Serves an open archive from the bounded cache, reopening it when the file on disk
/// changed. The downloader writes a `.tmp` file and renames it into place, so a new
/// length or mtime is the only reliable signal that a cached handle is obsolete;
/// a failed read also evicts the handle because the reader's position may be broken.
fn with_open_archive<T>(
    cbz_path: &str,
    action: impl FnOnce(&mut zip::ZipArchive<File>, &[String]) -> Result<T>,
) -> Result<T> {
    let metadata = std::fs::metadata(cbz_path)
        .with_context(|| format!("Failed to read CBZ metadata: {}", cbz_path))?;
    let file_len = metadata.len();
    let modified = metadata.modified().ok();

    let mut cache = lock_cache();
    cache.tick += 1;
    let tick = cache.tick;

    let is_stale = cache
        .entries
        .get(cbz_path)
        .map(|entry| entry.file_len != file_len || entry.modified != modified)
        .unwrap_or(true);
    if is_stale {
        cache.entries.remove(cbz_path);
    }

    if !cache.entries.contains_key(cbz_path) {
        while cache.entries.len() >= MAX_OPEN_ARCHIVES {
            let oldest = cache
                .entries
                .iter()
                .min_by_key(|(_, entry)| entry.last_used)
                .map(|(key, _)| key.clone());
            match oldest {
                Some(key) => {
                    cache.entries.remove(&key);
                }
                None => break,
            }
        }
        // Opening parses the whole central directory, so a partially written or corrupt
        // archive fails here and never reaches the cache.
        cache.entries.insert(cbz_path.to_string(), open_archive(cbz_path, file_len, modified)?);
    }

    let result = {
        let entry = cache
            .entries
            .get_mut(cbz_path)
            .expect("archive inserted into cache above");
        entry.last_used = tick;
        action(&mut entry.archive, &entry.names)
    };

    if result.is_err() {
        cache.entries.remove(cbz_path);
    }
    result
}

fn open_archive(cbz_path: &str, file_len: u64, modified: Option<SystemTime>) -> Result<CachedArchive> {
    let file = File::open(cbz_path).with_context(|| format!("Failed to open CBZ file: {}", cbz_path))?;
    let mut archive = zip::ZipArchive::new(file)
        .with_context(|| format!("Failed to read CBZ archive: {}", cbz_path))?;

    let mut names = Vec::new();
    for index in 0..archive.len() {
        if let Ok(entry) = archive.by_index_raw(index) {
            let name = entry.name().to_string();
            if is_image_entry(&name) {
                names.push(name);
            }
        }
    }
    names.sort();

    Ok(CachedArchive {
        archive,
        names,
        file_len,
        modified,
        last_used: 0,
    })
}

fn is_image_entry(name: &str) -> bool {
    let lower = name.to_ascii_lowercase();
    IMAGE_EXTENSIONS.iter().any(|ext| lower.ends_with(ext))
}

fn paths_refer_to_same_file(first: &str, second: &str) -> bool {
    match (std::fs::canonicalize(first), std::fs::canonicalize(second)) {
        (Ok(first), Ok(second)) => first == second,
        _ => false,
    }
}

fn stored_options() -> SimpleFileOptions {
    SimpleFileOptions::default().compression_method(zip::CompressionMethod::Stored)
}

fn escape_xml_text(value: &str) -> String {
    let mut escaped = String::with_capacity(value.len());
    for ch in value.chars() {
        match ch {
            '&' => escaped.push_str("&amp;"),
            '<' => escaped.push_str("&lt;"),
            '>' => escaped.push_str("&gt;"),
            '"' => escaped.push_str("&quot;"),
            '\'' => escaped.push_str("&apos;"),
            _ => escaped.push(ch),
        }
    }
    escaped
}

fn comic_info_xml(series: &str, volume: &str, number: &str, page_count: i64) -> String {
    format!(
        r#"<?xml version="1.0" encoding="utf-8"?>
<ComicInfo xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xmlns:xsd="http://www.w3.org/2001/XMLSchema">
  <Series>{}</Series>
  <Volume>{}</Volume>
  <Number>{}</Number>
  <PageCount>{}</PageCount>
  <Manga>YesAndRightToLeft</Manga>
</ComicInfo>"#,
        escape_xml_text(series),
        escape_xml_text(volume),
        escape_xml_text(number),
        page_count
    )
}

/// Rewrites the downloaded archive into the export file. Images are already compressed,
/// so entries are stored verbatim instead of being deflated again on the device.
fn export_from_archive(
    source_cbz: &str,
    series: &str,
    volume: &str,
    number: &str,
    output_path: &str,
) -> Result<()> {
    let source_file = File::open(source_cbz)
        .with_context(|| format!("Failed to open source CBZ: {}", source_cbz))?;
    let mut source = zip::ZipArchive::new(source_file)
        .with_context(|| format!("Failed to read source CBZ: {}", source_cbz))?;

    let output_file = File::create(output_path).context("Failed to create CBZ file")?;
    let mut writer = zip::ZipWriter::new(output_file);
    let options = stored_options();

    let mut page_count = 0i64;
    let mut has_comic_info = false;

    for index in 0..source.len() {
        let mut entry = match source.by_index(index) {
            Ok(entry) => entry,
            Err(_) => continue,
        };
        if entry.is_dir() {
            continue;
        }

        let name = entry.name().to_string();
        if name.eq_ignore_ascii_case(COMIC_INFO_NAME) {
            has_comic_info = true;
        }
        if is_image_entry(&name) {
            page_count += 1;
        }

        writer
            .start_file(&name, options)
            .with_context(|| format!("Failed to add {} to CBZ", name))?;
        std::io::copy(&mut entry, &mut writer)
            .with_context(|| format!("Failed to copy {} into CBZ", name))?;
    }

    if !has_comic_info {
        writer
            .start_file(COMIC_INFO_NAME, options)
            .context("Failed to start ComicInfo.xml")?;
        writer
            .write_all(comic_info_xml(series, volume, number, page_count).as_bytes())
            .context("Failed to write ComicInfo.xml")?;
    }

    writer.finish().context("Failed to finalize zip")?;
    Ok(())
}

fn export_from_directory(
    source_dir: &str,
    series: &str,
    volume: &str,
    number: &str,
    output_path: &str,
) -> Result<()> {
    let file = File::create(output_path).context("Failed to create CBZ file")?;
    let mut zip = zip::ZipWriter::new(file);
    let options = SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated);

    let mut entries: Vec<_> = std::fs::read_dir(source_dir)?
        .filter_map(|e| e.ok())
        .collect();

    entries.sort_by_key(|e| e.file_name());

    let mut page_count = 0;
    for entry in entries {
        let path = entry.path();
        if path.is_file() {
            let file_name = entry.file_name().to_string_lossy().to_string();
            zip.start_file(&file_name, options).context("Failed to start file in zip")?;
            let mut f = File::open(&path).context("Failed to open image file")?;
            let mut buffer = Vec::new();
            f.read_to_end(&mut buffer)?;
            zip.write_all(&buffer).context("Failed to write to zip")?;
            page_count += 1;
        }
    }

    zip.start_file(COMIC_INFO_NAME, options).context("Failed to start ComicInfo.xml")?;
    zip.write_all(comic_info_xml(series, volume, number, page_count).as_bytes())
        .context("Failed to write ComicInfo.xml")?;

    zip.finish().context("Failed to finalize zip")?;
    Ok(())
}
pub struct RecompressProgress {
    pub chapter_index: i64,
    pub total_chapters: i64,
    pub current_page: i64,
    pub total_pages: i64,
    pub bytes_before: i64,
    pub bytes_after: i64,
    pub done: bool,
    pub cancelled: bool,
}

#[flutter_rust_bridge::frb(sync)]
pub fn cancel_recompress() {
    RECOMPRESS_CANCELLED.store(true, Ordering::SeqCst);
}

/// Re-encodes every page of the given archives at `level` (1 balanced, 2 strong).
/// Each archive is written to a sibling `.recompress.tmp` file and swapped in only
/// when it actually got smaller, so an interrupted or pointless run never damages
/// the downloaded chapter.
pub async fn recompress_downloaded_chapters(
    cbz_paths: Vec<String>,
    level: i64,
    sink: StreamSink<RecompressProgress>,
) -> Result<()> {
    let _run_guard = RECOMPRESS_RUN.lock().await;
    RECOMPRESS_CANCELLED.store(false, Ordering::SeqCst);
    let _cancel_reset = RecompressCancelReset;
    let total_chapters = cbz_paths.len() as i64;
    let mut bytes_before = 0i64;
    let mut bytes_after = 0i64;
    let mut cancelled = false;

    for (index, path) in cbz_paths.iter().enumerate() {
        if RECOMPRESS_CANCELLED.load(Ordering::SeqCst) {
            cancelled = true;
            break;
        }
        if !Path::new(path).is_file() {
            continue;
        }
        // The download engine writes `<chapter>.cbz.tmp` before renaming; skip a
        // chapter that is still being fetched so we never race its rename.
        let download_tmp = format!("{}.tmp", path);
        if Path::new(&download_tmp).exists() {
            continue;
        }

        let _ = sink.add(RecompressProgress {
            chapter_index: index as i64,
            total_chapters,
            current_page: 0,
            total_pages: 0,
            bytes_before,
            bytes_after,
            done: false,
            cancelled: false,
        });

        let before_so_far = bytes_before;
        let after_so_far = bytes_after;
        let outcome = recompress_cbz_file(path, level, &RECOMPRESS_CANCELLED, &mut |page, total_pages| {
            let _ = sink.add(RecompressProgress {
                chapter_index: index as i64,
                total_chapters,
                current_page: page,
                total_pages,
                bytes_before: before_so_far,
                bytes_after: after_so_far,
                done: false,
                cancelled: false,
            });
        })?;

        match outcome {
            RecompressOutcome::Replaced { before, after } => {
                bytes_before += before;
                bytes_after += after;
            }
            RecompressOutcome::Unchanged => {}
            RecompressOutcome::Cancelled => {
                cancelled = true;
                break;
            }
        }

        let _ = sink.add(RecompressProgress {
            chapter_index: (index + 1) as i64,
            total_chapters,
            current_page: 0,
            total_pages: 0,
            bytes_before,
            bytes_after,
            done: false,
            cancelled: false,
        });
    }

    let _ = sink.add(RecompressProgress {
        chapter_index: total_chapters,
        total_chapters,
        current_page: 0,
        total_pages: 0,
        bytes_before,
        bytes_after,
        done: true,
        cancelled,
    });
    Ok(())
}

enum RecompressOutcome {
    Replaced { before: i64, after: i64 },
    Unchanged,
    Cancelled,
}

enum RecompressWrite {
    Written(i64),
    Cancelled,
}

fn recompress_cbz_file(
    cbz_path: &str,
    level: i64,
    cancelled: &AtomicBool,
    on_page: &mut dyn FnMut(i64, i64),
) -> Result<RecompressOutcome> {
    let before = std::fs::metadata(cbz_path)
        .with_context(|| format!("Failed to read CBZ metadata: {}", cbz_path))?
        .len() as i64;
    if before <= 0 {
        return Ok(RecompressOutcome::Unchanged);
    }
    let tmp_path = format!("{}.recompress.tmp", cbz_path);
    let _ = std::fs::remove_file(&tmp_path);

    let written = match write_recompressed_archive(cbz_path, &tmp_path, level, cancelled, on_page) {
        Ok(written) => written,
        Err(error) => {
            let _ = std::fs::remove_file(&tmp_path);
            return Err(error);
        }
    };

    match written {
        RecompressWrite::Cancelled => {
            let _ = std::fs::remove_file(&tmp_path);
            Ok(RecompressOutcome::Cancelled)
        }
        RecompressWrite::Written(after) => {
            if after >= before {
                let _ = std::fs::remove_file(&tmp_path);
                return Ok(RecompressOutcome::Unchanged);
            }
            invalidate_archive_cache(cbz_path);
            replace_cbz_with_tmp(&tmp_path, cbz_path)?;
            Ok(RecompressOutcome::Replaced { before, after })
        }
    }
}

fn replace_cbz_with_tmp(tmp_path: &str, cbz_path: &str) -> Result<()> {
    if let Err(error) = std::fs::rename(tmp_path, cbz_path) {
        let _ = std::fs::remove_file(tmp_path);
        return Err(error).with_context(|| format!("Failed to replace CBZ: {}", cbz_path));
    }
    Ok(())
}

fn write_recompressed_archive(
    source_path: &str,
    tmp_path: &str,
    level: i64,
    cancelled: &AtomicBool,
    on_page: &mut dyn FnMut(i64, i64),
) -> Result<RecompressWrite> {
    let source_file = File::open(source_path)
        .with_context(|| format!("Failed to open CBZ: {}", source_path))?;
    let mut source = zip::ZipArchive::new(source_file)
        .with_context(|| format!("Failed to read CBZ: {}", source_path))?;

    let mut total_pages = 0i64;
    for index in 0..source.len() {
        if let Ok(entry) = source.by_index_raw(index) {
            if is_image_entry(entry.name()) {
                total_pages += 1;
            }
        }
    }

    let out_file = File::create(tmp_path).context("Failed to create recompressed CBZ")?;
    let mut writer = zip::ZipWriter::new(out_file);
    let options = stored_options();
    let mut page_index = 0i64;

    for index in 0..source.len() {
        if cancelled.load(Ordering::SeqCst) {
            return Ok(RecompressWrite::Cancelled);
        }
        let mut entry = match source.by_index(index) {
            Ok(entry) => entry,
            Err(_) => continue,
        };
        if entry.is_dir() {
            continue;
        }
        let name = entry.name().to_string();
        let mut data = Vec::new();
        entry
            .read_to_end(&mut data)
            .with_context(|| format!("Failed to read {} from CBZ", name))?;
        drop(entry);

        let is_image = is_image_entry(&name);
        let (out_name, out_data) = if is_image {
            let (bytes, ext) = compress_page(data, level);
            let target = match ext {
                Some(ext) => {
                    let stem = match name.rfind('.') {
                        Some(pos) => &name[..pos],
                        None => name.as_str(),
                    };
                    format!("{}.{}", stem, ext)
                }
                None => name.clone(),
            };
            (target, bytes)
        } else {
            (name.clone(), data)
        };

        writer
            .start_file(&out_name, options)
            .with_context(|| format!("Failed to add {} to recompressed CBZ", out_name))?;
        writer
            .write_all(&out_data)
            .with_context(|| format!("Failed to write {} to recompressed CBZ", out_name))?;

        if is_image {
            page_index += 1;
            on_page(page_index, total_pages);
        }
    }

    let file = writer
        .finish()
        .context("Failed to finalize recompressed CBZ")?;
    let after = file
        .metadata()
        .context("Failed to measure recompressed CBZ")?
        .len() as i64;
    Ok(RecompressWrite::Written(after))
}

#[cfg(test)]
mod comic_info_tests {
    use super::{get_cbz_comic_info, xml_tag_text};
    use std::io::Write;
    use std::path::PathBuf;
    use zip::write::SimpleFileOptions;

    fn temp_dir(label: &str) -> PathBuf {
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_nanos())
            .unwrap_or(0);
        let dir = std::env::temp_dir().join(format!(
            "mangaloader_comic_info_{}_{}_{}",
            label,
            std::process::id(),
            nanos
        ));
        std::fs::create_dir_all(&dir).expect("create temp dir");
        dir
    }

    fn write_archive(path: &std::path::Path, entries: &[(&str, &[u8])]) {
        let file = std::fs::File::create(path).expect("create archive");
        let mut zip = zip::ZipWriter::new(file);
        let options =
            SimpleFileOptions::default().compression_method(zip::CompressionMethod::Stored);
        for (name, data) in entries {
            zip.start_file(*name, options).expect("start entry");
            zip.write_all(data).expect("write entry");
        }
        zip.finish().expect("finish archive");
    }

    #[test]
    fn reads_title_and_writer_with_entities() {
        let dir = temp_dir("fields");
        let path = dir.join("v1_c1.cbz");
        write_archive(
            &path,
            &[(
                "ComicInfo.xml",
                b"<ComicInfo><Series>Fallback &amp; Series</Series>\
                  <Title>Tom &amp; Jerry &#8212; Night</Title>\
                  <Writer>Jane &#x0414;oe</Writer></ComicInfo>",
            )],
        );

        let info = get_cbz_comic_info(path.to_str().expect("path").to_string()).expect("read info");
        assert_eq!(info.title, "Tom & Jerry \u{2014} Night");
        assert_eq!(info.author, "Jane \u{0414}oe");

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn falls_back_to_series_and_penciller_in_subfolder() {
        let dir = temp_dir("fallback");
        let path = dir.join("v1_c1.zip");
        write_archive(
            &path,
            &[
                ("pages/001.png", b"not-an-image"),
                (
                    "pages/ComicInfo.xml",
                    b"<ComicInfo><Series>Nested Series</Series><Penciller>P. Artist</Penciller></ComicInfo>",
                ),
            ],
        );

        let info = get_cbz_comic_info(path.to_str().expect("path").to_string()).expect("read info");
        assert_eq!(info.title, "Nested Series");
        assert_eq!(info.author, "P. Artist");

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn missing_comic_info_returns_empty_fields() {
        let dir = temp_dir("missing");
        let path = dir.join("v1_c1.cbz");
        write_archive(&path, &[("001.png", b"page")]);

        let info = get_cbz_comic_info(path.to_str().expect("path").to_string()).expect("read info");
        assert!(info.title.is_empty());
        assert!(info.author.is_empty());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn reads_cdata_text() {
        let xml = "<ComicInfo><Title><![CDATA[<Raw> & Title]]></Title></ComicInfo>";
        assert_eq!(xml_tag_text(xml, "Title"), "<Raw> & Title");
    }
}

#[cfg(test)]
mod page_size_tests {
    use super::image_dimensions;

    #[test]
    fn reads_png_header() {
        let mut bytes = vec![0x89, b'P', b'N', b'G', 0x0D, 0x0A, 0x1A, 0x0A];
        bytes.extend_from_slice(&13u32.to_be_bytes());
        bytes.extend_from_slice(b"IHDR");
        bytes.extend_from_slice(&760u32.to_be_bytes());
        bytes.extend_from_slice(&11521u32.to_be_bytes());
        assert_eq!(image_dimensions(&bytes), Some((760, 11521)));
    }

    #[test]
    fn reads_jpeg_sof() {
        let mut bytes = vec![0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x04, 0x00, 0x00];
        bytes.extend_from_slice(&[0xFF, 0xC0, 0x00, 0x11, 0x08]);
        bytes.extend_from_slice(&1200u16.to_be_bytes());
        bytes.extend_from_slice(&800u16.to_be_bytes());
        bytes.extend_from_slice(&[0x03, 0x01, 0x11, 0x00, 0x02, 0x11, 0x00, 0x03, 0x11, 0x00]);
        assert_eq!(image_dimensions(&bytes), Some((800, 1200)));
    }

    #[test]
    fn reads_lossless_webp_header() {
        let mut bytes = Vec::new();
        bytes.extend_from_slice(b"RIFF");
        bytes.extend_from_slice(&0u32.to_le_bytes());
        bytes.extend_from_slice(b"WEBPVP8L");
        bytes.extend_from_slice(&5u32.to_le_bytes());
        bytes.push(0x2F);
        let bits = (11520u32 << 14) | 759u32;
        bytes.extend_from_slice(&bits.to_le_bytes());
        assert_eq!(image_dimensions(&bytes), Some((760, 11521)));
    }

    #[test]
    fn rejects_unknown_headers() {
        assert_eq!(image_dimensions(b"not an image at all"), None);
    }
}

#[cfg(test)]
mod page_slice_tests {
    use super::split_page_for_display;

    fn sample_png(width: u32, height: u32) -> Vec<u8> {
        let mut image = image::RgbImage::new(width, height);
        for (x, y, pixel) in image.enumerate_pixels_mut() {
            *pixel = image::Rgb([
                ((x * 3 + y) % 251) as u8,
                ((y * 5 + x) % 241) as u8,
                ((x * 7 + y * 11) % 239) as u8,
            ]);
        }
        let mut out = Vec::new();
        image::DynamicImage::ImageRgb8(image)
            .write_to(&mut std::io::Cursor::new(&mut out), image::ImageFormat::Png)
            .expect("encode sample png");
        out
    }

    #[test]
    fn short_pages_keep_original_bytes() {
        let source = sample_png(64, 120);
        let slices = split_page_for_display(source.clone(), 256);
        assert_eq!(slices.slices.len(), 1);
        assert_eq!(slices.slices[0].bytes, source);
        assert_eq!(slices.width, 64);
        assert_eq!(slices.height, 120);
    }

    #[test]
    fn tall_pages_split_without_losing_pixels() {
        let slices = split_page_for_display(sample_png(96, 700), 256);
        assert_eq!(slices.width, 96);
        assert_eq!(slices.height, 700);
        assert_eq!(slices.slices.len(), 3);
        assert_eq!(
            slices.slices.iter().map(|slice| slice.height).sum::<i64>(),
            700
        );
        for slice in &slices.slices {
            let decoded = image::load_from_memory(&slice.bytes).expect("decode slice");
            assert_eq!(decoded.width(), 96);
            assert_eq!(decoded.height(), slice.height as u32);
        }
    }

    #[test]
    fn undecodable_tall_data_falls_back_to_original() {
        let header_only = {
            let mut bytes = vec![0x89, b'P', b'N', b'G', 0x0D, 0x0A, 0x1A, 0x0A];
            bytes.extend_from_slice(&13u32.to_be_bytes());
            bytes.extend_from_slice(b"IHDR");
            bytes.extend_from_slice(&760u32.to_be_bytes());
            bytes.extend_from_slice(&9000u32.to_be_bytes());
            bytes
        };
        let slices = split_page_for_display(header_only.clone(), 256);
        assert_eq!(slices.slices.len(), 1);
        assert_eq!(slices.slices[0].bytes, header_only);
        assert_eq!(slices.width, 760);
        assert_eq!(slices.height, 9000);
    }
}

#[cfg(test)]
mod recompress_tests {
    use super::{
        recompress_cbz_file, replace_cbz_with_tmp, RecompressOutcome,
    };
    use std::io::{Read, Write};
    use std::path::PathBuf;
    use std::sync::atomic::AtomicBool;
    use zip::write::SimpleFileOptions;

    fn temp_dir(label: &str) -> PathBuf {
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_nanos())
            .unwrap_or(0);
        let dir = std::env::temp_dir().join(format!(
            "mangaloader_recompress_{}_{}_{}",
            label,
            std::process::id(),
            nanos
        ));
        std::fs::create_dir_all(&dir).expect("create temp dir");
        dir
    }

    fn sample_png(width: u32, height: u32) -> Vec<u8> {
        let mut image = image::RgbImage::new(width, height);
        for (x, y, pixel) in image.enumerate_pixels_mut() {
            *pixel = image::Rgb([
                ((x * 7 + y) % 251) as u8,
                ((y * 5 + x) % 241) as u8,
                ((x * 3 + y * 11) % 239) as u8,
            ]);
        }
        let mut out = Vec::new();
        image::DynamicImage::ImageRgb8(image)
            .write_to(&mut std::io::Cursor::new(&mut out), image::ImageFormat::Png)
            .expect("encode sample png");
        out
    }

    fn write_archive(path: &std::path::Path, pages: &[(&str, &[u8])]) {
        let file = std::fs::File::create(path).expect("create archive");
        let mut zip = zip::ZipWriter::new(file);
        let options =
            SimpleFileOptions::default().compression_method(zip::CompressionMethod::Stored);
        for (name, data) in pages {
            zip.start_file(*name, options).expect("start entry");
            zip.write_all(data).expect("write entry");
        }
        zip.finish().expect("finish archive");
    }

    #[test]
    fn shrinks_large_pages_and_keeps_comic_info() {
        let cancelled = AtomicBool::new(false);
        let dir = temp_dir("shrink");
        let path = dir.join("v1_c1.cbz");
        let png = sample_png(1600, 800);
        write_archive(
            &path,
            &[
                ("0001.png", &png),
                ("ComicInfo.xml", b"<ComicInfo><PageCount>1</PageCount></ComicInfo>"),
            ],
        );
        let original_len = std::fs::metadata(&path).expect("stat").len();

        let outcome = recompress_cbz_file(path.to_str().expect("path"), 2, &cancelled, &mut |_, _| {})
            .expect("recompress");
        match outcome {
            RecompressOutcome::Replaced { before, after } => {
                assert_eq!(before as u64, original_len);
                assert!(after < before, "expected smaller archive: {after} >= {before}");
            }
            _ => panic!("expected the archive to be replaced"),
        }

        let file = std::fs::File::open(&path).expect("open result");
        let mut archive = zip::ZipArchive::new(file).expect("read result");
        let mut names = Vec::new();
        for index in 0..archive.len() {
            names.push(archive.by_index_raw(index).expect("entry").name().to_string());
        }
        assert!(names.iter().any(|name| name == "ComicInfo.xml"), "names: {names:?}");
        let page_name = names
            .iter()
            .find(|name| name.starts_with("0001."))
            .expect("page entry")
            .clone();
        let mut entry = archive.by_name(&page_name).expect("page");
        let mut bytes = Vec::new();
        entry.read_to_end(&mut bytes).expect("read page");
        let decoded = image::load_from_memory(&bytes).expect("decode page");
        assert_eq!(decoded.width(), 800);
        assert!(!dir.join("v1_c1.cbz.recompress.tmp").exists());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn keeps_original_when_archive_does_not_shrink() {
        let cancelled = AtomicBool::new(false);
        let dir = temp_dir("same");
        let path = dir.join("v1_c1.cbz");
        let tiny = sample_png(16, 16);
        write_archive(&path, &[("0001.png", &tiny)]);
        let original = std::fs::read(&path).expect("read original");

        let outcome = recompress_cbz_file(path.to_str().expect("path"), 2, &cancelled, &mut |_, _| {})
            .expect("recompress");
        assert!(matches!(outcome, RecompressOutcome::Unchanged));
        assert_eq!(std::fs::read(&path).expect("read after"), original);
        assert!(!dir.join("v1_c1.cbz.recompress.tmp").exists());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn cancellation_keeps_original_and_drops_temp_file() {
        let cancelled = AtomicBool::new(true);
        let dir = temp_dir("cancel");
        let path = dir.join("v1_c1.cbz");
        write_archive(&path, &[("0001.png", &sample_png(1600, 800))]);
        let original = std::fs::read(&path).expect("read original");

        let outcome = recompress_cbz_file(path.to_str().expect("path"), 2, &cancelled, &mut |_, _| {})
            .expect("recompress");

        assert!(matches!(outcome, RecompressOutcome::Cancelled));
        assert_eq!(std::fs::read(&path).expect("read after"), original);
        assert!(!dir.join("v1_c1.cbz.recompress.tmp").exists());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn failed_rename_removes_temp_file_and_returns_error() {
        let dir = temp_dir("rename");
        let tmp_path = dir.join("v1_c1.cbz.recompress.tmp");
        std::fs::write(&tmp_path, b"recompressed").expect("write tmp");
        let target = dir.join("v1_c1.cbz");
        std::fs::create_dir_all(&target).expect("create target dir");
        std::fs::write(target.join("keep"), b"data").expect("write target file");

        let error = replace_cbz_with_tmp(
            tmp_path.to_str().expect("tmp path"),
            target.to_str().expect("target path"),
        )
        .expect_err("rename onto a directory must fail");

        assert!(error.to_string().contains("Failed to replace CBZ"), "error: {error}");
        assert!(!tmp_path.exists());
        assert!(target.join("keep").is_file());

        let _ = std::fs::remove_dir_all(&dir);
    }
}
