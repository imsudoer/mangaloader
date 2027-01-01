use crate::frb_generated::StreamSink;
use anyhow::{bail, Context, Result};
use futures_util::StreamExt;
use once_cell::sync::Lazy;
use sha2::{Digest, Sha256};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use tokio::io::AsyncWriteExt;

pub struct ModelSpec {
    pub id: String,
    pub purpose: String,
    pub url: String,
    pub size_bytes: i64,
    pub sha256: String,
    pub license: String,
}

pub struct ModelInfo {
    pub id: String,
    pub purpose: String,
    pub size_bytes: i64,
    pub installed: bool,
    pub installed_bytes: i64,
    pub license: String,
}

pub struct ModelDownloadProgress {
    pub model_id: String,
    pub downloaded_bytes: i64,
    pub total_bytes: i64,
    pub done: bool,
}

static CANCEL_FLAGS: Lazy<Mutex<HashMap<String, Arc<AtomicBool>>>> =
    Lazy::new(|| Mutex::new(HashMap::new()));

fn catalog() -> Vec<ModelSpec> {
    vec![
        ModelSpec {
            id: "depth".to_string(),
            purpose: "depth".to_string(),
            url: "https://huggingface.co/onnx-community/depth-anything-v2-small/resolve/4472b7362082ad9968fee890ca0f1e5aca36b93d/onnx/model_quantized.onnx".to_string(),
            size_bytes: 27_258_801,
            sha256: "fcf51f1b230362b28690bb9d1809bf0431f29cad20534e3f589bd7285547f20d".to_string(),
            license: "Apache-2.0".to_string(),
        },
    ]
}

fn find_spec(model_id: &str) -> Result<ModelSpec> {
    catalog()
        .into_iter()
        .find(|spec| spec.id == model_id)
        .with_context(|| format!("Unknown model: {}", model_id))
}

pub(crate) fn model_file_path(models_dir: &str, model_id: &str) -> Option<PathBuf> {
    let spec = catalog().into_iter().find(|spec| spec.id == model_id)?;
    Some(Path::new(models_dir).join(format!("{}.onnx", spec.id)))
}

pub fn list_models(models_dir: String) -> Vec<ModelInfo> {
    catalog()
        .into_iter()
        .map(|spec| {
            let path = Path::new(&models_dir).join(format!("{}.onnx", spec.id));
            let installed_bytes = std::fs::metadata(&path).map(|m| m.len() as i64).unwrap_or(0);
            let installed = installed_bytes == spec.size_bytes;
            ModelInfo {
                id: spec.id,
                purpose: spec.purpose,
                size_bytes: spec.size_bytes,
                installed,
                installed_bytes: if installed { installed_bytes } else { 0 },
                license: spec.license,
            }
        })
        .collect()
}

pub async fn download_model(
    models_dir: String,
    model_id: String,
    sink: StreamSink<ModelDownloadProgress>,
) -> Result<()> {
    let spec = find_spec(&model_id)?;
    let dir = Path::new(&models_dir);
    tokio::fs::create_dir_all(dir)
        .await
        .context("Failed to create models directory")?;
    let target = dir.join(format!("{}.onnx", spec.id));
    if let Ok(meta) = tokio::fs::metadata(&target).await {
        if meta.len() as i64 == spec.size_bytes {
            let _ = sink.add(ModelDownloadProgress {
                model_id: spec.id.clone(),
                downloaded_bytes: spec.size_bytes,
                total_bytes: spec.size_bytes,
                done: true,
            });
            return Ok(());
        }
    }

    let cancel = Arc::new(AtomicBool::new(false));
    CANCEL_FLAGS
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .insert(spec.id.clone(), cancel.clone());

    let tmp = dir.join(format!("{}.onnx.part", spec.id));
    let result = download_into(&spec, &tmp, &target, &cancel, &sink).await;

    CANCEL_FLAGS
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .remove(&spec.id);
    if result.is_err() {
        let _ = tokio::fs::remove_file(&tmp).await;
    }
    result
}

async fn download_into(
    spec: &ModelSpec,
    tmp: &Path,
    target: &Path,
    cancel: &Arc<AtomicBool>,
    sink: &StreamSink<ModelDownloadProgress>,
) -> Result<()> {
    let client = reqwest::Client::builder()
        .user_agent("MangaLoader")
        .build()
        .context("Failed to create HTTP client")?;
    let response = client
        .get(&spec.url)
        .send()
        .await
        .context("Failed to start model download")?
        .error_for_status()
        .context("Model server returned an error")?;
    let total = response.content_length().unwrap_or(spec.size_bytes as u64) as i64;
    let mut file = tokio::fs::File::create(tmp)
        .await
        .context("Failed to create model file")?;
    let mut hasher = Sha256::new();
    let mut downloaded = 0i64;
    let _ = sink.add(ModelDownloadProgress {
        model_id: spec.id.clone(),
        downloaded_bytes: 0,
        total_bytes: total,
        done: false,
    });

    let mut stream = response.bytes_stream();
    while let Some(chunk) = stream.next().await {
        if cancel.load(Ordering::SeqCst) {
            drop(file);
            bail!("cancelled");
        }
        let chunk = chunk.context("Model download interrupted")?;
        file.write_all(&chunk)
            .await
            .context("Failed to write model file")?;
        hasher.update(&chunk);
        downloaded += chunk.len() as i64;
        let _ = sink.add(ModelDownloadProgress {
            model_id: spec.id.clone(),
            downloaded_bytes: downloaded,
            total_bytes: total.max(spec.size_bytes),
            done: false,
        });
    }
    file.flush().await.context("Failed to flush model file")?;
    drop(file);
    if cancel.load(Ordering::SeqCst) {
        bail!("cancelled");
    }

    let digest = hasher.finalize();
    let mut hex = String::with_capacity(64);
    for byte in digest {
        use std::fmt::Write as _;
        let _ = write!(&mut hex, "{:02x}", byte);
    }
    if hex != spec.sha256 {
        bail!("Model checksum mismatch");
    }
    if downloaded != spec.size_bytes {
        bail!("Model size mismatch");
    }
    tokio::fs::rename(tmp, target)
        .await
        .context("Failed to finalize model file")?;
    let _ = sink.add(ModelDownloadProgress {
        model_id: spec.id.clone(),
        downloaded_bytes: spec.size_bytes,
        total_bytes: spec.size_bytes,
        done: true,
    });
    Ok(())
}

#[flutter_rust_bridge::frb(sync)]
pub fn cancel_model_download(model_id: String) {
    if let Some(flag) = CANCEL_FLAGS
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .get(&model_id)
    {
        flag.store(true, Ordering::SeqCst);
    }
}

#[flutter_rust_bridge::frb(sync)]
pub fn delete_model(models_dir: String, model_id: String) -> Result<()> {
    let spec = find_spec(&model_id)?;
    let dir = Path::new(&models_dir);
    let target = dir.join(format!("{}.onnx", spec.id));
    if target.exists() {
        std::fs::remove_file(&target)
            .with_context(|| format!("Failed to delete model file {}", target.display()))?;
    }
    let tmp = dir.join(format!("{}.onnx.part", spec.id));
    if tmp.exists() {
        let _ = std::fs::remove_file(tmp);
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn catalog_has_purpose_and_license_for_every_model() {
        for spec in catalog() {
            assert!(!spec.purpose.is_empty());
            assert!(!spec.license.is_empty());
            assert!(spec.size_bytes > 0);
            assert_eq!(spec.sha256.len(), 64);
        }
    }

    #[test]
    fn list_models_reports_missing_files_as_not_installed() {
        let dir = std::env::temp_dir().join(format!(
            "mangaloader_models_test_{}",
            std::process::id()
        ));
        let _ = std::fs::remove_dir_all(&dir);
        let models = list_models(dir.to_string_lossy().to_string());
        assert_eq!(models.len(), 1);
        assert!(models.iter().all(|m| !m.installed && m.installed_bytes == 0));
        let _ = std::fs::remove_dir_all(&dir);
    }
}
