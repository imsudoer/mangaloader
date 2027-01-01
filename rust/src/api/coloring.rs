use anyhow::{bail, Context, Result};
use image::imageops::FilterType;
use image::{ImageBuffer, Rgb, RgbImage};
use sha2::{Digest, Sha256};
use std::cmp::Ordering;
use std::path::Path;

/// Single colour step of a cover-derived gradient palette.
#[derive(Clone, Copy)]
pub struct PaletteColor {
    pub r: u8,
    pub g: u8,
    pub b: u8,
}

const PALETTE_SIZE: usize = 5;
const CHROMA_MAX_SIDE: u32 = 128;
const CHROMA_SATURATION: f32 = 1.2;
const CACHE_SALT: &[u8] = b"mangaloader-color-v1";

pub fn default_palette() -> Vec<PaletteColor> {
    vec![
        PaletteColor { r: 28, g: 26, b: 44 },
        PaletteColor { r: 68, g: 66, b: 102 },
        PaletteColor { r: 128, g: 104, b: 132 },
        PaletteColor { r: 206, g: 166, b: 150 },
        PaletteColor { r: 246, g: 238, b: 226 },
    ]
}

fn luma(rgb: [f32; 3]) -> f32 {
    0.299 * rgb[0] + 0.587 * rgb[1] + 0.114 * rgb[2]
}

fn boost_saturation(rgb: [f32; 3], factor: f32) -> [f32; 3] {
    let gray = luma(rgb);
    [
        (gray + (rgb[0] - gray) * factor).clamp(0.0, 255.0),
        (gray + (rgb[1] - gray) * factor).clamp(0.0, 255.0),
        (gray + (rgb[2] - gray) * factor).clamp(0.0, 255.0),
    ]
}

/// Builds a small dark-to-light palette from the manga cover with a fixed
/// k-means pass over heavily downscaled pixels so the result is deterministic.
pub fn extract_palette(cover_bytes: Vec<u8>) -> Result<Vec<PaletteColor>> {
    let decoded = image::load_from_memory(&cover_bytes).context("Failed to decode cover image")?;
    let small = decoded.resize_exact(48, 48, FilterType::Triangle).to_rgb8();
    let mut samples: Vec<[f32; 3]> = small
        .pixels()
        .map(|pixel| {
            [
                pixel.0[0] as f32,
                pixel.0[1] as f32,
                pixel.0[2] as f32,
            ]
        })
        .collect();
    if samples.is_empty() {
        bail!("Cover image has no pixels");
    }
    samples.sort_by(|a, b| {
        luma(*a)
            .partial_cmp(&luma(*b))
            .unwrap_or(Ordering::Equal)
    });
    let count = samples.len();
    let mut centroids: Vec<[f32; 3]> = (0..PALETTE_SIZE)
        .map(|index| {
            let position = ((2 * index + 1) * count / (2 * PALETTE_SIZE)).min(count - 1);
            samples[position]
        })
        .collect();

    for _ in 0..12 {
        let mut sums = vec![[0.0f32; 3]; PALETTE_SIZE];
        let mut counts = vec![0usize; PALETTE_SIZE];
        for sample in &samples {
            let mut best = 0usize;
            let mut best_distance = f32::MAX;
            for (index, centroid) in centroids.iter().enumerate() {
                let distance = (sample[0] - centroid[0]).powi(2)
                    + (sample[1] - centroid[1]).powi(2)
                    + (sample[2] - centroid[2]).powi(2);
                if distance < best_distance {
                    best_distance = distance;
                    best = index;
                }
            }
            sums[best][0] += sample[0];
            sums[best][1] += sample[1];
            sums[best][2] += sample[2];
            counts[best] += 1;
        }
        for index in 0..PALETTE_SIZE {
            if counts[index] > 0 {
                let denom = counts[index] as f32;
                centroids[index] = [
                    sums[index][0] / denom,
                    sums[index][1] / denom,
                    sums[index][2] / denom,
                ];
            }
        }
    }

    centroids.sort_by(|a, b| {
        luma(*a)
            .partial_cmp(&luma(*b))
            .unwrap_or(Ordering::Equal)
    });
    Ok(centroids
        .into_iter()
        .map(|color| {
            let boosted = boost_saturation(color, 1.18);
            PaletteColor {
                r: boosted[0].round().clamp(0.0, 255.0) as u8,
                g: boosted[1].round().clamp(0.0, 255.0) as u8,
                b: boosted[2].round().clamp(0.0, 255.0) as u8,
            }
        })
        .collect())
}

fn resolve_palette(palette: &[PaletteColor]) -> Vec<[f32; 3]> {
    let mut colors: Vec<[f32; 3]> = palette
        .iter()
        .map(|color| [color.r as f32, color.g as f32, color.b as f32])
        .collect();
    if colors.is_empty() {
        colors = default_palette()
            .iter()
            .map(|color| [color.r as f32, color.g as f32, color.b as f32])
            .collect();
    }
    colors.sort_by(|a, b| {
        luma(*a)
            .partial_cmp(&luma(*b))
            .unwrap_or(Ordering::Equal)
    });
    if colors.len() == 1 {
        let only = colors[0];
        colors.insert(0, [only[0] * 0.25, only[1] * 0.25, only[2] * 0.25]);
    }
    colors
}

fn gradient_lut(palette: &[PaletteColor]) -> Vec<[f32; 3]> {
    let colors = resolve_palette(palette);
    let mut lut = vec![[0.0f32; 3]; 256];
    for (index, slot) in lut.iter_mut().enumerate() {
        let t = index as f32 / 255.0;
        let position = t * (colors.len() - 1) as f32;
        let lower = position.floor() as usize;
        let fraction = position - lower as f32;
        let upper = (lower + 1).min(colors.len() - 1);
        for channel in 0..3 {
            slot[channel] =
                colors[lower][channel] * (1.0 - fraction) + colors[upper][channel] * fraction;
        }
    }
    lut
}

fn box_blur_rgb(src: &[[f32; 3]], width: usize, height: usize, radius: usize) -> Vec<[f32; 3]> {
    if radius == 0 || width == 0 || height == 0 {
        return src.to_vec();
    }
    let mut horizontal = vec![[0.0f32; 3]; src.len()];
    for y in 0..height {
        for x in 0..width {
            let lo = x.saturating_sub(radius);
            let hi = (x + radius).min(width - 1);
            let mut sum = [0.0f32; 3];
            for sx in lo..=hi {
                let sample = src[y * width + sx];
                for channel in 0..3 {
                    sum[channel] += sample[channel];
                }
            }
            let count = (hi - lo + 1) as f32;
            horizontal[y * width + x] = [
                sum[0] / count,
                sum[1] / count,
                sum[2] / count,
            ];
        }
    }
    let mut out = vec![[0.0f32; 3]; src.len()];
    for y in 0..height {
        let lo = y.saturating_sub(radius);
        let hi = (y + radius).min(height - 1);
        let count = (hi - lo + 1) as f32;
        for x in 0..width {
            let mut sum = [0.0f32; 3];
            for sy in lo..=hi {
                let sample = horizontal[sy * width + x];
                for channel in 0..3 {
                    sum[channel] += sample[channel];
                }
            }
            out[y * width + x] = [
                sum[0] / count,
                sum[1] / count,
                sum[2] / count,
            ];
        }
    }
    out
}

fn sample_bilinear(src: &[[f32; 3]], width: usize, height: usize, x: f32, y: f32) -> [f32; 3] {
    let sx = x.clamp(0.0, (width - 1) as f32);
    let sy = y.clamp(0.0, (height - 1) as f32);
    let x0 = sx.floor() as usize;
    let y0 = sy.floor() as usize;
    let x1 = (x0 + 1).min(width - 1);
    let y1 = (y0 + 1).min(height - 1);
    let fx = sx - x0 as f32;
    let fy = sy - y0 as f32;
    let mut out = [0.0f32; 3];
    for channel in 0..3 {
        let top = src[y0 * width + x0][channel] * (1.0 - fx)
            + src[y0 * width + x1][channel] * fx;
        let bottom = src[y1 * width + x0][channel] * (1.0 - fx)
            + src[y1 * width + x1][channel] * fx;
        out[channel] = top * (1.0 - fy) + bottom * fy;
    }
    out
}

/// Applies cover-derived colour to a page: a low-resolution chroma map is
/// descreened and blur-averaged, while the full-resolution lineart luminance
/// stays untouched underneath it. Screentone noise is therefore not coloured
/// pixel-by-pixel and ink lines keep their original sharpness.
pub fn colorize_page(image_bytes: Vec<u8>, palette: Vec<PaletteColor>) -> Result<Vec<u8>> {
    let decoded = image::load_from_memory(&image_bytes).context("Failed to decode page image")?;
    let rgb = decoded.to_rgb8();
    let (width, height) = (rgb.width(), rgb.height());
    if width == 0 || height == 0 {
        bail!("Page image has no pixels");
    }

    let scale = (CHROMA_MAX_SIDE as f32 / width.max(height) as f32).min(1.0);
    let low_width = ((width as f32 * scale).round() as u32).clamp(1, width) as usize;
    let low_height = ((height as f32 * scale).round() as u32).clamp(1, height) as usize;
    let low = image::imageops::resize(&rgb, low_width as u32, low_height as u32, FilterType::Triangle);

    let lut = gradient_lut(&palette);
    let mut chroma = Vec::with_capacity(low_width * low_height);
    for pixel in low.pixels() {
        let low_luma = (0.299 * pixel.0[0] as f32
            + 0.587 * pixel.0[1] as f32
            + 0.114 * pixel.0[2] as f32)
            .clamp(0.0, 255.0);
        let mapped = lut[low_luma.round() as usize];
        let mapped_luma = luma(mapped);
        chroma.push([
            (mapped[0] - mapped_luma) * CHROMA_SATURATION,
            (mapped[1] - mapped_luma) * CHROMA_SATURATION,
            (mapped[2] - mapped_luma) * CHROMA_SATURATION,
        ]);
    }
    let chroma = box_blur_rgb(&chroma, low_width, low_height, 1);

    let mut out = Vec::with_capacity((width * height * 3) as usize);
    let scale_x = low_width as f32 / width as f32;
    let scale_y = low_height as f32 / height as f32;
    for y in 0..height {
        let sy = (y as f32 + 0.5) * scale_y - 0.5;
        for x in 0..width {
            let sx = (x as f32 + 0.5) * scale_x - 0.5;
            let tint = sample_bilinear(&chroma, low_width, low_height, sx, sy);
            let pixel = rgb.get_pixel(x, y).0;
            let base = 0.299 * pixel[0] as f32 + 0.587 * pixel[1] as f32 + 0.114 * pixel[2] as f32;
            out.push((base + tint[0]).round().clamp(0.0, 255.0) as u8);
            out.push((base + tint[1]).round().clamp(0.0, 255.0) as u8);
            out.push((base + tint[2]).round().clamp(0.0, 255.0) as u8);
        }
    }
    let colored: RgbImage = ImageBuffer::from_raw(width, height, out)
        .context("Failed to assemble colorized page buffer")?;
    let mut encoded = Vec::new();
    let mut encoder = image::codecs::jpeg::JpegEncoder::new_with_quality(&mut encoded, 88);
    encoder
        .encode_image(&colored)
        .context("Failed to encode colorized page")?;
    Ok(encoded)
}

fn hash_page(page_bytes: &[u8], palette: &[PaletteColor]) -> String {
    let mut hasher = Sha256::new();
    hasher.update(CACHE_SALT);
    hasher.update(page_bytes);
    for color in palette {
        hasher.update([color.r, color.g, color.b]);
    }
    let digest = hasher.finalize();
    let mut hex = String::with_capacity(64);
    for byte in digest {
        use std::fmt::Write as _;
        let _ = write!(&mut hex, "{:02x}", byte);
    }
    hex
}

pub async fn coloring_cache_path(
    cache_dir: String,
    palette: Vec<PaletteColor>,
    image_bytes: Vec<u8>,
) -> Result<String> {
    tokio::task::spawn_blocking(move || {
        let hash = hash_page(&image_bytes, &palette);
        Ok::<String, anyhow::Error>(
            Path::new(&cache_dir)
                .join(format!("{}.jpg", hash))
                .to_string_lossy()
                .to_string(),
        )
    })
    .await
    .context("Coloring cache path worker failed")?
}

pub async fn colorize_page_cached(
    cache_dir: String,
    palette: Vec<PaletteColor>,
    image_bytes: Vec<u8>,
) -> Result<Vec<u8>> {
    tokio::task::spawn_blocking(move || {
        let hash = hash_page(&image_bytes, &palette);
        let dir = Path::new(&cache_dir);
        std::fs::create_dir_all(dir).context("Failed to create coloring cache directory")?;
        let target = dir.join(format!("{}.jpg", hash));
        if let Ok(bytes) = std::fs::read(&target) {
            if !bytes.is_empty() {
                return Ok(bytes);
            }
        }
        let encoded = colorize_page(image_bytes, palette)?;
        let tmp = dir.join(format!("{}.jpg.part", hash));
        std::fs::write(&tmp, &encoded).context("Failed to write coloring cache file")?;
        std::fs::rename(&tmp, &target).context("Failed to finalize coloring cache file")?;
        Ok(encoded)
    })
    .await
    .context("Coloring worker failed")?
}

pub async fn coloring_cache_size(cache_dir: String) -> i64 {
    tokio::task::spawn_blocking(move || {
        let mut total = 0i64;
        if let Ok(entries) = std::fs::read_dir(&cache_dir) {
            for entry in entries.flatten() {
                if let Ok(meta) = entry.metadata() {
                    if meta.is_file() {
                        total += meta.len() as i64;
                    }
                }
            }
        }
        total
    })
    .await
    .unwrap_or(0)
}

pub async fn clear_coloring_cache(cache_dir: String) -> Result<()> {
    tokio::task::spawn_blocking(move || {
        let dir = Path::new(&cache_dir);
        if !dir.exists() {
            return Ok(());
        }
        for entry in std::fs::read_dir(dir).context("Failed to read coloring cache")? {
            let entry = entry.context("Failed to read coloring cache entry")?;
            if entry.path().is_file() {
                let _ = std::fs::remove_file(entry.path());
            }
        }
        Ok::<(), anyhow::Error>(())
    })
    .await
    .context("Coloring cache clear worker failed")?
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Cursor;

    fn encode_png(image: &RgbImage) -> Vec<u8> {
        let mut bytes = Vec::new();
        image::DynamicImage::ImageRgb8(image.clone())
            .write_to(&mut Cursor::new(&mut bytes), image::ImageFormat::Png)
            .expect("encode png");
        bytes
    }

    fn gray_page(width: u32, height: u32) -> Vec<u8> {
        let mut image: RgbImage = ImageBuffer::from_pixel(width, height, Rgb([240, 240, 240]));
        for y in 0..height {
            for x in 0..width {
                if x > width / 3 && x < width * 2 / 3 && y > height / 4 && y < height * 3 / 4 {
                    image.put_pixel(x, y, Rgb([20, 20, 20]));
                }
            }
        }
        encode_png(&image)
    }

    fn colored_cover() -> Vec<u8> {
        let mut image: RgbImage = ImageBuffer::new(64, 64);
        for (x, y, pixel) in image.enumerate_pixels_mut() {
            let color = if y < 32 {
                if x < 32 { Rgb([30, 60, 180]) } else { Rgb([240, 200, 80]) }
            } else if x < 32 {
                Rgb([180, 40, 60])
            } else {
                Rgb([240, 238, 230])
            };
            *pixel = color;
        }
        encode_png(&image)
    }

    #[test]
    fn default_palette_is_sorted_dark_to_light() {
        let palette = default_palette();
        assert_eq!(palette.len(), PALETTE_SIZE);
        let lumas: Vec<f32> = palette
            .iter()
            .map(|c| luma([c.r as f32, c.g as f32, c.b as f32]))
            .collect();
        assert!(lumas.windows(2).all(|pair| pair[0] <= pair[1]));
    }

    #[test]
    fn palette_from_cover_has_requested_size_and_sorted_colors() {
        let palette = extract_palette(colored_cover()).expect("palette");
        assert_eq!(palette.len(), PALETTE_SIZE);
        let lumas: Vec<f32> = palette
            .iter()
            .map(|c| luma([c.r as f32, c.g as f32, c.b as f32]))
            .collect();
        assert!(lumas.windows(2).all(|pair| pair[0] <= pair[1]));
        assert!(extract_palette(b"not an image".to_vec()).is_err());
    }

    #[test]
    fn colorize_page_adds_chroma_and_keeps_lineart_contrast() {
        let page = gray_page(240, 320);
        let palette = extract_palette(colored_cover()).expect("palette");
        let colored_bytes = colorize_page(page.clone(), palette).expect("colorize");
        let colored = image::load_from_memory(&colored_bytes)
            .expect("decode colored")
            .to_rgb8();
        assert_eq!(colored.width(), 240);
        assert_eq!(colored.height(), 320);

        let mut max_channel_delta = 0i32;
        let mut min_luma = 255i32;
        let mut max_luma = 0i32;
        for pixel in colored.pixels() {
            let r = pixel.0[0] as i32;
            let g = pixel.0[1] as i32;
            let b = pixel.0[2] as i32;
            max_channel_delta = max_channel_delta.max((r - g).abs().max((g - b).abs()));
            let value = (r + g + b) / 3;
            min_luma = min_luma.min(value);
            max_luma = max_luma.max(value);
        }
        assert!(max_channel_delta > 8, "page should gain visible colour");
        assert!(max_luma - min_luma > 100, "lineart contrast must survive");
        assert!(colorize_page(b"not an image".to_vec(), default_palette()).is_err());
    }

    #[test]
    fn cache_reuses_hash_file_and_clears() {
        let dir = std::env::temp_dir().join(format!(
            "mangaloader_color_cache_{}",
            std::process::id()
        ));
        let _ = std::fs::remove_dir_all(&dir);
        let page = gray_page(120, 180);
        let palette = default_palette();
        let hash = hash_page(&page, &palette);

        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .expect("runtime");
        let first = runtime
            .block_on(colorize_page_cached(
                dir.to_string_lossy().to_string(),
                palette.clone(),
                page.clone(),
            ))
            .expect("first colorize");
        assert!(dir.join(format!("{}.jpg", hash)).exists());
        let size = runtime.block_on(coloring_cache_size(dir.to_string_lossy().to_string()));
        assert!(size > 0);
        let second = runtime
            .block_on(colorize_page_cached(
                dir.to_string_lossy().to_string(),
                palette,
                page,
            ))
            .expect("cached colorize");
        assert_eq!(first, second);
        runtime
            .block_on(clear_coloring_cache(dir.to_string_lossy().to_string()))
            .expect("clear");
        assert_eq!(
            runtime.block_on(coloring_cache_size(dir.to_string_lossy().to_string())),
            0
        );
        let _ = std::fs::remove_dir_all(&dir);
    }
}
