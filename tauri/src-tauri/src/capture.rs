//! Renders an HTML page off screen and returns it as a PNG: the "auto capture" behind posting a preview (`HTMLCapture.swift`).
//! It waits for the page's own scripts (Mermaid and Tailwind from their CDNs) before taking the picture, and captures the full
//! height. macOS uses an off-screen window and WebKit's snapshot; Windows and Linux use an installed Chromium-based browser.
//!
//! The page is written by a model, so it never gets the app's commands: the window it is drawn in has no capability and is not a
//! local page.

const WIDTH: f64 = 1200.0;
const MIN_HEIGHT: f64 = 300.0;
const MAX_HEIGHT: f64 = 14000.0;

const TOO_TALL: &str = "The page is too tall to capture.";
const NOT_CAPTURED: &str = "The page couldn't be captured.";

/// The content's own height: `scrollHeight` never goes below the window, which would leave empty space under short pages.
const HEIGHT_JS: &str = "(function(){ const b = document.body; if (!b) return 0; const r = b.getBoundingClientRect(); const cs = getComputedStyle(b); return Math.ceil(r.bottom + window.scrollY + parseFloat(cs.marginBottom || 0)); })()";

fn height_for(raw: f64) -> Result<f64, String> {
    if raw > MAX_HEIGHT + 1.0 {
        return Err(TOO_TALL.into());
    }
    Ok(raw.clamp(MIN_HEIGHT, MAX_HEIGHT))
}

#[cfg(target_os = "macos")]
mod mac {
    use std::{
        sync::{
            atomic::{AtomicU64, Ordering},
            Mutex,
        },
        time::{Duration, Instant},
    };

    use block2::RcBlock;
    use objc2::{rc::Retained, runtime::AnyObject, AllocAnyThread, MainThreadMarker};
    use objc2_app_kit::{NSBitmapImageFileType, NSBitmapImageRep, NSImage};
    use objc2_foundation::{NSDictionary, NSError, NSNumber, NSPoint, NSRect, NSSize, NSString};
    use objc2_web_kit::{WKSnapshotConfiguration, WKWebView};
    use tauri::{AppHandle, LogicalSize, Runtime, WebviewUrl, WebviewWindow, WebviewWindowBuilder};
    use tokio::sync::oneshot;

    use super::*;

    const MARK: &str = "<meta name=\"forkhand-capture\">";

    pub async fn png<R: Runtime>(app: &AppHandle<R>, html: &str) -> Result<Vec<u8>, String> {
        static COUNT: AtomicU64 = AtomicU64::new(0);
        let label = format!("capture-{}", COUNT.fetch_add(1, Ordering::Relaxed));
        let blank = "about:blank".parse().map_err(|_| NOT_CAPTURED.to_string())?;
        let window = WebviewWindowBuilder::new(app, &label, WebviewUrl::External(blank))
            // A web view only paints when it is in a window, so it sits in one that is far off screen.
            .position(-30000.0, -30000.0)
            .inner_size(WIDTH, 900.0)
            .decorations(false)
            .focused(false)
            .skip_taskbar(true)
            .shadow(false)
            .build()
            .map_err(|e| format!("The page didn't load: {e}"))?;
        let result = draw(&window, html).await;
        let _ = window.destroy();
        result
    }

    async fn draw<R: Runtime>(window: &WebviewWindow<R>, html: &str) -> Result<Vec<u8>, String> {
        tokio::time::sleep(Duration::from_millis(300)).await;
        let page = format!("{html}\n{MARK}");
        on_web(window, move |web| unsafe {
            web.loadHTMLString_baseURL(&NSString::from_str(&page), None);
        })?;

        let ready = "(function(){ const pending = [...document.querySelectorAll('pre.mermaid, .mermaid')].filter(e => !e.querySelector('svg')).length; return String(!!document.querySelector('meta[name=forkhand-capture]') && document.readyState === 'complete' && pending === 0); })()";
        let loaded = "String(!!document.querySelector('meta[name=forkhand-capture]'))";
        let deadline = Instant::now() + Duration::from_secs(20);
        while Instant::now() < deadline {
            if eval(window, ready).await.as_deref() == Some("true") {
                break;
            }
            tokio::time::sleep(Duration::from_millis(300)).await;
        }
        if eval(window, loaded).await.as_deref() != Some("true") {
            return Err("The page didn't load: it took too long.".into());
        }
        tokio::time::sleep(Duration::from_millis(900)).await;

        let raw = eval(window, &format!("String({HEIGHT_JS})")).await.and_then(|s| s.parse().ok()).unwrap_or(900.0);
        let height = height_for(raw)?;
        window.set_size(LogicalSize::new(WIDTH, height)).map_err(|_| NOT_CAPTURED.to_string())?;
        tokio::time::sleep(Duration::from_millis(400)).await;
        snapshot(window, height).await
    }

    fn on_web<R: Runtime>(window: &WebviewWindow<R>, f: impl FnOnce(&WKWebView) + Send + 'static) -> Result<(), String> {
        window
            .with_webview(move |w| {
                // SAFETY: on macOS `inner` is the WKWebView of this window, and this closure runs on the main thread.
                let web: &WKWebView = unsafe { &*w.inner().cast::<WKWebView>() };
                f(web);
            })
            .map_err(|_| NOT_CAPTURED.to_string())
    }

    async fn eval<R: Runtime>(window: &WebviewWindow<R>, js: &str) -> Option<String> {
        let (send, receive) = oneshot::channel::<Option<String>>();
        let js = js.to_string();
        on_web(window, move |web| {
            let send = Mutex::new(Some(send));
            let done = RcBlock::new(move |value: *mut AnyObject, _: *mut NSError| {
                // SAFETY: WebKit passes nil or a valid object that lives for the call.
                let text = unsafe { value.as_ref() }.and_then(|v| v.downcast_ref::<NSString>()).map(|s| s.to_string());
                if let Some(send) = send.lock().ok().and_then(|mut s| s.take()) {
                    let _ = send.send(text);
                }
            });
            unsafe { web.evaluateJavaScript_completionHandler(&NSString::from_str(&js), Some(&done)) };
        })
        .ok()?;
        tokio::time::timeout(Duration::from_secs(10), receive).await.ok()?.ok()?
    }

    async fn snapshot<R: Runtime>(window: &WebviewWindow<R>, height: f64) -> Result<Vec<u8>, String> {
        let (send, receive) = oneshot::channel::<Option<Vec<u8>>>();
        on_web(window, move |web| {
            let Some(mtm) = MainThreadMarker::new() else { return };
            let config: Retained<WKSnapshotConfiguration> = unsafe { WKSnapshotConfiguration::new(mtm) };
            unsafe {
                config.setRect(NSRect::new(NSPoint::new(0.0, 0.0), NSSize::new(WIDTH, height)));
                // The snapshot is rendered at the screen's 2x, so this gives 1.5x: sharp text without a huge file.
                config.setSnapshotWidth(Some(&NSNumber::new_f64(WIDTH * 0.75)));
            }
            let send = Mutex::new(Some(send));
            let done = RcBlock::new(move |image: *mut NSImage, _: *mut NSError| {
                // SAFETY: WebKit passes nil or a valid image that lives for the call.
                let png = unsafe { image.as_ref() }.and_then(encode);
                if let Some(send) = send.lock().ok().and_then(|mut s| s.take()) {
                    let _ = send.send(png);
                }
            });
            unsafe { web.takeSnapshotWithConfiguration_completionHandler(Some(&config), &done) };
        })?;
        tokio::time::timeout(Duration::from_secs(20), receive).await.ok().and_then(Result::ok).flatten().ok_or_else(|| NOT_CAPTURED.into())
    }

    fn encode(image: &NSImage) -> Option<Vec<u8>> {
        let tiff = image.TIFFRepresentation()?;
        let rep = NSBitmapImageRep::initWithData(NSBitmapImageRep::alloc(), &tiff)?;
        let png = unsafe { rep.representationUsingType_properties(NSBitmapImageFileType::PNG, &NSDictionary::new()) }?;
        Some(png.to_vec())
    }
}

#[cfg(not(target_os = "macos"))]
mod chromium {
    use std::path::Path;

    use forkhand_core::process::{find_program, CaptureOptions, Shell};
    use tauri::{AppHandle, Runtime};

    use super::*;

    const BROWSERS: [&str; 6] = ["msedge", "microsoft-edge", "google-chrome", "chrome", "chromium", "chromium-browser"];

    fn browser() -> Option<String> {
        let found = BROWSERS.iter().find_map(|b| find_program(b)).map(|p| p.display().to_string());
        found.or_else(|| {
            ["ProgramFiles(x86)", "ProgramFiles", "LocalAppData"]
                .iter()
                .filter_map(std::env::var_os)
                .flat_map(|root| {
                    ["Microsoft/Edge/Application/msedge.exe", "Google/Chrome/Application/chrome.exe"]
                        .map(|p| Path::new(&root).join(p))
                })
                .find(|p| p.is_file())
                .map(|p| p.display().to_string())
        })
    }

    pub async fn png<R: Runtime>(_app: &AppHandle<R>, html: &str) -> Result<Vec<u8>, String> {
        let browser = browser().ok_or("Install Chrome, Chromium or Edge to capture a preview.")?;
        let dir = std::env::temp_dir().join(format!("forkhand-capture-{}", forkhand_core::swift_json::new_id()));
        std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
        let result = draw(&browser, &dir, html).await;
        let _ = std::fs::remove_dir_all(&dir);
        result
    }

    async fn draw(browser: &str, dir: &Path, html: &str) -> Result<Vec<u8>, String> {
        let page = dir.join("page.html");
        // The browser cannot be asked how tall the page is, so the page writes it down and the DOM is read back.
        let measured = format!(
            "{html}\n<script>addEventListener('load', () => setTimeout(() => document.documentElement.setAttribute('data-forkhand-height', {HEIGHT_JS}), 900))</script>"
        );
        std::fs::write(&page, measured).map_err(|e| e.to_string())?;
        let url = url::Url::from_file_path(&page).map_err(|_| NOT_CAPTURED.to_string())?.to_string();
        let profile = format!("--user-data-dir={}", dir.join("profile").display());
        let base = ["--headless=new", "--disable-gpu", "--hide-scrollbars", "--no-first-run", "--virtual-time-budget=20000"];

        let mut args: Vec<String> = base.iter().map(|a| a.to_string()).collect();
        args.extend([profile.clone(), format!("--window-size={WIDTH},900"), "--dump-dom".into(), url.clone()]);
        let out = Shell::capture(browser, &args, dir, CaptureOptions::timeout(60)).await;
        if out.status != 0 {
            return Err(format!("The page didn't load: {}", out.stderr.lines().last().unwrap_or("")));
        }
        let raw = out.stdout.split("data-forkhand-height=\"").nth(1).and_then(|s| s.split('"').next()?.parse().ok());
        let height = height_for(raw.unwrap_or(900.0))?;

        let image = dir.join("page.png");
        let mut args: Vec<String> = base.iter().map(|a| a.to_string()).collect();
        args.extend([
            profile,
            format!("--window-size={WIDTH},{height}"),
            "--force-device-scale-factor=1.5".into(),
            format!("--screenshot={}", image.display()),
            url,
        ]);
        Shell::capture(browser, &args, dir, CaptureOptions::timeout(60)).await;
        std::fs::read(&image).map_err(|_| NOT_CAPTURED.into())
    }
}

#[cfg(not(target_os = "macos"))]
pub use chromium::png;
#[cfg(target_os = "macos")]
pub use mac::png;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn heights_are_kept_in_range() {
        assert_eq!(height_for(10.0), Ok(300.0));
        assert_eq!(height_for(900.0), Ok(900.0));
        assert_eq!(height_for(20000.0), Err(TOO_TALL.to_string()));
    }
}
