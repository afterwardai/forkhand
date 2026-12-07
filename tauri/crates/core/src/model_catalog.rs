//! Port of `ModelCatalog.swift`: lists the models an OpenAI- or Anthropic-compatible endpoint serves (`GET {base}/v1/models`).
//! Both header styles are sent, so either kind of server accepts the request, and both response shapes are read.

use std::collections::{HashMap, HashSet};
use std::time::Duration;

use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
use url::Url;

use crate::text::localized_standard_compare;

/// Persisted and cached with the Swift keys; absent values are left out, as Swift does.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ModelInfo {
    pub id: String,
    /// A display name, when the endpoint gives one.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub name: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub owner: Option<String>,
    /// text, image, embedding, speech, ...; `None` when the endpoint doesn't say.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub modality: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub context_length: Option<i64>,
    /// An id that picks a model for you, such as liquid.auto.
    #[serde(default)]
    pub is_router: bool,
    // From an exchange catalog (Liquid Inference): who makes the model, how many providers serve it, and what it costs.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub creator: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub providers: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub regions: Option<Vec<String>>,
    /// USD per million generated tokens, cheapest live offer.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub output_price: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub supports_tools: Option<bool>,
}

impl ModelInfo {
    pub fn new(id: impl Into<String>) -> Self {
        Self { id: id.into(), ..Self::default() }
    }
    pub fn title(&self) -> &str {
        self.name.as_deref().filter(|n| !n.is_empty()).unwrap_or(&self.id)
    }
    /// An agent needs a text model. Endpoints that don't say are assumed to be text.
    pub fn is_text(&self) -> bool {
        self.modality.as_deref().is_none_or(|m| m == "text")
    }
}

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum ModelCatalogError {
    #[error("That doesn't look like a URL.")]
    BadUrl,
    #[error("The endpoint rejected the API key.")]
    Unauthorized,
    #[error("The endpoint has no model list at /v1/models.")]
    NotFound,
    #[error("The endpoint answered {code}{}", server_detail(.message))]
    Server { code: u16, message: String },
    #[error("Couldn't reach the endpoint: {0}")]
    Network(String),
    #[error("The endpoint answered, but not with a model list.")]
    Unreadable,
}

fn server_detail(message: &str) -> String {
    if message.is_empty() {
        ".".into()
    } else {
        format!(": {message}")
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct Page {
    pub models: Vec<ModelInfo>,
    pub has_more: bool,
    pub last_id: Option<String>,
}

/// What `ModelCatalog.request` built as a `URLRequest`. It holds the API key, so don't log it.
#[derive(Clone)]
pub struct ModelRequest {
    pub url: Url,
    pub headers: Vec<(&'static str, String)>,
    pub timeout: Duration,
}

impl ModelRequest {
    pub fn header(&self, name: &str) -> Option<&str> {
        self.headers.iter().find(|(n, _)| n.eq_ignore_ascii_case(name)).map(|(_, v)| v.as_str())
    }
}

type Row = Map<String, Value>;

fn text(row: &Row, key: &str) -> Option<String> {
    row.get(key)?.as_str().map(String::from)
}

fn int(row: &Row, key: &str) -> Option<i64> {
    let v = row.get(key)?;
    v.as_i64().or_else(|| v.as_f64().filter(|f| f.fract() == 0.0).map(|f| f as i64))
}

/// Every element must be an object, as Swift's `as? [[String: Any]]` requires.
fn rows(value: Option<&Value>) -> Option<Vec<&Row>> {
    value?.as_array()?.iter().map(Value::as_object).collect()
}

pub struct ModelCatalog;

impl ModelCatalog {
    /// `https://host`, `https://host/`, `https://host/v1` and `https://host/v1/models` all give `https://host/v1/models`.
    pub fn models_url(origin: &str, after: Option<&str>) -> Option<Url> {
        let trimmed = origin.trim();
        if trimmed.is_empty() {
            return None;
        }
        let mut s = if trimmed.contains("://") { trimmed.to_string() } else { format!("https://{trimmed}") };
        let strip_slashes = |s: &mut String| s.truncate(s.trim_end_matches('/').len());
        strip_slashes(&mut s);
        for suffix in ["/models", "/v1"] {
            if s.ends_with(suffix) {
                s.truncate(s.len() - suffix.len());
            }
        }
        strip_slashes(&mut s);
        let mut url = Url::parse(&format!("{s}/v1/models")).ok()?;
        url.host_str().filter(|h| !h.is_empty())?;
        url.set_query(None);
        url.set_fragment(None);
        url.query_pairs_mut().append_pair("limit", "1000");
        if let Some(after) = after {
            url.query_pairs_mut().append_pair("after_id", after);
        }
        Some(url)
    }

    /// Reads `{data:[{id, display_name?, owned_by?}], has_more?, last_id?}` (OpenAI and Anthropic) or `{models:[{name}]}`.
    pub fn parse(data: &[u8]) -> Result<Page, ModelCatalogError> {
        let root: Value = serde_json::from_slice(data).map_err(|_| ModelCatalogError::Unreadable)?;
        let root = root.as_object().ok_or(ModelCatalogError::Unreadable)?;
        let list = rows(root.get("data")).or_else(|| rows(root.get("models"))).ok_or(ModelCatalogError::Unreadable)?;
        let models = list
            .into_iter()
            .filter_map(|r| {
                let id = text(r, "id").or_else(|| text(r, "name")).filter(|id| !id.is_empty())?;
                Some(ModelInfo {
                    id,
                    name: text(r, "display_name"),
                    owner: text(r, "owned_by").or_else(|| text(r, "owner")),
                    modality: text(r, "modality"),
                    context_length: int(r, "context_length").or_else(|| int(r, "max_input_tokens")),
                    is_router: text(r, "match_type").as_deref() == Some("router"),
                    ..ModelInfo::default()
                })
            })
            .collect();
        Ok(Page { models, has_more: root.get("has_more").and_then(Value::as_bool).unwrap_or(false), last_id: text(root, "last_id") })
    }

    /// `GET {base}/v1/exchange/models`: a flat list of every served model with its creator, provider count, regions and price.
    /// Provider names are not part of it; an exchange keeps them private, so this reports how many providers serve each model.
    pub fn exchange_url(origin: &str) -> Option<Url> {
        let mut url = Self::models_url(origin, None)?;
        url.set_path("/v1/exchange/models");
        url.set_query(None);
        Some(url)
    }

    /// Reads the exchange catalog: a bare array of model rows (`kind` is absent for chat models).
    pub fn parse_exchange(data: &[u8]) -> Result<Vec<ModelInfo>, ModelCatalogError> {
        let root: Value = serde_json::from_slice(data).map_err(|_| ModelCatalogError::Unreadable)?;
        let list = rows(Some(&root)).ok_or(ModelCatalogError::Unreadable)?;
        Ok(list
            .into_iter()
            .filter_map(|r| {
                let id = text(r, "model").filter(|id| !id.is_empty())?;
                let kind = text(r, "kind").unwrap_or_else(|| "chat".into());
                let capabilities = rows(r.get("capabilities"));
                let price = r.get("rate_generation_usd_per_mtok").and_then(Value::as_object);
                let rate = |key: &str| price?.get(key)?.as_f64();
                Some(ModelInfo {
                    id,
                    modality: Some(if kind == "chat" { "text".into() } else { kind.replace("_generation", "").replace('_', " ") }),
                    context_length: int(r, "max_input_tokens"),
                    creator: text(r, "creator_name").or_else(|| text(r, "creator")),
                    providers: int(r, "providers"),
                    regions: r.get("regions").and_then(|v| serde_json::from_value(v.clone()).ok()),
                    output_price: rate("min").or_else(|| rate("max")),
                    supports_tools: capabilities.map(|c| c.iter().any(|c| text(c, "id").as_deref() == Some("tools"))),
                    ..ModelInfo::default()
                })
            })
            .collect())
    }

    /// Adds the exchange's details to a model list, keeping every entry of the list (routers and collections have no exchange row).
    pub fn merge(list: &[ModelInfo], exchange: &[ModelInfo]) -> Vec<ModelInfo> {
        let mut by: HashMap<&str, &ModelInfo> = HashMap::new();
        for e in exchange {
            by.entry(&e.id).or_insert(e);
        }
        let mut out: Vec<ModelInfo> = list
            .iter()
            .map(|m| {
                let mut n = m.clone();
                let Some(e) = by.get(m.id.as_str()) else { return n };
                n.creator = e.creator.clone();
                n.providers = e.providers;
                n.regions = e.regions.clone();
                n.output_price = e.output_price;
                n.supports_tools = e.supports_tools;
                n.context_length = n.context_length.or(e.context_length);
                if n.modality.is_none() || e.modality.as_deref() != Some("text") {
                    n.modality = e.modality.clone().or(n.modality);
                }
                n
            })
            .collect();
        let have: HashSet<&str> = list.iter().map(|m| m.id.as_str()).collect();
        out.extend(exchange.iter().filter(|e| !have.contains(e.id.as_str())).cloned());
        out
    }

    pub fn request(url: Url, api_key: &str) -> ModelRequest {
        let mut headers = vec![("Accept", "application/json".to_string())];
        if !api_key.is_empty() {
            headers.push(("Authorization", format!("Bearer {api_key}"))); // OpenAI style
            headers.push(("x-api-key", api_key.to_string())); // Anthropic style
            headers.push(("anthropic-version", "2023-06-01".to_string()));
        }
        ModelRequest { url, headers, timeout: Duration::from_secs(20) }
    }

    pub async fn fetch(origin: &str, api_key: &str) -> Result<Vec<ModelInfo>, ModelCatalogError> {
        let mut url = Self::models_url(origin, None).ok_or(ModelCatalogError::BadUrl)?;
        let network = |e: reqwest::Error| ModelCatalogError::Network(e.without_url().to_string());
        let client = reqwest::Client::builder().build().map_err(network)?;
        let get = |request: ModelRequest| {
            let mut builder = client.get(request.url).timeout(request.timeout);
            for (name, value) in request.headers {
                builder = builder.header(name, value);
            }
            async move {
                let response = builder.send().await?;
                let status = response.status();
                Ok::<_, reqwest::Error>((status, response.bytes().await?))
            }
        };

        let mut all: Vec<ModelInfo> = Vec::new();
        let mut seen = HashSet::new();
        // Paginated endpoints: at most 10 pages.
        for _ in 0..10 {
            let (status, data) = get(Self::request(url, api_key)).await.map_err(network)?;
            if !status.is_success() {
                return Err(match status.as_u16() {
                    401 | 403 => ModelCatalogError::Unauthorized,
                    404 => ModelCatalogError::NotFound,
                    code => ModelCatalogError::Server { code, message: String::from_utf8_lossy(&data).chars().take(120).collect() },
                });
            }
            let page = Self::parse(&data)?;
            all.extend(page.models.into_iter().filter(|m| seen.insert(m.id.clone())));
            let next = page.last_id.filter(|_| page.has_more).and_then(|last| Self::models_url(origin, Some(&last)));
            let Some(next) = next else { break };
            url = next;
        }
        // Exchange endpoints add who makes each model, how many providers serve it, and its price. Not every endpoint has them.
        if let Some(exchange) = Self::exchange_url(origin) {
            if let Ok((status, data)) = get(Self::request(exchange, api_key)).await {
                if status.is_success() {
                    if let Ok(rows) = Self::parse_exchange(&data) {
                        all = Self::merge(&all, &rows);
                    }
                }
            }
        }
        // Ids that pick a model for you come first, then everything else by name.
        all.sort_by(|a, b| b.is_router.cmp(&a.is_router).then_with(|| localized_standard_compare(&a.id, &b.id)));
        Ok(all)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn url(origin: &str) -> Option<String> {
        ModelCatalog::models_url(origin, None).map(|u| u.to_string())
    }

    fn ids(models: &[ModelInfo]) -> Vec<&str> {
        models.iter().map(|m| m.id.as_str()).collect()
    }

    #[test]
    fn url_is_built_from_any_reasonable_origin() {
        for o in [
            "https://router.example",
            "https://router.example/",
            "https://router.example/v1",
            "https://router.example/v1/",
            "https://router.example/v1/models",
            "router.example",
        ] {
            assert_eq!(url(o).as_deref(), Some("https://router.example/v1/models?limit=1000"), "{o}");
        }
        assert_eq!(url("http://localhost:11434/v1").as_deref(), Some("http://localhost:11434/v1/models?limit=1000"));
        assert_eq!(
            ModelCatalog::models_url("https://api.anthropic.com", Some("m1")).unwrap().as_str(),
            "https://api.anthropic.com/v1/models?limit=1000&after_id=m1"
        );
        assert_eq!(url(""), None);
        assert_eq!(url("   "), None);
    }

    #[test]
    fn parses_openai_shape() {
        let json = br#"{"object":"list","data":[{"id":"gpt-5","object":"model","owned_by":"openai"},{"id":"architect.auto","owned_by":"liquid"},{"id":""},{"nope":1}]}"#;
        let p = ModelCatalog::parse(json).unwrap();
        assert_eq!(ids(&p.models), ["gpt-5", "architect.auto"]);
        assert_eq!(p.models[0].owner.as_deref(), Some("openai"));
        assert!(!p.has_more);
    }

    #[test]
    fn parses_liquid_router_shape() {
        let json = br#"{"data":[{"id":"claude-sonnet-4-5","owned_by":"liquid","modality":"text","context_length":200000,"match_type":"exact","auto":{"models":["x"]}},{"id":"liquid.auto","modality":"text","match_type":"router"},{"id":"flux-pro","modality":"image","match_type":"exact"}]}"#;
        let p = ModelCatalog::parse(json).unwrap();
        assert_eq!(ids(&p.models), ["claude-sonnet-4-5", "liquid.auto", "flux-pro"]);
        assert_eq!(p.models[0].context_length, Some(200_000));
        assert!(p.models[1].is_router);
        assert!(p.models[0].is_text());
        assert!(!p.models[2].is_text());
        assert!(ModelInfo::new("plain").is_text()); // no modality given: assume text
    }

    #[test]
    fn exchange_catalog_joins_creator_providers_and_price() {
        assert_eq!(
            ModelCatalog::exchange_url("https://router.example/v1/models").unwrap().as_str(),
            "https://router.example/v1/exchange/models"
        );
        let ex = br#"[{"model":"claude-sonnet-4-5","creator":"anthropic","creator_name":"Anthropic","providers":3,"offer_count":5,"regions":["us","eu"],"max_input_tokens":200000,"capabilities":[{"id":"text"},{"id":"tools"}],"rate_generation_usd_per_mtok":{"min":12.5,"max":15}},{"model":"flux-pro","kind":"image_generation","providers":1,"offer_count":1,"regions":[],"capabilities":[{"id":"text"}]},{"model":"tiny","providers":1,"offer_count":1,"regions":["us"],"capabilities":[{"id":"text"}]}]"#;
        let rows = ModelCatalog::parse_exchange(ex).unwrap();
        assert_eq!(rows.len(), 3);
        assert_eq!(rows[0].creator.as_deref(), Some("Anthropic"));
        assert_eq!(rows[0].providers, Some(3));
        assert_eq!(rows[0].output_price, Some(12.5));
        assert_eq!(rows[0].supports_tools, Some(true));
        assert_eq!(rows[2].supports_tools, Some(false)); // capabilities listed, no tools
        assert_eq!(rows[1].modality.as_deref(), Some("image"));
        let router = ModelInfo { modality: Some("text".into()), is_router: true, ..ModelInfo::new("liquid.auto") };
        let sonnet = ModelInfo { modality: Some("text".into()), ..ModelInfo::new("claude-sonnet-4-5") };
        let merged = ModelCatalog::merge(&[router, sonnet], &rows);
        // router kept; exchange-only models added
        assert_eq!(ids(&merged), ["liquid.auto", "claude-sonnet-4-5", "flux-pro", "tiny"]);
        assert_eq!(merged[1].providers, Some(3));
        assert_eq!(merged[0].providers, None);
        assert!(merged[0].is_router);
        assert!(ModelCatalog::parse_exchange(br#"{"x":1}"#).is_err());
    }

    #[test]
    fn parses_anthropic_shape_with_pagination() {
        let json = br#"{"data":[{"type":"model","id":"claude-sonnet-5-5","display_name":"Claude Sonnet 5.5"}],"has_more":true,"last_id":"claude-sonnet-5-5"}"#;
        let p = ModelCatalog::parse(json).unwrap();
        assert_eq!(p.models[0].title(), "Claude Sonnet 5.5");
        assert!(p.has_more);
        assert_eq!(p.last_id.as_deref(), Some("claude-sonnet-5-5"));
        assert_eq!(ModelInfo::new("x").title(), "x");
    }

    #[test]
    fn parses_name_keyed_shape() {
        let p = ModelCatalog::parse(br#"{"models":[{"name":"llama3"}]}"#).unwrap();
        assert_eq!(ids(&p.models), ["llama3"]);
    }

    #[test]
    fn rejects_answers_that_are_not_model_lists() {
        for bad in ["not json", "[]", r#"{"error":"nope"}"#, r#"{"data":"x"}"#] {
            assert!(ModelCatalog::parse(bad.as_bytes()).is_err(), "{bad}");
        }
    }

    #[test]
    fn request_sends_both_auth_styles() {
        let u = Url::parse("https://x/v1/models").unwrap();
        let r = ModelCatalog::request(u.clone(), "k1");
        assert_eq!(r.header("Authorization"), Some("Bearer k1"));
        assert_eq!(r.header("x-api-key"), Some("k1"));
        assert_eq!(r.header("anthropic-version"), Some("2023-06-01"));
        assert_eq!(ModelCatalog::request(u, "").header("Authorization"), None);
    }

    #[test]
    fn saved_model_lists_keep_the_swift_shape() {
        let m = ModelInfo { context_length: Some(5), output_price: Some(1.5), ..ModelInfo::new("m") };
        assert_eq!(serde_json::to_string(&m).unwrap(), r#"{"id":"m","contextLength":5,"isRouter":false,"outputPrice":1.5}"#);
        assert_eq!(serde_json::from_str::<ModelInfo>(r#"{"id":"m","contextLength":5,"isRouter":false,"outputPrice":1.5}"#).unwrap(), m);
    }

    #[test]
    fn errors_read_like_the_swift_ones() {
        assert_eq!(ModelCatalogError::Server { code: 500, message: String::new() }.to_string(), "The endpoint answered 500.");
        assert_eq!(ModelCatalogError::Server { code: 502, message: "bad".into() }.to_string(), "The endpoint answered 502: bad");
    }

    /// A tiny local endpoint: two pages and no exchange catalog.
    #[tokio::test]
    async fn fetch_follows_pages_and_puts_routers_first() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let origin = format!("http://{}", listener.local_addr().unwrap());
        tokio::spawn(async move {
            while let Ok((mut socket, _)) = listener.accept().await {
                tokio::spawn(async move {
                    let mut buffer = [0u8; 4096];
                    let n = socket.read(&mut buffer).await.unwrap_or(0);
                    let request = String::from_utf8_lossy(&buffer[..n]).into_owned();
                    let (status, body) = if request.contains("/v1/exchange/models") {
                        ("404 Not Found", "")
                    } else if request.contains("after_id=b2") {
                        ("200 OK", r#"{"data":[{"id":"auto","match_type":"router"},{"id":"b10"},{"id":"b2"}]}"#)
                    } else {
                        ("200 OK", r#"{"data":[{"id":"b10"},{"id":"b2"}],"has_more":true,"last_id":"b2"}"#)
                    };
                    let reply = format!("HTTP/1.1 {status}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}", body.len());
                    let _ = socket.write_all(reply.as_bytes()).await;
                });
            }
        });
        let models = ModelCatalog::fetch(&origin, "").await.unwrap();
        assert_eq!(ids(&models), ["auto", "b2", "b10"]);
    }
}
