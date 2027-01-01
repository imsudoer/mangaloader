use anyhow::{Context, Result};
use once_cell::sync::Lazy;
use reqwest::header::{HeaderMap, HeaderValue};
use reqwest::{Client, ClientBuilder};
use serde_json::Value;
use std::collections::HashMap;
use std::sync::Mutex;
use crate::api::models::{
    Chapter, ChapterPage, CommentItem, CommentsData, CommentVoteResult, ConstantItem, Genre, HomePageData, MangaConstants, MangaDetails,
    MangaCollectionItem, MangaCollectionDetails,
    MangaRelationItem, MangaSearchResult, MangaSimilarItem, Person, Tag, UserProfile, UserDetailedProfile,
    UserPrivacySettings, NotificationCountInfo
};

static COOKIES: Lazy<Mutex<Option<String>>> = Lazy::new(|| Mutex::new(None));
/// Laravel compares mutating requests against the URL-decoded `XSRF-TOKEN` cookie,
/// which is not a fixed value per account, so it is cached next to the header.
static XSRF_TOKEN: Lazy<Mutex<Option<String>>> = Lazy::new(|| Mutex::new(None));
static HTTP_CLIENT: Lazy<Client> = Lazy::new(|| {
    ClientBuilder::new()
        .timeout(std::time::Duration::from_secs(30))
        .build()
        .expect("Failed to build reqwest client")
});

#[flutter_rust_bridge::frb(sync)]
pub fn get_app_architecture() -> String {
    format!("{}-{}", std::env::consts::OS, std::env::consts::ARCH)
}

const HEADERS_API: &[(&str, &str)] = &[
    ("User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:154.0) Gecko/20100101 Firefox/154.0"),
    ("Accept", "*/*"),
    ("Accept-Language", "ru-RU,ru;q=0.9,en-US;q=0.8,en;q=0.7"),
    ("Site-Id", "1"),
    ("Content-Type", "application/json"),
    ("Client-Time-Zone", "Europe/Moscow"),
    // Without this Laravel answers an unauthenticated API call with a 302 to the
    // login page instead of a 401 JSON body, and the redirect target (the site
    // homepage payload) would be parsed as if it were the requested resource.
    ("X-Requested-With", "XMLHttpRequest"),
    ("Origin", "https://mangalib.org"),
    ("Referer", "https://mangalib.org/"),
    ("Sec-Fetch-Dest", "empty"),
    ("Sec-Fetch-Mode", "cors"),
    ("Sec-Fetch-Site", "cross-site"),
];

const HEADERS_IMG: &[(&str, &str)] = &[
    ("User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:154.0) Gecko/20100101 Firefox/154.0"),
    ("Accept", "image/avif,image/webp,image/png,image/svg+xml,image/*;q=0.8,*/*;q=0.5"),
    ("Referer", "https://mangalib.org/"),
    ("Sec-Fetch-Dest", "image"),
    ("Sec-Fetch-Mode", "no-cors"),
    ("Sec-Fetch-Site", "cross-site"),
];

const CDN_SERVERS: [&str; 5] = [
    "https://img3.cdnlibs.org",
    "https://img2.cdnlibs.org",
    "https://img4.cdnlibs.org",
    "https://img.cdnlibs.org",
    "https://img1.cdnlibs.org",
];

fn get_api_headers() -> HeaderMap {
    let mut headers = HeaderMap::new();
    for (k, v) in HEADERS_API {
        headers.insert(*k, HeaderValue::from_static(v));
    }
    if let Some(cookie) = COOKIES.lock().unwrap().as_ref() {
        if let Ok(hv) = HeaderValue::from_str(cookie) {
            headers.insert("Cookie", hv);
        }
    }
    headers
}

fn get_img_headers() -> HeaderMap {
    let mut headers = HeaderMap::new();
    for (k, v) in HEADERS_IMG {
        headers.insert(*k, HeaderValue::from_static(v));
    }
    headers
}

const XSRF_COOKIE_NAME: &str = "XSRF-TOKEN";
const SESSION_COOKIE_PREFIXES: [&str; 2] = ["mangalib_session", "remember_web_"];
const DDG_COOKIE_PREFIX: &str = "__ddg";
const LOGIN_REQUIRED_MSG: &str =
    "Требуется вход в MangaLib: сессия не найдена или истекла. Войдите заново.";

fn cookie_pair_from_export(entry: &Value) -> Option<(String, String)> {
    let name = entry.get("name")?.as_str()?.trim();
    let value = entry.get("value")?.as_str()?.trim();
    (!name.is_empty() && !value.is_empty()).then(|| (name.to_string(), value.to_string()))
}

/// Reads both supported cookie formats: a ready `a=b; c=d` header and the JSON
/// array produced by cookie-export browser extensions.
fn parse_cookie_pairs(raw: &str) -> Vec<(String, String)> {
    let trimmed = raw.trim();
    if trimmed.starts_with('[') {
        return match serde_json::from_str::<Value>(trimmed) {
            Ok(Value::Array(entries)) => entries.iter().filter_map(cookie_pair_from_export).collect(),
            _ => Vec::new(),
        };
    }

    trimmed
        .split(';')
        .filter_map(|chunk| {
            let (name, value) = chunk.split_once('=')?;
            let name = name.trim();
            let value = value.trim();
            (!name.is_empty() && !value.is_empty()).then(|| (name.to_string(), value.to_string()))
        })
        .collect()
}

/// Collapses duplicates (last value wins) and keeps the host-scoped cookies the
/// new input may not carry: DDoS-Guard issues `__ddg*` per host and the CSRF
/// token is only present in the export, so a partial paste must not drop them.
fn normalize_cookie_header(raw: &str, previous: Option<&str>) -> String {
    let mut pairs: Vec<(String, String)> = Vec::new();
    for (name, value) in parse_cookie_pairs(raw) {
        match pairs.iter_mut().find(|(existing, _)| existing == &name) {
            Some(slot) => slot.1 = value,
            None => pairs.push((name, value)),
        }
    }

    if let Some(previous) = previous {
        for (name, value) in parse_cookie_pairs(previous) {
            let carries_host_scope =
                name.starts_with(DDG_COOKIE_PREFIX) || name.eq_ignore_ascii_case(XSRF_COOKIE_NAME);
            if carries_host_scope && !pairs.iter().any(|(existing, _)| existing == &name) {
                pairs.push((name, value));
            }
        }
    }

    pairs
        .into_iter()
        .map(|(name, value)| format!("{}={}", name, value))
        .collect::<Vec<_>>()
        .join("; ")
}

fn extract_xsrf_token(header: &str) -> Option<String> {
    parse_cookie_pairs(header).into_iter().find_map(|(name, value)| {
        name.eq_ignore_ascii_case(XSRF_COOKIE_NAME).then(|| {
            urlencoding::decode(&value)
                .map(|decoded| decoded.into_owned())
                .unwrap_or(value)
        })
    })
}

fn stored_cookie_header() -> Option<String> {
    COOKIES.lock().unwrap_or_else(|poisoned| poisoned.into_inner()).clone()
}

fn stored_xsrf_token() -> Option<String> {
    XSRF_TOKEN.lock().unwrap_or_else(|poisoned| poisoned.into_inner()).clone()
}

fn has_session() -> bool {
    stored_cookie_header()
        .map(|header| {
            parse_cookie_pairs(&header).iter().any(|(name, _)| {
                SESSION_COOKIE_PREFIXES
                    .iter()
                    .any(|prefix| name.starts_with(prefix))
            })
        })
        .unwrap_or(false)
}

fn login_required_error(detail: &str) -> anyhow::Error {
    let detail = detail.trim();
    if detail.is_empty() {
        anyhow::anyhow!("{}", LOGIN_REQUIRED_MSG)
    } else {
        anyhow::anyhow!("{} ({})", LOGIN_REQUIRED_MSG, response_excerpt(detail))
    }
}

/// Server messages are nested under `data.toast` for handled API errors and
/// under `message` for framework-level failures. HTML pages (login/home) and
/// JSON payloads without a message yield an empty string so error text stays
/// readable instead of turning into markup.
fn api_message(body: &str) -> String {
    let trimmed = body.trim_start();
    if trimmed.starts_with('{') {
        if let Ok(value) = serde_json::from_str::<Value>(trimmed) {
            let message = value
                .get("data")
                .and_then(|data| data.get("toast"))
                .and_then(|toast| toast.get("message"))
                .or_else(|| value.get("message"))
                .and_then(|message| message.as_str());
            return message.unwrap_or("").to_string();
        }
    }
    if trimmed.starts_with('<') {
        return String::new();
    }
    response_excerpt(body)
}

fn redirected_away(requested: &str, final_url: &reqwest::Url) -> bool {
    let Ok(requested) = reqwest::Url::parse(requested) else {
        return false;
    };
    let same_host = requested.host_str() == final_url.host_str();
    let same_path = requested.path().trim_end_matches('/') == final_url.path().trim_end_matches('/');
    !(same_host && same_path)
}

fn is_html_response(headers: &HeaderMap) -> bool {
    headers
        .get(reqwest::header::CONTENT_TYPE)
        .and_then(|value| value.to_str().ok())
        .map(|value| value.to_ascii_lowercase().starts_with("text/html"))
        .unwrap_or(false)
}

fn api_status_error(status: reqwest::StatusCode, url: &str, body: &str) -> anyhow::Error {
    let message = api_message(body);
    let describe = |prefix: &str| -> anyhow::Error {
        if message.is_empty() {
            anyhow::anyhow!("{}{}", prefix, url)
        } else {
            anyhow::anyhow!("{}{}: {}", prefix, url, message)
        }
    };

    match status.as_u16() {
        401 | 419 => login_required_error(&message),
        403 => describe("Доступ запрещён (HTTP 403): "),
        404 => describe("Не найдено (HTTP 404): "),
        _ => describe(&format!("HTTP {} для ", status)),
    }
}

fn mutation_headers(action: &str) -> Result<HeaderMap> {
    if !has_session() {
        return Err(login_required_error(&format!("действие: {}", action)));
    }

    let mut headers = get_api_headers();
    let token = stored_xsrf_token().ok_or_else(|| {
        anyhow::anyhow!(
            "Не найден XSRF-TOKEN: перелогиньтесь в MangaLib, чтобы обновить CSRF-токен (действие: {})",
            action
        )
    })?;
    headers.insert(
        "X-XSRF-TOKEN",
        HeaderValue::from_str(&token).context("XSRF-TOKEN содержит недопустимые символы")?,
    );
    Ok(headers)
}

/// Sends a state-changing request and turns auth/CSRF failures into readable
/// errors instead of returning "false" for every possible cause.
async fn send_mutation(
    method: reqwest::Method,
    url: &str,
    payload: &Value,
    action: &str,
) -> Result<Value> {
    let headers = mutation_headers(action)?;
    let response = HTTP_CLIENT
        .request(method, url)
        .headers(headers)
        .json(payload)
        .send()
        .await
        .with_context(|| format!("Не удалось отправить запрос {} ({})", url, action))?;

    let status = response.status();
    let answer_url = response.url().clone();
    let body = response.text().await.unwrap_or_default();

    if redirected_away(url, &answer_url) {
        return Err(login_required_error(&api_message(&body)));
    }
    if status.is_success() {
        if body.trim().is_empty() {
            return Ok(Value::Null);
        }
        return serde_json::from_str::<Value>(&body)
            .with_context(|| format!("Некорректный JSON в ответе {}", url));
    }

    Err(api_status_error(status, url, &body))
}

const RETRY_BACKOFF_MS: [u64; 3] = [300, 900, 1800];
const JSON_CACHE_CAPACITY: usize = 64;
const ERROR_BODY_EXCERPT_CHARS: usize = 200;

struct CachedJson {
    etag: String,
    value: Value,
    last_used: u64,
}

struct JsonCache {
    entries: HashMap<String, CachedJson>,
    tick: u64,
}

/// Conditional-request cache for JSON GETs. The full request URL is the key, so the
/// query string (page, filters) is part of the identity and responses for different
/// catalog pages can never overwrite each other.
static JSON_CACHE: Lazy<Mutex<JsonCache>> = Lazy::new(|| {
    Mutex::new(JsonCache {
        entries: HashMap::new(),
        tick: 0,
    })
});

fn lock_json_cache() -> std::sync::MutexGuard<'static, JsonCache> {
    JSON_CACHE.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

fn cache_etag(url: &str) -> Option<String> {
    let mut cache = lock_json_cache();
    cache.tick += 1;
    let tick = cache.tick;
    let entry = cache.entries.get_mut(url)?;
    entry.last_used = tick;
    Some(entry.etag.clone())
}

fn cache_value(url: &str) -> Option<Value> {
    let mut cache = lock_json_cache();
    cache.tick += 1;
    let tick = cache.tick;
    let entry = cache.entries.get_mut(url)?;
    entry.last_used = tick;
    Some(entry.value.clone())
}

fn cache_store(url: &str, etag: &str, value: &Value) {
    let mut cache = lock_json_cache();
    cache.tick += 1;
    let tick = cache.tick;

    if !cache.entries.contains_key(url) {
        while cache.entries.len() >= JSON_CACHE_CAPACITY {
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
    }

    cache.entries.insert(
        url.to_string(),
        CachedJson {
            etag: etag.to_string(),
            value: value.clone(),
            last_used: tick,
        },
    );
}

fn is_retryable_status(status: reqwest::StatusCode) -> bool {
    status == reqwest::StatusCode::TOO_MANY_REQUESTS || status.is_server_error()
}

fn response_excerpt(body: &str) -> String {
    let condensed = body.split_whitespace().collect::<Vec<_>>().join(" ");
    condensed.chars().take(ERROR_BODY_EXCERPT_CHARS).collect()
}

async fn get_json(url: &str) -> Result<Value> {
    get_json_inner(url, false).await
}

async fn get_json_cached(url: &str) -> Result<Value> {
    get_json_inner(url, true).await
}

/// Single entry point for API GETs: retries transient failures (network errors, 429
/// and 5xx) with a fixed backoff ladder and, when enabled, revalidates the response
/// through If-None-Match so an unchanged payload costs no parse and no allocation.
async fn get_json_inner(url: &str, use_etag_cache: bool) -> Result<Value> {
    let mut retries = 0usize;
    let mut conditional = use_etag_cache;
    let mut allow_unconditional_fallback = true;

    loop {
        let mut request = HTTP_CLIENT.get(url).headers(get_api_headers());
        if conditional {
            if let Some(etag) = cache_etag(url) {
                if let Ok(header) = HeaderValue::from_str(&etag) {
                    request = request.header(reqwest::header::IF_NONE_MATCH, header);
                }
            }
        }

        match request.send().await {
            Ok(response) => {
                let status = response.status();
                let answer_url = response.url().clone();

                if status == reqwest::StatusCode::NOT_MODIFIED {
                    if let Some(value) = cache_value(url) {
                        return Ok(value);
                    }
                    if allow_unconditional_fallback {
                        // The entry was evicted while the request was in flight; ask
                        // for the full body instead of returning nothing.
                        allow_unconditional_fallback = false;
                        conditional = false;
                        continue;
                    }
                    anyhow::bail!("HTTP 304 for {} without a cached body", url);
                }

                // The client follows redirects, so an unauthenticated call surfaces
                // as a 200 carrying the login page or the homepage payload. The URL
                // is the only reliable signal that this is not the requested route.
                if redirected_away(url, &answer_url) {
                    let body = response.text().await.unwrap_or_default();
                    return Err(login_required_error(&api_message(&body)));
                }

                if status.is_success() {
                    if is_html_response(response.headers()) {
                        let body = response.text().await.unwrap_or_default();
                        return Err(login_required_error(&api_message(&body)));
                    }
                    let etag = response
                        .headers()
                        .get(reqwest::header::ETAG)
                        .and_then(|value| value.to_str().ok())
                        .map(|value| value.to_string());
                    let value = response
                        .json::<Value>()
                        .await
                        .context("Failed to parse API JSON response")?;
                    if use_etag_cache {
                        if let Some(etag) = etag {
                            cache_store(url, &etag, &value);
                        }
                    }
                    return Ok(value);
                }

                if retries < RETRY_BACKOFF_MS.len() && is_retryable_status(status) {
                    tokio::time::sleep(std::time::Duration::from_millis(RETRY_BACKOFF_MS[retries])).await;
                    retries += 1;
                    continue;
                }

                let body = response.text().await.unwrap_or_default();
                return Err(api_status_error(status, url, &body));
            }
            Err(error) => {
                if retries < RETRY_BACKOFF_MS.len() {
                    tokio::time::sleep(std::time::Duration::from_millis(RETRY_BACKOFF_MS[retries])).await;
                    retries += 1;
                    continue;
                }
                return Err(anyhow::Error::new(error).context(format!("Request failed for {}", url)));
            }
        }
    }
}

#[flutter_rust_bridge::frb(sync)]
pub fn set_cookies(cookies: String) {
    let previous = stored_cookie_header();
    let trimmed = cookies.trim();

    if trimmed.is_empty() {
        *COOKIES.lock().unwrap_or_else(|poisoned| poisoned.into_inner()) = None;
        *XSRF_TOKEN.lock().unwrap_or_else(|poisoned| poisoned.into_inner()) = None;
    } else {
        let header = normalize_cookie_header(trimmed, previous.as_deref());
        let token = extract_xsrf_token(&header);
        *COOKIES.lock().unwrap_or_else(|poisoned| poisoned.into_inner()) =
            (!header.is_empty()).then_some(header);
        *XSRF_TOKEN.lock().unwrap_or_else(|poisoned| poisoned.into_inner()) = token;
    }

    // Cached bodies can embed per-account fields (bookmark state, private flags), so
    // they must not survive an identity change.
    lock_json_cache().entries.clear();
}

/// The media API rotates the cover host and some of those hosts answer 403 for
/// networks the stable cover CDN still serves, so cover paths stay pinned to it.
fn normalize_cover_url(raw: &str) -> String {
    let value = raw.trim();
    if value.is_empty() {
        return String::new();
    }
    if value.starts_with('/') {
        return format!("https://cover.cdnlibs.org{}", value);
    }
    if let Some((_, rest)) = value.split_once("://") {
        let path_start = rest.find('/').unwrap_or(rest.len());
        let host = &rest[..path_start];
        if host.starts_with("cover.") && host != "cover.cdnlibs.org" {
            return format!("https://cover.cdnlibs.org{}", &rest[path_start..]);
        }
    }
    value.to_string()
}

fn parse_manga_item(item: &Value) -> MangaSearchResult {
    let cover_def = item.get("cover").and_then(|c| c.get("default")).and_then(|v| v.as_str()).unwrap_or("");
    let cover_thumb = item.get("cover").and_then(|c| c.get("thumbnail")).and_then(|v| v.as_str()).unwrap_or("");

    let cover_url = normalize_cover_url(cover_def);
    let cover_thumb_url = normalize_cover_url(cover_thumb);

    let id = item.get("id").and_then(|v| v.as_i64()).unwrap_or(0);
    let slug = item.get("slug").and_then(|v| v.as_str()).unwrap_or("");
    let mut slug_url = item.get("slug_url").and_then(|v| v.as_str()).unwrap_or("").to_string();
    if slug_url.is_empty() && id > 0 && !slug.is_empty() {
        slug_url = format!("{}--{}", id, slug);
    } else if slug_url.is_empty() && !slug.is_empty() {
        slug_url = slug.to_string();
    }

    let rating_average = item.get("rating")
        .and_then(|r| r.get("averageFormated").or_else(|| r.get("average")))
        .and_then(|v| {
            if let Some(s) = v.as_str() {
                if s != "0" && !s.is_empty() { Some(s.to_string()) } else { None }
            } else if let Some(n) = v.as_f64() {
                if n > 0.0 { Some(format!("{:.1}", n)) } else { None }
            } else {
                None
            }
        })
        .or_else(|| {
            item.get("rate_avg").and_then(|v| {
                if let Some(s) = v.as_str() {
                    if s != "0" && !s.is_empty() { Some(s.to_string()) } else { None }
                } else if let Some(n) = v.as_f64() {
                    if n > 0.0 { Some(format!("{:.1}", n)) } else { None }
                } else {
                    None
                }
            })
        })
        .unwrap_or_else(|| "0".to_string());

    let rating_votes = item.get("rating")
        .and_then(|r| r.get("votesFormated").or_else(|| r.get("votes")))
        .and_then(|v| {
            if let Some(s) = v.as_str() { Some(s.to_string()) }
            else if let Some(n) = v.as_i64() { Some(n.to_string()) }
            else { None }
        })
        .unwrap_or_else(|| "0".to_string());

    MangaSearchResult {
        id,
        name: item.get("name").and_then(|v| v.as_str()).unwrap_or("").to_string(),
        rus_name: item.get("rus_name").and_then(|v| v.as_str()).unwrap_or("").to_string(),
        eng_name: item.get("eng_name").and_then(|v| v.as_str()).unwrap_or("").to_string(),
        slug: slug.to_string(),
        slug_url,
        cover_url,
        cover_thumb_url,
        manga_type: item.get("type").and_then(|t| t.get("label")).and_then(|v| v.as_str()).unwrap_or("").to_string(),
        type_id: item.get("type").and_then(|t| t.get("id")).and_then(|v| v.as_i64()).unwrap_or(0),
        status: item.get("status").and_then(|s| s.get("label")).and_then(|v| v.as_str()).unwrap_or("").to_string(),
        status_id: item.get("status").and_then(|s| s.get("id")).and_then(|v| v.as_i64()).unwrap_or(0),
        age_restriction: item.get("ageRestriction").and_then(|a| a.get("label")).and_then(|v| v.as_str()).unwrap_or("").to_string(),
        rating_average,
        rating_votes,
        release_date: item.get("releaseDateString").or_else(|| item.get("releaseDate")).and_then(|v| v.as_str()).map(|s| s.to_string()),
    }
}

pub async fn search_manga(query: String) -> Result<Vec<MangaSearchResult>> {
    let url = format!(
        "https://api.cdnlibs.org/api/manga?fields[]=rate_avg&fields[]=rate&fields[]=releaseDate&q={}&site_id[]=1",
        urlencoding::encode(&query)
    );
    let res = HTTP_CLIENT.get(&url).headers(get_api_headers()).send().await?.json::<Value>().await?;
    
    let mut results = Vec::new();
    if let Some(data) = res.get("data").and_then(|d| d.as_array()) {
        for item in data {
            results.push(parse_manga_item(item));
        }
    }
    Ok(results)
}

pub async fn get_homepage() -> Result<HomePageData> {
    let res = get_json_cached("https://api.cdnlibs.org/api/").await?;
    
    let mut popular = Vec::new();
    let mut newest = Vec::new();
    let mut latest_updates = Vec::new();
    let mut top_views = Vec::new();
    
    if let Some(data) = res.get("data") {
        if let Some(pop_arr) = data.get("popular").and_then(|v| v.as_array()) {
            for item in pop_arr {
                popular.push(parse_manga_item(item));
            }
        }
        if let Some(new_arr) = data.get("newest").and_then(|v| v.as_array()) {
            for item in new_arr {
                newest.push(parse_manga_item(item));
            }
        }
        if let Some(upd_arr) = data.get("latest_updates").and_then(|v| v.as_array()) {
            for item in upd_arr {
                latest_updates.push(parse_manga_item(item));
            }
        }
        if let Some(views_items) = data.get("currently_views").and_then(|v| v.get("items")) {
            if let Some(obj) = views_items.as_object() {
                for (_k, arr) in obj {
                    if let Some(items) = arr.as_array() {
                        for it in items {
                            if let Some(media) = it.get("media") {
                                top_views.push(parse_manga_item(media));
                            }
                        }
                    }
                }
            }
        }
    }
    
    Ok(HomePageData {
        popular,
        newest,
        latest_updates,
        top_views,
    })
}

pub async fn get_top_views(time: String) -> Result<Vec<MangaSearchResult>> {
    let time_val = if time.is_empty() { "day" } else { time.as_str() };
    let url = format!("https://api.cdnlibs.org/api/media/top-views?time={}", time_val);
    let res = get_json(&url).await?;

    let mut results = Vec::new();
    if let Some(items) = res.get("data").and_then(|d| d.get("items")).and_then(|i| i.as_object()) {
        for (_k, arr) in items {
            if let Some(list) = arr.as_array() {
                for it in list {
                    if let Some(media) = it.get("media") {
                        results.push(parse_manga_item(media));
                    }
                }
            }
        }
    }
    Ok(results)
}

pub async fn get_latest_updates(page: i64) -> Result<Vec<MangaSearchResult>> {
    let p = if page < 1 { 1 } else { page };
    let url = format!("https://api.cdnlibs.org/api/latest-updates?page={}", p);
    let res = get_json(&url).await?;

    let mut results = Vec::new();
    if let Some(data) = res.get("data").and_then(|d| d.as_array()) {
        for item in data {
            results.push(parse_manga_item(item));
        }
    }
    Ok(results)
}

static CACHED_CONSTANTS: Lazy<tokio::sync::RwLock<Option<MangaConstants>>> = Lazy::new(|| tokio::sync::RwLock::new(None));

pub async fn get_catalog(
    page: i64,
    sort_by: String,
    type_ids: Vec<i64>,
    status_ids: Vec<i64>,
    genre_ids: Vec<i64>,
    excluded_genre_ids: Vec<i64>,
    tag_ids: Vec<i64>,
    excluded_tag_ids: Vec<i64>,
    age_ids: Vec<i64>,
    format_ids: Vec<i64>,
    scanlate_ids: Vec<i64>,
) -> Result<Vec<MangaSearchResult>> {
    let p = if page < 1 { 1 } else { page };
    let normalized_sort = match sort_by.as_str() {
        "popular" | "popularity" | "views" => "views",
        "rate_avg" | "rating" => "rate_avg",
        "created_at" | "newest" | "updates" => "created_at",
        "chap_count" | "chapters" => "chap_count",
        "releaseDate" | "year" => "releaseDate",
        "name" | "alphabet" => "name",
        _ => "views",
    };

    let mut url = format!(
        "https://api.cdnlibs.org/api/manga?fields[]=rate&fields[]=rate_avg&fields[]=userBookmark&site_id[]=1&page={}&sort_by={}",
        p, normalized_sort
    );

    for tid in type_ids {
        if tid > 0 {
            url.push_str(&format!("&types[]={}", tid));
        }
    }
    for sid in status_ids {
        if sid > 0 {
            url.push_str(&format!("&status[]={}", sid));
        }
    }
    for gid in genre_ids {
        if gid > 0 {
            url.push_str(&format!("&genres[]={}", gid));
        }
    }
    for egid in excluded_genre_ids {
        if egid > 0 {
            url.push_str(&format!("&genres_exclude[]={}", egid));
        }
    }
    for tag_id in tag_ids {
        if tag_id > 0 {
            url.push_str(&format!("&tags[]={}", tag_id));
        }
    }
    for etid in excluded_tag_ids {
        if etid > 0 {
            url.push_str(&format!("&tags_exclude[]={}", etid));
        }
    }
    for age_id in age_ids {
        if age_id > 0 {
            url.push_str(&format!("&age_restriction[]={}", age_id));
        }
    }
    for format_id in format_ids {
        if format_id > 0 {
            url.push_str(&format!("&format[]={}", format_id));
        }
    }
    for scanlate_id in scanlate_ids {
        if scanlate_id > 0 {
            url.push_str(&format!("&scanlate_status[]={}", scanlate_id));
        }
    }

    let res = get_json_cached(&url).await?;

    let mut results = Vec::new();
    if let Some(data) = res.get("data").and_then(|d| d.as_array()) {
        for item in data {
            results.push(parse_manga_item(item));
        }
    }
    Ok(results)
}

pub async fn get_constants() -> Result<MangaConstants> {
    {
        let cached = CACHED_CONSTANTS.read().await;
        if let Some(c) = cached.as_ref() {
            return Ok(c.clone());
        }
    }

    let url = "https://api.cdnlibs.org/api/constants?fields[]=genres&fields[]=tags&fields[]=types&fields[]=scanlateStatus&fields[]=status&fields[]=format&fields[]=ageRestriction";
    let res = get_json_cached(url).await?;
    let data = res.get("data").context("Missing data in constants")?;

    let parse_items = |key: &str| -> Vec<ConstantItem> {
        data.get(key).and_then(|v| v.as_array()).map(|arr| {
            arr.iter().filter_map(|i| {
                let id = i.get("id").and_then(|v| v.as_i64())?;
                let name = i.get("name")
                    .or_else(|| i.get("label"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                if !name.is_empty() && id > 0 {
                    Some(ConstantItem { id, name })
                } else {
                    None
                }
            }).collect()
        }).unwrap_or_default()
    };

    let constants = MangaConstants {
        types: parse_items("types"),
        statuses: parse_items("status"),
        scanlate_statuses: parse_items("scanlateStatus"),
        age_restrictions: parse_items("ageRestriction"),
        formats: parse_items("format"),
        genres: parse_items("genres"),
        tags: parse_items("tags"),
    };

    let mut lock = CACHED_CONSTANTS.write().await;
    *lock = Some(constants.clone());

    Ok(constants)
}

fn extract_text_from_tiptap(content: &Value) -> String {
    let mut result = String::new();
    if let Some(arr) = content.as_array() {
        for node in arr {
            if let Some(node_type) = node.get("type").and_then(|v| v.as_str()) {
                if node_type == "text" {
                    if let Some(text) = node.get("text").and_then(|v| v.as_str()) {
                        result.push_str(text);
                    }
                } else if node_type == "paragraph" {
                    if let Some(inner) = node.get("content") {
                        result.push_str(&extract_text_from_tiptap(inner));
                        result.push('\n');
                    }
                } else if let Some(inner) = node.get("content") {
                    result.push_str(&extract_text_from_tiptap(inner));
                }
            }
        }
    }
    result.trim().to_string()
}

pub async fn get_manga_details(slug_url: String) -> Result<MangaDetails> {
    let url = format!(
        "https://api.cdnlibs.org/api/manga/{}?fields[]=summary&fields[]=genres&fields[]=tags&fields[]=authors&fields[]=artists&fields[]=views&fields[]=releaseDate&fields[]=rate_avg&fields[]=rate&fields[]=chap_count&fields[]=status_id&fields[]=format&fields[]=publisher&fields[]=eng_name&fields[]=otherNames&fields[]=background",
        slug_url
    );
    let res = get_json_cached(&url).await?;
    let data = res.get("data").context("Missing data field in API response")?;

    let summary = if let Some(summary_obj) = data.get("summary").and_then(|s| s.get("content")) {
        extract_text_from_tiptap(summary_obj)
    } else {
        String::new()
    };

    let parse_list = |key: &str| -> Vec<Genre> {
        data.get(key).and_then(|v| v.as_array()).map(|arr| {
            arr.iter().map(|i| Genre {
                id: i.get("id").and_then(|v| v.as_i64()).unwrap_or(0),
                name: i.get("name").and_then(|v| v.as_str()).unwrap_or("").to_string(),
            }).collect()
        }).unwrap_or_default()
    };

    let parse_people = |key: &str| -> Vec<Person> {
        data.get(key).and_then(|v| v.as_array()).map(|arr| {
            arr.iter().map(|i| Person {
                id: i.get("id").and_then(|v| v.as_i64()).unwrap_or(0),
                name: i.get("name").and_then(|v| v.as_str()).unwrap_or("").to_string(),
                slug: i.get("slug").and_then(|v| v.as_str()).unwrap_or("").to_string(),
            }).collect()
        }).unwrap_or_default()
    };

    let genres = parse_list("genres");
    let tags = data.get("tags").and_then(|v| v.as_array()).map(|arr| {
        arr.iter().map(|i| Tag {
            id: i.get("id").and_then(|v| v.as_i64()).unwrap_or(0),
            name: i.get("name").and_then(|v| v.as_str()).unwrap_or("").to_string(),
        }).collect()
    }).unwrap_or_default();

    let authors = parse_people("authors");
    let artists = parse_people("artists");

    let format_labels: Vec<String> = data.get("format").and_then(|v| v.as_array()).map(|arr| {
        arr.iter().filter_map(|i| i.get("name").and_then(|v| v.as_str()).map(|s| s.to_string())).collect()
    }).unwrap_or_default();

    let details = MangaDetails {
        id: data.get("id").and_then(|v| v.as_i64()).unwrap_or(0),
        name: data.get("name").and_then(|v| v.as_str()).unwrap_or("").to_string(),
        rus_name: data.get("rus_name").and_then(|v| v.as_str()).unwrap_or("").to_string(),
        eng_name: data.get("eng_name").and_then(|v| v.as_str()).unwrap_or("").to_string(),
        slug: data.get("slug").and_then(|v| v.as_str()).unwrap_or("").to_string(),
        slug_url: data.get("slug_url").and_then(|v| v.as_str()).unwrap_or("").to_string(),
        cover_url: normalize_cover_url(
            data.get("cover").and_then(|c| c.get("default")).and_then(|v| v.as_str()).unwrap_or(""),
        ),
        cover_thumb_url: normalize_cover_url(
            data.get("cover").and_then(|c| c.get("thumbnail")).and_then(|v| v.as_str()).unwrap_or(""),
        ),
        manga_type: data.get("type").and_then(|t| t.get("label")).and_then(|v| v.as_str()).unwrap_or("").to_string(),
        type_id: data.get("type").and_then(|t| t.get("id")).and_then(|v| v.as_i64()).unwrap_or(0),
        status: data.get("status").and_then(|s| s.get("label")).and_then(|v| v.as_str()).unwrap_or("").to_string(),
        status_id: data.get("status").and_then(|s| s.get("id")).and_then(|v| v.as_i64()).unwrap_or(0),
        age_restriction: data.get("ageRestriction").and_then(|a| a.get("label")).and_then(|v| v.as_str()).unwrap_or("").to_string(),
        rating_average: data.get("rating").and_then(|r| r.get("average")).and_then(|v| v.as_str()).unwrap_or("0").to_string(),
        rating_votes: data.get("rating").and_then(|r| r.get("votesFormated")).and_then(|v| v.as_str()).unwrap_or("0").to_string(),
        release_date: data.get("releaseDate").and_then(|v| v.as_str()).map(|s| s.to_string()),
        summary,
        genres,
        tags,
        authors,
        artists,
        views_total: data.get("views").and_then(|v| v.get("total")).and_then(|v| v.as_str().map(|s| s.to_string()).or_else(|| v.as_i64().map(|n| n.to_string()))).unwrap_or("0".to_string()),
        views_formatted: data.get("views").and_then(|v| v.get("formated")).and_then(|v| v.as_str()).unwrap_or("0").to_string(),
        chapters_count: data.get("items_count").and_then(|i| i.get("uploaded")).and_then(|v| v.as_i64()).unwrap_or(0),
        format_labels,
        publisher_name: data.get("publisher").and_then(|p| {
            if let Some(arr) = p.as_array() {
                let names: Vec<&str> = arr.iter().filter_map(|x| x.get("name").and_then(|n| n.as_str())).collect();
                if !names.is_empty() {
                    Some(names.join(", "))
                } else {
                    None
                }
            } else if let Some(obj) = p.as_object() {
                obj.get("name").and_then(|n| n.as_str()).map(|s| s.to_string())
            } else {
                None
            }
        }),
    };

    let _ = crate::api::storage::save_manga(details.clone()).await;
    Ok(details)
}

fn json_value_text(value: Option<&Value>) -> String {
    match value {
        Some(Value::String(text)) => text.trim().to_string(),
        Some(Value::Number(number)) => number.to_string(),
        _ => String::new(),
    }
}

fn parse_chapters_response(res: &Value) -> Vec<Chapter> {
    let data = res
        .get("data")
        .and_then(|value| value.as_array())
        .or_else(|| {
            res.get("data")
                .and_then(|data| data.get("chapters"))
                .and_then(|value| value.as_array())
        });
    let Some(data) = data else {
        return Vec::new();
    };

    let mut chapters = Vec::new();
    for (position, c) in data.iter().enumerate() {
        let is_paid = c
            .get("restricted_view")
            .or_else(|| {
                c.get("branches")
                    .and_then(|b| b.as_array())
                    .and_then(|arr| arr.first())
                    .and_then(|b| b.get("restricted_view"))
            })
            .map(|rv| !rv.get("is_open").and_then(|v| v.as_bool()).unwrap_or(true))
            .unwrap_or(false);
        let index = c
            .get("index")
            .and_then(|v| v.as_i64())
            .or_else(|| c.get("item_number").and_then(|v| v.as_i64()))
            .unwrap_or((position + 1) as i64);
        chapters.push(Chapter {
            id: c.get("id").and_then(|v| v.as_i64()).unwrap_or(0),
            index,
            volume: json_value_text(c.get("volume")),
            number: json_value_text(c.get("number")),
            name: c
                .get("name")
                .and_then(|v| v.as_str())
                .map(|s| s.to_string()),
            branch_id: c
                .get("branches")
                .and_then(|b| b.as_array())
                .and_then(|arr| arr.first())
                .and_then(|b| b.get("branch_id"))
                .and_then(|v| v.as_i64()),
            branches_count: c.get("branches_count").and_then(|v| v.as_i64()).unwrap_or(1),
            is_paid,
        });
    }

    // The API returns chapters in reading order. Its index is authoritative:
    // volume/number are not monotonic on every title (specials, renumbered
    // volumes, cross-volume chapter numbering), and re-sorting by them can
    // move later chapters before the current one.
    chapters.sort_by_key(|chapter| chapter.index);
    chapters
}

pub async fn get_chapters(slug_url: String) -> Result<Vec<Chapter>> {
    let url = format!("https://api.cdnlibs.org/api/manga/{}/chapters", slug_url);
    let res = get_json_cached(&url).await?;
    Ok(parse_chapters_response(&res))
}


pub async fn get_chapter_pages(slug_url: String, volume: String, number: String, branch_id: Option<i64>) -> Result<Vec<ChapterPage>> {
    let mut url = format!("https://api.cdnlibs.org/api/manga/{}/chapter?number={}&volume={}", slug_url, number, volume);
    if let Some(bid) = branch_id {
        url = format!("{}&branch_id={}", url, bid);
    }
    let res = get_json(&url).await?;
    
    // Check if the chapter is restricted / paid / early access
    if let Some(rv) = res.get("data").and_then(|d| d.get("restricted_view")) {
        if rv.get("is_open").and_then(|v| v.as_bool()) == Some(false) {
            let exp = rv.get("expired_at").and_then(|v| v.as_str()).unwrap_or("");
            if !exp.is_empty() {
                anyhow::bail!("Глава заблокирована (ранний доступ на MangaLib)");
            } else {
                anyhow::bail!("Глава заблокирована (платный доступ на MangaLib)");
            }
        }
    }
    
    // Try multiple paths to find pages
    let pages_arr = res.get("data")
        .and_then(|d| {
            // Try direct: data.pages
            d.get("pages").and_then(|p| p.as_array())
                // Try: data.chapter.pages
                .or_else(|| d.get("chapter").and_then(|c| c.get("pages")).and_then(|p| p.as_array()))
        })
        .ok_or_else(|| {
            let preview = serde_json::to_string(&res).unwrap_or_default();
            let truncated = if preview.len() > 300 { &preview[..300] } else { &preview };
            anyhow::anyhow!("Страницы главы не найдены в ответе API. {}", truncated)
        })?;

    let mut pages = Vec::new();
    for p in pages_arr {
        let page_url = p.get("url").and_then(|v| v.as_str()).unwrap_or_default().to_string();
        if page_url.is_empty() {
            continue;
        }
        pages.push(ChapterPage {
            url: page_url,
            width: p.get("width").and_then(|v| v.as_i64()),
            height: p.get("height").and_then(|v| v.as_i64()),
        });
    }
    Ok(pages)
}

pub async fn find_working_cdn(test_page_url: String) -> Result<String> {
    let clean_url = if test_page_url.starts_with("//manga") {
        test_page_url.replacen("//manga", "/manga", 1)
    } else if test_page_url.starts_with("//") {
        test_page_url.replacen("//", "/", 1)
    } else if !test_page_url.starts_with('/') {
        format!("/{}", test_page_url)
    } else {
        test_page_url.clone()
    };

    let client = ClientBuilder::new()
        .timeout(std::time::Duration::from_secs(5))
        .build()
        .unwrap_or_else(|_| HTTP_CLIENT.clone());

    for cdn in CDN_SERVERS.iter() {
        let full_url = format!("{}{}", cdn, clean_url);
        if let Ok(res) = client.get(&full_url).headers(get_img_headers()).send().await {
            if res.status().is_success() {
                return Ok(cdn.to_string());
            }
        }
    }
    // Fallback to primary working server
    Ok("https://img3.cdnlibs.org".to_string())
}

pub async fn download_image(url: String) -> Result<Vec<u8>> {
    let mut last_err = anyhow::anyhow!("Failed to download image from {}", url);
    for _ in 0..3 {
        match HTTP_CLIENT.get(&url).headers(get_img_headers()).send().await {
            Ok(res) => {
                if res.status().is_success() {
                    let bytes = res.bytes().await?;
                    if !bytes.is_empty() {
                        return Ok(bytes.to_vec());
                    }
                } else {
                    last_err = anyhow::anyhow!("HTTP status {} for {}", res.status(), url);
                }
            }
            Err(e) => {
                last_err = anyhow::anyhow!("Request error for {}: {}", url, e);
                tokio::time::sleep(tokio::time::Duration::from_millis(500)).await;
            }
        }
    }
    Err(last_err)
}

#[flutter_rust_bridge::frb(sync)]
pub fn parse_manga_url(url: String) -> Option<String> {
    if let Some(idx) = url.find("/ru/manga/") {
        let remainder = &url[idx + "/ru/manga/".len()..];
        return Some(remainder.split('/').next().unwrap_or(remainder).to_string());
    }
    if let Some(idx) = url.find("/ru/") {
        let remainder = &url[idx + "/ru/".len()..];
        let slug = remainder.split('/').next().unwrap_or(remainder);
        if !slug.is_empty() {
            return Some(slug.to_string());
        }
    }
    None
}

pub async fn get_comments(relation_type: String, relation_id: i64, page: i64, sort: String) -> Result<CommentsData> {
    let p = if page < 1 { 1 } else { page };
    // The public list endpoint filters by post_type/post_id. relation_type is only
    // the name used inside comment objects, and sending it as a filter is ignored:
    // the server then answers with the site-wide latest comments instead.
    let post_type = if relation_type == "media" {
        "manga".to_string()
    } else {
        relation_type
    };
    let (sort_by, sort_type) = if sort == "new" {
        ("id", "desc")
    } else {
        ("votes_up", "desc")
    };
    let url = format!(
        "https://api.cdnlibs.org/api/comments?post_type={}&post_id={}&sort_by={}&sort_type={}&page={}",
        post_type, relation_id, sort_by, sort_type, p
    );
    let res = HTTP_CLIENT
        .get(&url)
        .headers(get_api_headers())
        .send()
        .await
        .context("Failed to send request for comments")?;

    if !res.status().is_success() {
        anyhow::bail!("Failed to get comments: HTTP {}", res.status());
    }

    let json: Value = res.json().await.context("Failed to parse comments JSON")?;

    let parse_item = |c: &Value| -> Option<CommentItem> {
        let id = c["id"].as_i64()?;
        let raw_comment = c["comment"].as_str().unwrap_or("");
        let clean_text = raw_comment
            .replace("<p>", "")
            .replace("</p>", "\n")
            .replace("<br>", "\n")
            .replace("<br/>", "\n")
            .replace("&quot;", "\"")
            .replace("&amp;", "&")
            .replace("&lt;", "<")
            .replace("&gt;", ">")
            .trim()
            .to_string();

        let user = &c["user"];
        let user_id = user["id"].as_i64().unwrap_or(0);
        let username = user["username"].as_str().unwrap_or("Аноним").to_string();
        let user_avatar = user["avatar"]["url"].as_str().unwrap_or("").to_string();

        let votes = &c["votes"];
        let votes_up = votes["up"].as_i64().unwrap_or(0);
        let votes_down = votes["down"].as_i64().unwrap_or(0);
        let user_vote = votes["user"].as_i64();

        let created_at = c["created_at"].as_str().unwrap_or("").to_string();
        let root_id = c["root_id"].as_i64();
        let parent_comment = c["parent_comment"].as_i64();
        let comment_level = c["comment_level"].as_i64().unwrap_or(0);
        let post_page = c["post_page"].as_i64();

        Some(CommentItem {
            id,
            user_id,
            root_id,
            parent_comment,
            comment_level,
            post_page,
            text: clean_text,
            created_at,
            username,
            user_avatar,
            votes_up,
            votes_down,
            user_vote,
        })
    };

    let mut root_comments = Vec::new();
    let mut reply_comments = Vec::new();

    if let Some(root_arr) = json["data"]["root"].as_array() {
        for c in root_arr {
            if let Some(item) = parse_item(c) {
                root_comments.push(item);
            }
        }
    }

    if let Some(reply_arr) = json["data"]["replies"].as_array() {
        for c in reply_arr {
            if let Some(item) = parse_item(c) {
                reply_comments.push(item);
            }
        }
    }

    let has_next_page = json["links"]["next"].as_str().is_some() || json["meta"]["has_next_page"].as_bool().unwrap_or(false);
    let current_page = json["meta"]["current_page"].as_i64().or_else(|| json["meta"]["page"].as_i64()).unwrap_or(p);

    Ok(CommentsData {
        root: root_comments,
        replies: reply_comments,
        has_next_page,
        page: current_page,
    })
}

pub async fn get_manga_comments(manga_id: i64, page: i64) -> Result<CommentsData> {
    get_comments("media".to_string(), manga_id, page, "votes".to_string()).await
}

pub async fn vote_comment(comment_id: i64, vote: i64) -> Result<CommentVoteResult> {
    let url = format!("https://api.cdnlibs.org/api/comments/{}/vote", comment_id);
    let payload = serde_json::json!({
        "vote": vote
    });

    let json = send_mutation(
        reqwest::Method::POST,
        &url,
        &payload,
        "голосование за комментарий",
    )
    .await?;

    let votes = &json["data"]["votes"];
    Ok(CommentVoteResult {
        success: true,
        votes_up: votes["up"].as_i64().unwrap_or(0),
        votes_down: votes["down"].as_i64().unwrap_or(0),
        user_vote: votes["user"].as_i64().or(Some(vote)),
    })
}

pub async fn add_comment(relation_type: String, relation_id: i64, comment: String, parent_id: Option<i64>) -> Result<CommentItem> {
    let url = "https://api.cdnlibs.org/api/comments";
    let post_type = if relation_type == "media" {
        "manga".to_string()
    } else {
        relation_type
    };
    let mut payload = serde_json::json!({
        "post_type": post_type,
        "post_id": relation_id,
        "comment": comment
    });
    if let Some(pid) = parent_id {
        payload["parent_comment"] = serde_json::json!(pid);
    }

    let json = send_mutation(
        reqwest::Method::POST,
        url,
        &payload,
        "отправка комментария",
    )
    .await?;

    let data = &json["data"];
    let id = data["id"].as_i64().context("Missing comment ID")?;
    let clean_text = data["comment"].as_str().unwrap_or(&comment).to_string();
    let user_id = data["user"]["id"].as_i64().unwrap_or(0);
    let username = data["user"]["username"].as_str().unwrap_or("Вы").to_string();
    let user_avatar = data["user"]["avatar"]["url"].as_str().unwrap_or("").to_string();
    let created_at = data["created_at"].as_str().unwrap_or("Только что").to_string();

    Ok(CommentItem {
        id,
        user_id,
        root_id: data["root_id"].as_i64(),
        parent_comment: parent_id,
        comment_level: data["comment_level"].as_i64().unwrap_or(0),
        post_page: data["post_page"].as_i64(),
        text: clean_text,
        created_at,
        username,
        user_avatar,
        votes_up: 0,
        votes_down: 0,
        user_vote: None,
    })
}

pub async fn get_collections(page: i64, _sort_by: String) -> Result<Vec<MangaCollectionItem>> {
    let p = if page < 1 { 1 } else { page };
    let url = format!("https://api.cdnlibs.org/api/collections?site_id[]=1&page={}", p);
    let res = get_json(&url).await?;
    let mut results = Vec::new();
    if let Some(arr) = res.get("data").and_then(|d| d.as_array()) {
        for c in arr {
            let id = c.get("id").and_then(|v| v.as_i64()).unwrap_or(0);
            if id == 0 { continue; }
            let name = c.get("name").and_then(|v| v.as_str()).unwrap_or("").to_string();
            let description = c.get("description")
                .map(|d| {
                    if let Some(content) = d.get("content") {
                        extract_text_from_tiptap(content)
                    } else if let Some(s) = d.as_str() {
                        s.to_string()
                    } else {
                        String::new()
                    }
                })
                .unwrap_or_default();
            let type_name = c.get("type").and_then(|v| v.as_str()).unwrap_or("titles").to_string();
            let views = c.get("views").and_then(|v| v.as_i64()).unwrap_or(0);
            let favorites_count = c.get("favorites_count").and_then(|v| v.as_i64()).unwrap_or(0);
            let items_count = c.get("items_count").and_then(|v| v.as_i64()).unwrap_or(0);
            let comments_count = c.get("comments_count").and_then(|v| v.as_i64()).unwrap_or(0);
            let votes_up = c.get("votes").and_then(|v| v.get("up")).and_then(|v| v.as_i64()).unwrap_or(0);
            let votes_down = c.get("votes").and_then(|v| v.get("down")).and_then(|v| v.as_i64()).unwrap_or(0);
            let cover_url = c
                .get("cover")
                .and_then(|v| v.get("default"))
                .or_else(|| c.get("cover_url"))
                .and_then(|v| v.as_str())
                .map(normalize_cover_url);
            let user_id = c.get("user_id").and_then(|v| v.as_i64()).unwrap_or(0);
            let username = c.get("user").and_then(|v| v.get("username")).and_then(|v| v.as_str()).unwrap_or("").to_string();
            let user_avatar = c.get("user").and_then(|v| v.get("avatar")).and_then(|v| v.get("url")).and_then(|v| v.as_str()).unwrap_or("").to_string();
            let created_at = c.get("created_at").and_then(|v| v.as_str()).unwrap_or("").to_string();

            results.push(MangaCollectionItem {
                id,
                name,
                description,
                type_name,
                views,
                favorites_count,
                items_count,
                comments_count,
                votes_up,
                votes_down,
                cover_url,
                user_id,
                username,
                user_avatar,
                created_at,
            });
        }
    }
    Ok(results)
}

pub async fn get_collection_details(collection_id: i64) -> Result<MangaCollectionDetails> {
    let url = format!("https://api.cdnlibs.org/api/collections/{}", collection_id);
    let res = get_json(&url).await?;
    let data = res.get("data").context("Missing data in collection response")?;

    let id = data.get("id").and_then(|v| v.as_i64()).unwrap_or(collection_id);
    let name = data.get("name").and_then(|v| v.as_str()).unwrap_or("").to_string();
    let description = data.get("description")
        .map(|d| {
            if let Some(content) = d.get("content") {
                extract_text_from_tiptap(content)
            } else if let Some(s) = d.as_str() {
                s.to_string()
            } else {
                String::new()
            }
        })
        .unwrap_or_default();
    let views = data.get("views").and_then(|v| v.as_i64()).unwrap_or(0);
    let favorites_count = data.get("favorites_count").and_then(|v| v.as_i64()).unwrap_or(0);
    let items_count = data.get("items_count").and_then(|v| v.as_i64()).unwrap_or(0);
    let comments_count = data.get("comments_count").and_then(|v| v.as_i64()).unwrap_or(0);
    let user_id = data.get("user_id").and_then(|v| v.as_i64()).unwrap_or(0);
    let username = data.get("user").and_then(|v| v.get("username")).and_then(|v| v.as_str()).unwrap_or("").to_string();
    let user_avatar = data.get("user").and_then(|v| v.get("avatar")).and_then(|v| v.get("url")).and_then(|v| v.as_str()).unwrap_or("").to_string();
    let created_at = data.get("created_at").and_then(|v| v.as_str()).unwrap_or("").to_string();

    let mut items = Vec::new();
    if let Some(arr) = data.get("items").or_else(|| data.get("manga")).and_then(|v| v.as_array()) {
        for m in arr {
            let media = m.get("media").unwrap_or(m);
            items.push(parse_manga_item(media));
        }
    }

    Ok(MangaCollectionDetails {
        id,
        name,
        description,
        views,
        favorites_count,
        items_count,
        comments_count,
        user_id,
        username,
        user_avatar,
        created_at,
        items,
    })
}

pub async fn get_manga_relations(slug_url: String) -> Result<Vec<MangaRelationItem>> {
    let url = format!("https://api.cdnlibs.org/api/manga/{}/relations", slug_url);
    let res = HTTP_CLIENT
        .get(&url)
        .headers(get_api_headers())
        .send()
        .await
        .context("Failed to get relations")?;

    if !res.status().is_success() {
        return Ok(Vec::new());
    }

    let json: Value = res.json().await.unwrap_or(Value::Null);
    let mut relations = Vec::new();

    if let Some(arr) = json.get("data").and_then(|d| d.as_array()) {
        for item in arr {
            let rel_title = item.get("related_type")
                .and_then(|rt| rt.get("label"))
                .and_then(|l| l.as_str())
                .unwrap_or("Связанное")
                .to_string();

            if let Some(media) = item.get("media") {
                // Relations can point at anime entries (model = "anime"). They live
                // under a different API route, so the manga route 404s; the anime
                // adaptation block covers them instead.
                let model = media
                    .get("model")
                    .and_then(|m| m.as_str())
                    .unwrap_or("manga");
                if model == "anime" {
                    continue;
                }
                let manga = parse_manga_item(media);
                relations.push(MangaRelationItem {
                    relation_title: rel_title,
                    manga,
                });
            }
        }
    }

    Ok(relations)
}

pub async fn get_manga_similar(slug_url: String) -> Result<Vec<MangaSimilarItem>> {
    let url = format!("https://api.cdnlibs.org/api/manga/{}/similar", slug_url);
    let res = HTTP_CLIENT
        .get(&url)
        .headers(get_api_headers())
        .send()
        .await
        .context("Failed to get similar manga")?;

    if !res.status().is_success() {
        return Ok(Vec::new());
    }

    let json: Value = res.json().await.unwrap_or(Value::Null);
    let mut similar_items = Vec::new();

    if let Some(arr) = json.get("data").and_then(|d| d.as_array()) {
        for item in arr {
            let reason = item.get("similar")
                .and_then(|s| s.as_str())
                .unwrap_or("Похожее")
                .to_string();

            let votes_up = item.get("votes").and_then(|v| v.get("up")).and_then(|u| u.as_i64()).unwrap_or(0);
            let votes_down = item.get("votes").and_then(|v| v.get("down")).and_then(|d| d.as_i64()).unwrap_or(0);

            if let Some(media) = item.get("media") {
                let manga = parse_manga_item(media);
                similar_items.push(MangaSimilarItem {
                    reason,
                    votes_up,
                    votes_down,
                    manga,
                });
            }
        }
    }

    Ok(similar_items)
}

pub async fn search_users(query: String) -> Result<Vec<UserProfile>> {
    // The API rejects queries shorter than two characters (HTTP 422), which is not
    // an error worth surfacing for an incremental search box.
    if query.trim().chars().count() < 2 {
        return Ok(Vec::new());
    }

    let url = format!("https://api.cdnlibs.org/api/user?q={}", urlencoding::encode(&query));
    let json = get_json(&url).await?;
    let mut users = Vec::new();

    if let Some(arr) = json.get("data").and_then(|d| d.as_array()) {
        for u in arr {
            let id = u.get("id").and_then(|v| v.as_i64()).unwrap_or(0);
            let username = u.get("username").and_then(|v| v.as_str()).unwrap_or("").to_string();
            let avatar_url = u.get("avatar")
                .and_then(|a| a.get("url"))
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .to_string();
            let created_at = u.get("created_at").and_then(|v| v.as_str()).map(|s| s.to_string());
            let streak = u.get("login_streak")
                .and_then(|s| s.get("login_streak"))
                .and_then(|v| v.as_i64())
                .unwrap_or(0);

            if id > 0 && !username.is_empty() {
                users.push(UserProfile {
                    id,
                    username,
                    avatar_url,
                    created_at,
                    login_streak: streak,
                });
            }
        }
    }

    Ok(users)
}

pub async fn get_user_profile(user_id: i64) -> Result<UserProfile> {
    let url = format!("https://api.cdnlibs.org/api/user/{}", user_id);
    let json = get_json(&url).await?;
    let data = json
        .get("data")
        .context("В ответе MangaLib нет данных пользователя")?;

    let id = data.get("id").and_then(|v| v.as_i64()).unwrap_or(user_id);
    let username = data.get("username").and_then(|v| v.as_str()).unwrap_or("User").to_string();
    let avatar_url = data.get("avatar")
        .and_then(|a| a.get("url"))
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    let created_at = data.get("created_at").and_then(|v| v.as_str()).map(|s| s.to_string());
    let streak = data.get("login_streak")
        .and_then(|s| s.get("login_streak"))
        .and_then(|v| v.as_i64())
        .unwrap_or(0);

    Ok(UserProfile {
        id,
        username,
        avatar_url,
        created_at,
        login_streak: streak,
    })
}

pub async fn get_user_bookmarks_page(user_id: i64, status: i64, page: i64) -> Result<Vec<MangaSearchResult>> {
    let p = if page < 1 { 1 } else { page };
    let url = format!(
        "https://api.cdnlibs.org/api/bookmarks?user_id={}&status={}&site_id[]=1&page={}",
        user_id, status, p
    );
    let json = get_json(&url).await?;
    let mut results = Vec::new();

    if let Some(arr) = json.get("data").and_then(|d| d.as_array()) {
        for item in arr {
            let manga_json = item.get("media").unwrap_or(item);
            let manga = parse_manga_item(manga_json);
            if manga.id > 0 {
                results.push(manga);
            }
        }
    }

    Ok(results)
}

pub async fn get_user_bookmarks(user_id: i64, status: i64) -> Result<Vec<MangaSearchResult>> {
    let mut all_results = Vec::new();
    let mut page = 1;

    loop {
        let page_results = get_user_bookmarks_page(user_id, status, page).await?;
        if page_results.is_empty() {
            break;
        }
        let count = page_results.len();
        all_results.extend(page_results);
        
        // MangaLib typically returns 30 items per page. If fewer, we reached the end.
        if count < 20 || page >= 100 {
            break;
        }
        page += 1;
    }

    Ok(all_results)
}

pub async fn get_latest_site_updates() -> Result<Vec<MangaSearchResult>> {
    let url = "https://api.cdnlibs.org/api/latest-updates?site_id=1";
    let res = HTTP_CLIENT
        .get(url)
        .headers(get_api_headers())
        .send()
        .await
        .context("Failed to fetch latest updates")?;

    if !res.status().is_success() {
        return Ok(Vec::new());
    }

    let json: Value = res.json().await.unwrap_or(Value::Null);
    let mut results = Vec::new();

    if let Some(arr) = json.get("data").and_then(|d| d.as_array()) {
        for item in arr {
            let manga = parse_manga_item(item);
            if manga.id > 0 {
                results.push(manga);
            }
        }
    }

    Ok(results)
}

pub async fn get_user_detailed_profile(user_id: i64) -> Result<UserDetailedProfile> {
    let url = format!(
        "https://api.cdnlibs.org/api/user/{}?fields[]=about&fields[]=gender&fields[]=background&fields[]=avatar_frame_id&fields[]=premium_background_id&fields[]=points",
        user_id
    );
    let json = get_json(&url).await?;
    let data = json
        .get("data")
        .context("В ответе MangaLib нет данных пользователя")?;

    let id = data.get("id").and_then(|v| v.as_i64()).unwrap_or(user_id);
    let username = data.get("username").and_then(|v| v.as_str()).unwrap_or("User").to_string();
    let avatar_url = data.get("avatar")
        .and_then(|a| a.get("url"))
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    let background_url = data.get("background")
        .and_then(|b| b.get("url"))
        .and_then(|v| v.as_str())
        .map(|s| s.to_string());
    let gender = data.get("gender")
        .and_then(|g| g.get("id").or_else(|| g.get("value")))
        .and_then(|v| v.as_i64())
        .unwrap_or(0);
    let about = data.get("about").and_then(|v| v.as_str()).unwrap_or("").to_string();
    let points = data.get("points").and_then(|v| v.as_i64()).unwrap_or(0);
    let streak = data.get("login_streak")
        .and_then(|s| s.get("login_streak"))
        .and_then(|v| v.as_i64())
        .unwrap_or(0);
    let created_at = data.get("created_at").and_then(|v| v.as_str()).map(|s| s.to_string());
    
    let mut roles = Vec::new();
    if let Some(arr) = data.get("roles").and_then(|r| r.as_array()) {
        for r in arr {
            if let Some(name) = r.get("name").and_then(|n| n.as_str()) {
                roles.push(name.to_string());
            }
        }
    }

    let avatar_frame_id = data.get("avatar_frame_id").and_then(|v| v.as_i64());
    let premium_background_id = data.get("premium_background_id").and_then(|v| v.as_i64());

    Ok(UserDetailedProfile {
        id,
        username,
        avatar_url,
        background_url,
        gender,
        about,
        points,
        login_streak: streak,
        created_at,
        roles,
        avatar_frame_id,
        premium_background_id,
    })
}

pub async fn update_user_profile(
    user_id: i64,
    username: Option<String>,
    gender: Option<i64>,
    about: Option<String>,
    avatar: Option<String>,
    cover: Option<String>,
) -> Result<bool> {
    // The route accepts PUT/PATCH only; POST answers 405.
    let url = format!("https://api.cdnlibs.org/api/user/{}", user_id);
    let mut payload = serde_json::json!({
        "update_type": "info"
    });

    if let Some(u) = username {
        payload["username"] = serde_json::json!(u);
    }
    if let Some(g) = gender {
        payload["gender"] = serde_json::json!(g);
    }
    if let Some(a) = about {
        payload["about"] = serde_json::json!(a);
    }
    if let Some(av) = avatar {
        payload["avatar"] = serde_json::json!(av);
    }
    if let Some(c) = cover {
        payload["cover"] = serde_json::json!(c);
    }

    send_mutation(
        reqwest::Method::PUT,
        &url,
        &payload,
        "обновление профиля",
    )
    .await?;

    Ok(true)
}

pub async fn get_user_privacy(user_id: i64) -> Result<UserPrivacySettings> {
    let url = format!("https://api.cdnlibs.org/api/user/{}/settings/privacy", user_id);
    let json = get_json(&url).await?;
    let data = json.get("data").unwrap_or(&json);

    let profile_visibility = data.get("profile_visibility").and_then(|v| v.as_i64()).unwrap_or(0);
    let statistics_visibility = data.get("statistics_visibility").and_then(|v| v.as_i64()).unwrap_or(3);
    let previous_usernames_visibility = data.get("previous_usernames_visibility").and_then(|v| v.as_i64()).unwrap_or(0);

    let mut stats_sites = vec![1];
    if let Some(arr) = data.get("statistics_site_ids").and_then(|a| a.as_array()) {
        stats_sites = arr.iter().filter_map(|v| v.as_i64()).collect();
    }

    Ok(UserPrivacySettings {
        profile_visibility,
        statistics_visibility,
        statistics_site_ids: stats_sites,
        previous_usernames_visibility,
    })
}

pub async fn update_user_privacy(
    user_id: i64,
    profile_visibility: i64,
    statistics_visibility: i64,
    previous_usernames_visibility: i64,
) -> Result<bool> {
    let url = format!("https://api.cdnlibs.org/api/user/{}/settings/privacy", user_id);
    let payload = serde_json::json!({
        "profile_visibility": profile_visibility,
        "statistics_visibility": statistics_visibility,
        "previous_usernames_visibility": previous_usernames_visibility,
        "statistics_site_ids": [1]
    });

    send_mutation(
        reqwest::Method::PUT,
        &url,
        &payload,
        "обновление настроек приватности",
    )
    .await?;

    Ok(true)
}

pub async fn get_notification_count() -> Result<NotificationCountInfo> {
    // `data.unread` is a map of notification type -> unread count, and `all` is the
    // total the badge needs.
    let url = "https://api.cdnlibs.org/api/notifications/count";
    let json = get_json(url).await?;
    let data = json.get("data").unwrap_or(&json);
    let unread = data.get("unread");

    let count = unread
        .and_then(|value| value.get("all"))
        .and_then(|value| value.as_i64())
        .or_else(|| unread.and_then(|value| value.as_i64()))
        .or_else(|| data.get("count").and_then(|value| value.as_i64()))
        .unwrap_or(0);
    let unread_cards = unread
        .and_then(|value| value.get("card"))
        .and_then(|value| value.as_i64())
        .unwrap_or(0);

    Ok(NotificationCountInfo { count, unread_cards })
}

pub async fn set_manga_bookmark(media_slug: String, status_id: i64) -> Result<bool> {
    let url = "https://api.cdnlibs.org/api/bookmarks";
    // The bookmark state lives under `bookmark`; `meta` is always sent by the site
    // and the endpoint rejects the flat `{status}` shape used before.
    let payload = serde_json::json!({
        "media_type": "manga",
        "media_slug": media_slug,
        "bookmark": {
            "status": status_id
        },
        "meta": {}
    });

    send_mutation(
        reqwest::Method::POST,
        url,
        &payload,
        "добавление закладки",
    )
    .await?;

    Ok(true)
}

pub async fn delete_manga_bookmark(bookmark_id: i64) -> Result<bool> {
    let url = format!("https://api.cdnlibs.org/api/bookmarks/{}", bookmark_id);
    // DELETE carries the media type in the body, as the site does.
    let payload = serde_json::json!({ "media_type": "manga" });

    send_mutation(
        reqwest::Method::DELETE,
        &url,
        &payload,
        "удаление закладки",
    )
    .await?;

    Ok(true)
}

#[cfg(test)]
mod cookie_tests {
    use super::*;

    fn pairs(value: &[(&str, &str)]) -> Vec<(String, String)> {
        value
            .iter()
            .map(|(name, value)| (name.to_string(), value.to_string()))
            .collect()
    }

    #[test]
    fn cover_urls_are_pinned_to_the_stable_cdn() {
        assert_eq!(
            normalize_cover_url("/uploads/cover/a.jpg"),
            "https://cover.cdnlibs.org/uploads/cover/a.jpg"
        );
        assert_eq!(
            normalize_cover_url("https://cover.cdnrulib.link/uploads/cover/a.jpg"),
            "https://cover.cdnlibs.org/uploads/cover/a.jpg"
        );
        assert_eq!(
            normalize_cover_url("https://cover.cdnlibs.org/uploads/cover/a.jpg"),
            "https://cover.cdnlibs.org/uploads/cover/a.jpg"
        );
        assert_eq!(
            normalize_cover_url("https://img3.cdnlibs.org/manga/a.jpg"),
            "https://img3.cdnlibs.org/manga/a.jpg"
        );
        assert_eq!(normalize_cover_url(""), "");
    }

    #[test]
    fn parses_raw_cookie_header() {
        let parsed = parse_cookie_pairs("a=1; b=2; broken; c=; d=x=y");
        assert_eq!(parsed, pairs(&[("a", "1"), ("b", "2"), ("d", "x=y")]));
    }

    #[test]
    fn parses_json_export_and_skips_empty_entries() {
        let raw = r#"[{"name":"mangalib_session","value":"abc","domain":"mangalib.org"},
                      {"name":"XSRF-TOKEN","value":"t%3D%3D"},
                      {"name":"","value":"x"},
                      {"name":"empty","value":""}]"#;
        let parsed = parse_cookie_pairs(raw);
        assert_eq!(parsed, pairs(&[("mangalib_session", "abc"), ("XSRF-TOKEN", "t%3D%3D")]));
    }

    #[test]
    fn normalizes_export_to_header_and_decodes_xsrf() {
        let raw = r#"[{"name":"mangalib_session","value":"s"},
                      {"name":"XSRF-TOKEN","value":"abc%2Fdef%3D"}]"#;
        let header = normalize_cookie_header(raw, None);
        assert_eq!(header, "mangalib_session=s; XSRF-TOKEN=abc%2Fdef%3D");
        assert_eq!(extract_xsrf_token(&header).as_deref(), Some("abc/def="));
    }

    #[test]
    fn partial_paste_keeps_host_scoped_cookies() {
        let previous = "__ddg1_=old; XSRF-TOKEN=stale; mangalib_session=old";
        let header = normalize_cookie_header("mangalib_session=new", Some(previous));
        assert!(header.contains("__ddg1_=old"));
        assert!(header.contains("XSRF-TOKEN=stale"));
        assert!(header.contains("mangalib_session=new"));
        assert!(!header.contains("mangalib_session=old"));
    }

    #[test]
    fn duplicate_names_keep_the_last_value() {
        let header = normalize_cookie_header("a=1; a=2", None);
        assert_eq!(header, "a=2");
    }

    #[test]
    fn redirect_detection_ignores_trailing_slash() {
        let requested = "https://api.cdnlibs.org/api/notifications/count";
        let login_redirect = reqwest::Url::parse("https://api.cdnlibs.org/api").unwrap();
        let same_route = reqwest::Url::parse(requested).unwrap();
        let trailing_slash = reqwest::Url::parse(&format!("{}/", requested)).unwrap();

        assert!(redirected_away(requested, &login_redirect));
        assert!(!redirected_away(requested, &same_route));
        assert!(!redirected_away(requested, &trailing_slash));
    }

    #[test]
    fn reads_toast_message_from_error_body() {
        let body = r#"{"data":{"toast":{"type":"error","message":"Вы не авторизованы"}}}"#;
        assert_eq!(api_message(body), "Вы не авторизованы");
        assert_eq!(api_message("plain text"), "plain text");
        assert_eq!(api_message(r#"{"data":{"popular":[]}}"#), "");
        assert_eq!(api_message("<!DOCTYPE html><html></html>"), "");
    }

    #[test]
    fn chapter_list_uses_api_reading_order_and_numeric_fields() {
        let res = serde_json::json!({
            "data": [
                {"id": 3, "index": 3, "volume": 2, "number": 33, "name": "Next"},
                {"id": 1, "index": 1, "volume": 4, "number": 12, "name": "First"},
                {
                    "id": 2,
                    "index": 2,
                    "volume": 1,
                    "number": "12.5",
                    "branches": [{"branch_id": 7}]
                }
            ]
        });
        let chapters = parse_chapters_response(&res);
        let ids: Vec<i64> = chapters.iter().map(|chapter| chapter.id).collect();
        assert_eq!(ids, vec![1, 2, 3]);
        assert_eq!(chapters[0].volume, "4");
        assert_eq!(chapters[2].number, "33");
        assert_eq!(chapters[1].branch_id, Some(7));
    }

    #[test]
    fn chapter_list_accepts_nested_chapters_payload() {
        let res = serde_json::json!({
            "data": {"chapters": [{"id": 5, "volume": "1", "number": "5"}]}
        });
        let chapters = parse_chapters_response(&res);
        assert_eq!(chapters.len(), 1);
        assert_eq!(chapters[0].id, 5);
        assert_eq!(chapters[0].index, 1);
    }
}

