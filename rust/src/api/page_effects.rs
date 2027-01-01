use crate::api::model_manager::model_file_path;
use crate::api::model_runtime::load_plan;
use anyhow::{bail, Context, Result};
use image::imageops::FilterType;
use tract_onnx::prelude::*;
use tract_onnx::tract_hir::tract_ndarray::Array4;

/// Low-resolution RGBA depth map used by the reader's experimental 2.5D
/// parallax shader. The trained depth model is used when installed; otherwise a
/// heuristic ink/lines proxy keeps the feature usable without downloads.
pub struct ParallaxDepth {
    pub width: i64,
    pub height: i64,
    pub pixels: Vec<u8>,
}

const DEPTH_MAX_WIDTH: u32 = 96;
const DEPTH_MAX_HEIGHT: u32 = 192;
const DEPTH_INPUT_SIZE: usize = 224;
const IMAGENET_MEAN: [f32; 3] = [0.485, 0.456, 0.406];
const IMAGENET_STD: [f32; 3] = [0.229, 0.224, 0.225];

pub async fn build_parallax_depth(
    image_bytes: Vec<u8>,
    models_dir: Option<String>,
) -> Result<ParallaxDepth> {
    tokio::task::spawn_blocking(move || {
        if let Some(dir) = models_dir.as_deref() {
            if let Ok(depth) = build_model_depth_if_available(dir, &image_bytes) {
                return Ok(depth);
            }
        }
        build_parallax_depth_from_bytes(&image_bytes)
    })
    .await
    .context("Parallax depth worker failed")?
}

fn depth_dimensions(src_width: u32, src_height: u32) -> (u32, u32) {
    let scale = (DEPTH_MAX_WIDTH as f32 / src_width as f32)
        .min(DEPTH_MAX_HEIGHT as f32 / src_height as f32)
        .min(1.0);
    let width = ((src_width as f32 * scale).round() as u32).clamp(8, DEPTH_MAX_WIDTH);
    let height = ((src_height as f32 * scale).round() as u32).clamp(8, DEPTH_MAX_HEIGHT);
    (width, height)
}

fn build_model_depth_if_available(models_dir: &str, image_bytes: &[u8]) -> Result<ParallaxDepth> {
    let model_path =
        model_file_path(models_dir, "depth").context("Depth model is unavailable")?;
    if !model_path.exists() {
        bail!("Depth model is not installed");
    }
    let plan = load_plan(&model_path, DEPTH_INPUT_SIZE, DEPTH_INPUT_SIZE)?;
    build_model_depth(&plan, image_bytes)
}

fn preprocess_depth(image_bytes: &[u8]) -> Result<(Vec<f32>, u32, u32)> {
    let decoded = image::load_from_memory(image_bytes).context("Failed to decode page image")?;
    let (src_width, src_height) = (decoded.width(), decoded.height());
    if src_width == 0 || src_height == 0 {
        bail!("Page image has no pixels");
    }
    let rgb = decoded
        .resize_exact(
            DEPTH_INPUT_SIZE as u32,
            DEPTH_INPUT_SIZE as u32,
            FilterType::CatmullRom,
        )
        .to_rgb8();
    let mut data = Vec::with_capacity(3 * DEPTH_INPUT_SIZE * DEPTH_INPUT_SIZE);
    for channel in 0..3 {
        for pixel in rgb.pixels() {
            let value = pixel.0[channel] as f32 / 255.0;
            data.push((value - IMAGENET_MEAN[channel]) / IMAGENET_STD[channel]);
        }
    }
    Ok((data, src_width, src_height))
}

fn build_model_depth(
    plan: &crate::api::model_runtime::TractPlan,
    image_bytes: &[u8],
) -> Result<ParallaxDepth> {
    let (data, src_width, src_height) = preprocess_depth(image_bytes)?;
    let input = Array4::<f32>::from_shape_vec((1, 3, DEPTH_INPUT_SIZE, DEPTH_INPUT_SIZE), data)
        .map_err(|error| anyhow::anyhow!("Invalid depth input tensor: {error}"))?;
    let tensor: Tensor = input.into();
    let outputs = plan.run(tvec!(tensor.into()))?;
    let view = outputs
        .first()
        .context("Depth model produced no output")?
        .to_plain_array_view::<f32>()?;
    let slice = view
        .as_slice()
        .context("Depth output tensor is not contiguous")?;
    let expected = DEPTH_INPUT_SIZE * DEPTH_INPUT_SIZE;
    if slice.len() < expected {
        bail!("Unexpected depth map size {}", slice.len());
    }

    let (width, height) = depth_dimensions(src_width, src_height);
    let w = width as usize;
    let h = height as usize;
    let mut min_value = f32::MAX;
    let mut max_value = f32::MIN;
    for value in &slice[..expected] {
        min_value = min_value.min(*value);
        max_value = max_value.max(*value);
    }
    let range = (max_value - min_value).max(1e-4);

    let mut raw = vec![0.0f32; w * h];
    for y in 0..h {
        let source_y = ((y as f32 + 0.5) / h as f32 * DEPTH_INPUT_SIZE as f32 - 0.5)
            .clamp(0.0, (DEPTH_INPUT_SIZE - 1) as f32);
        let y0 = source_y.floor() as usize;
        let y1 = (y0 + 1).min(DEPTH_INPUT_SIZE - 1);
        let fy = source_y - y0 as f32;
        for x in 0..w {
            let source_x = ((x as f32 + 0.5) / w as f32 * DEPTH_INPUT_SIZE as f32 - 0.5)
                .clamp(0.0, (DEPTH_INPUT_SIZE - 1) as f32);
            let x0 = source_x.floor() as usize;
            let x1 = (x0 + 1).min(DEPTH_INPUT_SIZE - 1);
            let fx = source_x - x0 as f32;
            let top = slice[y0 * DEPTH_INPUT_SIZE + x0] * (1.0 - fx)
                + slice[y0 * DEPTH_INPUT_SIZE + x1] * fx;
            let bottom = slice[y1 * DEPTH_INPUT_SIZE + x0] * (1.0 - fx)
                + slice[y1 * DEPTH_INPUT_SIZE + x1] * fx;
            let value = top * (1.0 - fy) + bottom * fy;
            raw[y * w + x] = ((value - min_value) / range).clamp(0.0, 1.0);
        }
    }
    let smooth = box_blur(&raw, w, h, 1);
    let mut pixels = Vec::with_capacity(w * h * 4);
    for value in smooth {
        let byte = (value.clamp(0.0, 1.0) * 255.0).round() as u8;
        pixels.extend_from_slice(&[byte, byte, byte, 255]);
    }
    Ok(ParallaxDepth {
        width: width as i64,
        height: height as i64,
        pixels,
    })
}

fn box_blur(src: &[f32], width: usize, height: usize, radius: usize) -> Vec<f32> {
    if radius == 0 || width == 0 || height == 0 {
        return src.to_vec();
    }
    let mut horizontal = vec![0.0f32; src.len()];
    for y in 0..height {
        let row = &src[y * width..(y + 1) * width];
        let mut prefix = vec![0.0f32; width + 1];
        for x in 0..width {
            prefix[x + 1] = prefix[x] + row[x];
        }
        for x in 0..width {
            let lo = x.saturating_sub(radius);
            let hi = (x + radius).min(width - 1);
            let count = (hi - lo + 1) as f32;
            horizontal[y * width + x] = (prefix[hi + 1] - prefix[lo]) / count;
        }
    }
    let mut out = vec![0.0f32; src.len()];
    for x in 0..width {
        let mut prefix = vec![0.0f32; height + 1];
        for y in 0..height {
            prefix[y + 1] = prefix[y] + horizontal[y * width + x];
        }
        for y in 0..height {
            let lo = y.saturating_sub(radius);
            let hi = (y + radius).min(height - 1);
            let count = (hi - lo + 1) as f32;
            out[y * width + x] = (prefix[hi + 1] - prefix[lo]) / count;
        }
    }
    out
}

fn build_parallax_depth_from_bytes(image_bytes: &[u8]) -> Result<ParallaxDepth> {
    let decoded = image::load_from_memory(image_bytes).context("Failed to decode page image")?;
    let (src_width, src_height) = (decoded.width(), decoded.height());
    if src_width == 0 || src_height == 0 {
        bail!("Page image has no pixels");
    }

    let (width, height) = depth_dimensions(src_width, src_height);
    let luma_image = decoded
        .resize_exact(width, height, FilterType::Triangle)
        .to_luma8();
    let count = (width * height) as usize;
    let w = width as usize;
    let h = height as usize;

    let mut luma = vec![0.0f32; count];
    for (index, pixel) in luma_image.pixels().enumerate() {
        luma[index] = pixel.0[0] as f32 / 255.0;
    }

    let smooth = box_blur(&luma, w, h, 3);
    let detail_raw: Vec<f32> = luma
        .iter()
        .zip(smooth.iter())
        .map(|(sharp, blurred)| (sharp - blurred).abs())
        .collect();
    let detail = box_blur(&detail_raw, w, h, 2);

    // Inked areas and busy clusters of lines read as foreground; empty paper
    // reads as background. This is a heuristic proxy, not a trained depth map.
    let center_x = (width as f32 - 1.0) * 0.5;
    let center_y = (height as f32 - 1.0) * 0.5;
    let max_radius = (center_x * center_x + center_y * center_y).sqrt().max(1.0);
    let mut raw = vec![0.0f32; count];
    for y in 0..h {
        for x in 0..w {
            let index = y * w + x;
            let dx = x as f32 - center_x;
            let dy = y as f32 - center_y;
            let radial = 1.0 - ((dx * dx + dy * dy).sqrt() / max_radius).clamp(0.0, 1.0);
            let ink = 1.0 - smooth[index];
            let lines = (detail[index] * 4.5).clamp(0.0, 1.0);
            raw[index] = 0.60 * ink + 0.28 * lines + 0.12 * radial;
        }
    }

    let mut depth = box_blur(&raw, w, h, 2);
    let mut min_value = f32::MAX;
    let mut max_value = f32::MIN;
    for value in &depth {
        min_value = min_value.min(*value);
        max_value = max_value.max(*value);
    }
    let range = (max_value - min_value).max(1e-4);
    let mut pixels = Vec::with_capacity(count * 4);
    for value in &mut depth {
        let normalized = ((*value - min_value) / range).clamp(0.0, 1.0);
        let byte = (normalized * 255.0).round() as u8;
        pixels.extend_from_slice(&[byte, byte, byte, 255]);
    }

    Ok(ParallaxDepth {
        width: width as i64,
        height: height as i64,
        pixels,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use image::{ImageBuffer, Rgb};
    use std::io::Cursor;

    fn page_png(width: u32, height: u32) -> Vec<u8> {
        let mut image: ImageBuffer<Rgb<u8>, Vec<u8>> =
            ImageBuffer::from_pixel(width, height, Rgb([250, 250, 250]));
        for y in (height / 4)..(height * 3 / 4) {
            for x in (width / 4)..(width * 3 / 4) {
                image.put_pixel(x, y, Rgb([12, 12, 12]));
            }
        }
        let mut bytes = Vec::new();
        image::DynamicImage::ImageRgb8(image)
            .write_to(&mut Cursor::new(&mut bytes), image::ImageFormat::Png)
            .expect("encode test page");
        bytes
    }

    #[test]
    fn parallax_depth_has_bounded_dimensions_and_grayscale_rgba() {
        let png = page_png(300, 600);
        let depth = build_parallax_depth_from_bytes(&png).expect("depth");
        assert!(depth.width > 0 && depth.width <= DEPTH_MAX_WIDTH as i64);
        assert!(depth.height > 0 && depth.height <= DEPTH_MAX_HEIGHT as i64);
        assert_eq!(
            depth.pixels.len(),
            (depth.width * depth.height * 4) as usize
        );

        let mut min_value = u8::MAX;
        let mut max_value = u8::MIN;
        for chunk in depth.pixels.chunks_exact(4) {
            assert_eq!(chunk[0], chunk[1]);
            assert_eq!(chunk[1], chunk[2]);
            assert_eq!(chunk[3], 255);
            min_value = min_value.min(chunk[0]);
            max_value = max_value.max(chunk[0]);
        }
        assert!(min_value < max_value, "depth map must carry contrast");
    }

    #[test]
    fn parallax_depth_is_deterministic_and_rejects_invalid_bytes() {
        let png = page_png(120, 180);
        let first = build_parallax_depth_from_bytes(&png).expect("first");
        let second = build_parallax_depth_from_bytes(&png).expect("second");
        assert_eq!(first.width, second.width);
        assert_eq!(first.height, second.height);
        assert_eq!(first.pixels, second.pixels);

        assert!(build_parallax_depth_from_bytes(b"not an image").is_err());
    }

    #[test]
    fn missing_depth_model_falls_back_to_heuristic() {
        let dir = std::env::temp_dir().join(format!(
            "mangaloader_depth_missing_{}",
            std::process::id()
        ));
        let _ = std::fs::remove_dir_all(&dir);
        let png = page_png(120, 180);
        assert!(build_model_depth_if_available(&dir.to_string_lossy(), &png).is_err());
        let fallback = build_parallax_depth_from_bytes(&png).expect("fallback");
        assert!(fallback.width > 0 && fallback.height > 0);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
