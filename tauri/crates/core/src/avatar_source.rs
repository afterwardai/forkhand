//! Port of `AvatarSource.swift`.

use md5::{Digest, Md5};

pub struct AvatarSource;

/// GitHub App slug -> app id (avatars.githubusercontent.com/in/<id>). Add more as needed.
const KNOWN_APPS: [(&str, u32); 1] = [("github-actions", 15368)];

fn is_login(s: &str) -> bool {
    (1..=39).contains(&s.len()) && s.starts_with(|c: char| c.is_ascii_alphanumeric()) && s.chars().all(|c| c.is_ascii_alphanumeric() || c == '-')
}

impl AvatarSource {
    /// Candidate image URLs for a person, best first. Gravatar is only included when `gravatar` is true, because it sends a hash of the
    /// commit email to a third party.
    pub fn candidates(name: &str, email: Option<&str>, gravatar: bool, pixels: u32) -> Vec<String> {
        let mut urls: Vec<String> = Vec::new();
        let github = |urls: &mut Vec<String>, login: &str| {
            let mut l = login.trim();
            // `gh` reports GitHub Apps as "app/<slug>"; Apps have no user page, so some need their app id.
            if let Some(slug) = l.strip_prefix("app/") {
                l = slug;
                if let Some((_, id)) = KNOWN_APPS.iter().find(|(known, _)| *known == l) {
                    urls.push(format!("https://avatars.githubusercontent.com/in/{id}?s={pixels}"));
                    return;
                }
            }
            let l = l.strip_suffix("[bot]").unwrap_or(l);
            if is_login(l) {
                let url = format!("https://github.com/{l}.png?size={pixels}");
                if !urls.contains(&url) {
                    urls.push(url);
                }
            }
        };
        if let Some(email) = email.filter(|e| e.to_lowercase().ends_with("@users.noreply.github.com")) {
            let login = email.split('@').find(|p| !p.is_empty()).and_then(|local| local.split('+').rfind(|p| !p.is_empty()));
            if let Some(login) = login {
                github(&mut urls, login);
            }
        }
        github(&mut urls, name);
        if let Some(email) = email.filter(|e| gravatar && e.contains('@')) {
            let hash: String = Md5::digest(email.trim().to_lowercase().as_bytes()).iter().map(|b| format!("{b:02x}")).collect();
            urls.push(format!("https://www.gravatar.com/avatar/{hash}?s={pixels}&d=404"));
        }
        urls
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn find(name: &str, email: Option<&str>, gravatar: bool) -> Vec<String> {
        AvatarSource::candidates(name, email, gravatar, 64)
    }

    #[test]
    fn noreply_email_wins_then_name() {
        assert_eq!(
            find("Sam", Some("123+samr@users.noreply.github.com"), false),
            ["https://github.com/samr.png?size=64", "https://github.com/Sam.png?size=64"]
        );
    }

    #[test]
    fn username_like_name_is_used_spaces_are_not() {
        assert_eq!(find("sam-rivera-architect", Some("a@b.co"), false).len(), 1);
        assert!(find("Ann Lee", Some("a@b.co"), false).is_empty());
    }

    #[test]
    fn bot_suffix_stripped() {
        assert_eq!(find("dependabot[bot]", None, false)[0], "https://github.com/dependabot.png?size=64");
    }

    #[test]
    fn gravatar_only_when_enabled() {
        assert!(find("Ann Lee", Some("a@b.co"), false).is_empty());
        let g = find("Ann Lee", Some(" A@B.co "), true);
        assert_eq!(g.len(), 1);
        assert!(g[0].starts_with("https://www.gravatar.com/avatar/"));
        assert!(g[0].contains("d=404"));
        assert_eq!(g, find("Ann Lee", Some("a@b.co"), true));
    }

    #[test]
    fn app_prefix_resolves_known_app_and_user_bots() {
        assert_eq!(find("app/github-actions", None, false)[0], "https://avatars.githubusercontent.com/in/15368?s=64");
        assert_eq!(find("app/dependabot", None, false)[0], "https://github.com/dependabot.png?size=64");
    }
}
