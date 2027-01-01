use anyhow::{Context, Result};
use once_cell::sync::Lazy;
use std::collections::HashMap;
use std::path::Path;
use std::sync::{Arc, Mutex};
use tract_onnx::prelude::*;

pub(crate) type TractPlan = Arc<RunnableModel<TypedFact, Box<dyn TypedOp>>>;

static PLANS: Lazy<Mutex<HashMap<(String, usize, usize), TractPlan>>> =
    Lazy::new(|| Mutex::new(HashMap::new()));

/// Loads an ONNX model with fixed input dimensions. The exported transformers
/// models use symbolic batch/height/width dims that tract cannot resolve from
/// shape hints alone, so value_info hints are ignored and the symbols are bound
/// explicitly before optimization. Plans are cached because loading a ViT takes
/// most of a second and the reader invokes them per page.
pub(crate) fn load_plan(model_path: &Path, height: usize, width: usize) -> Result<TractPlan> {
    let key = (model_path.to_string_lossy().to_string(), height, width);
    if let Some(plan) = PLANS
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .get(&key)
        .cloned()
    {
        return Ok(plan);
    }

    let mut graph = tract_onnx::onnx()
        .with_ignore_value_info(true)
        .model_for_path(model_path)
        .with_context(|| format!("Failed to load ONNX model {}", model_path.display()))?;

    let mut substitutions = HashMap::new();
    if let Some(symbol) = graph.symbols.get("batch_size") {
        substitutions.insert(symbol, TDim::Val(1));
    }
    if let Some(symbol) = graph.symbols.get("num_channels") {
        substitutions.insert(symbol, TDim::Val(3));
    }
    if let Some(symbol) = graph.symbols.get("height") {
        substitutions.insert(symbol, TDim::Val(height as i64));
    }
    if let Some(symbol) = graph.symbols.get("width") {
        substitutions.insert(symbol, TDim::Val(width as i64));
    }
    if !substitutions.is_empty() {
        graph.set_symbols(&substitutions)?;
    }

    let plan = graph
        .with_input_fact(0, f32::fact([1usize, 3, height, width]).into())?
        .into_optimized()?
        .into_runnable()?;
    PLANS
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .insert(key, plan.clone());
    Ok(plan)
}
