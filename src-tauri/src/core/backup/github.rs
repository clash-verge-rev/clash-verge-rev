use super::{APP_VERSION, write_archive};
use crate::process::AsyncHandler;
use aes_gcm::{
    Aes256Gcm,
    aead::{Aead as _, KeyInit as _},
};
use anyhow::{Context as _, Result, anyhow, bail, ensure};
use base64::{Engine as _, engine::general_purpose::STANDARD};
use reqwest::{Client, Response, StatusCode, Url, header, redirect};
use serde::Deserialize;
use std::{io::Cursor, time::Duration};

#[derive(Deserialize, specta::Type)]
pub struct GitHubBackup {
    repository: String,
    branch: String,
    folder: String,
    token: String,
    passphrase: String,
}

#[derive(Deserialize)]
struct Repository {
    visibility: String,
    default_branch: String,
}

#[derive(Deserialize)]
struct BackupFile {
    sha: String,
    size: usize,
    #[serde(rename = "type")]
    kind: String,
}

struct Destination {
    client: Client,
    repo: Url,
    file: Url,
    branch: String,
}

const MAX_BYTES: usize = 32 * 1024 * 1024;
const SIZE_ERROR: &str = "GitHub backups are limited to 32 MiB";

// Version 1: magic, 16-byte salt, 12-byte nonce, AES-256-GCM ciphertext and tag.
const MAGIC: &[u8] = b"CVR1";
const HEADER_LEN: usize = MAGIC.len() + 16 + 12;

fn cipher(passphrase: &str, salt: &[u8]) -> Aes256Gcm {
    let key = pbkdf2::pbkdf2_hmac_array::<sha2::Sha256, 32>(passphrase.as_bytes(), salt, 600_000);
    Aes256Gcm::new(&key.into())
}

fn encrypt(zip: &[u8], passphrase: &str) -> Result<Vec<u8>> {
    ensure!(zip.len() <= MAX_BYTES - HEADER_LEN - 16, SIZE_ERROR);
    let mut bytes = vec![0; HEADER_LEN];
    bytes[..MAGIC.len()].copy_from_slice(MAGIC);
    getrandom::fill(&mut bytes[MAGIC.len()..])?;
    let (salt, nonce) = bytes[MAGIC.len()..].split_at(16);
    let nonce: &[u8; 12] = nonce.try_into()?;
    let ciphertext = cipher(passphrase, salt)
        .encrypt(nonce.into(), zip)
        .map_err(|_| anyhow!("Could not encrypt backup"))?;
    bytes.extend_from_slice(&ciphertext);
    Ok(bytes)
}

fn decrypt(bytes: &[u8], passphrase: &str) -> Result<Vec<u8>> {
    ensure!(
        bytes.starts_with(MAGIC) && bytes.len() >= HEADER_LEN + 16,
        "Invalid GitHub backup"
    );
    let (header, ciphertext) = bytes.split_at(HEADER_LEN);
    let (salt, nonce) = header[MAGIC.len()..].split_at(16);
    let nonce: &[u8; 12] = nonce.try_into()?;
    cipher(passphrase, salt)
        .decrypt(nonce.into(), ciphertext)
        .map_err(|_| anyhow!("Incorrect passphrase or damaged backup"))
}

fn check(response: Response) -> Result<Response> {
    match response.status() {
        StatusCode::UNAUTHORIZED | StatusCode::FORBIDDEN => bail!("Check the GitHub token and repository permissions"),
        StatusCode::NOT_FOUND => bail!("Check the repository, branch, backup path and token access"),
        StatusCode::CONFLICT => bail!("The branch or backup changed. Check the latest backup before retrying"),
        StatusCode::UNPROCESSABLE_ENTITY => bail!("Check the branch, folder and write permissions"),
        status if status.is_success() => Ok(response),
        status => bail!("GitHub returned {status}"),
    }
}

impl GitHubBackup {
    fn urls(&self) -> Result<(Url, Url)> {
        let repo = self.repository.trim();
        ensure!(
            repo.split('/').count() == 2
                && repo.split('/').all(|s| {
                    !matches!(s, "" | "." | "..") && s.bytes().all(|b| b.is_ascii_alphanumeric() || b"-._".contains(&b))
                }),
            "Enter a GitHub repository in owner/repo format"
        );
        let base = Url::parse(&format!("https://api.github.com/repos/{repo}"))?;
        let mut file = base.clone();
        {
            let mut path = file.path_segments_mut().map_err(|()| anyhow!("Invalid repository"))?;
            path.push("contents");
            let folder = self.folder.trim().trim_matches('/');
            if !folder.is_empty() {
                for part in folder.split('/') {
                    ensure!(
                        !matches!(part, "" | "." | "..") && !part.contains('\\') && !part.chars().any(char::is_control),
                        "Invalid backup folder"
                    );
                    path.push(part);
                }
            }
            path.extend(["clash-verge-rev", "backup.zip.enc"]);
        }
        Ok((base, file))
    }

    async fn connect(&self) -> Result<Destination> {
        let (base, file) = self.urls()?;
        ensure!(!self.token.trim().is_empty(), "Enter a GitHub token");
        ensure!(
            self.passphrase.trim().chars().count() >= 12,
            "Use at least 12 characters for the backup passphrase"
        );
        let mut auth = header::HeaderValue::from_str(&format!("Bearer {}", self.token.trim()))?;
        auth.set_sensitive(true);
        let mut headers = header::HeaderMap::new();
        headers.insert(header::AUTHORIZATION, auth);
        let client = Client::builder()
            .user_agent(format!("clash-verge/{APP_VERSION}"))
            .redirect(redirect::Policy::none())
            .default_headers(headers)
            .timeout(Duration::from_secs(120))
            .build()?;
        let repository: Repository = check(client.get(base.clone()).send().await?)?.json().await?;
        ensure!(repository.visibility == "private", "Choose a private GitHub repository");
        let branch = if self.branch.trim().is_empty() {
            repository.default_branch
        } else {
            self.branch.trim().to_owned()
        };
        Ok(Destination {
            client,
            repo: base,
            file,
            branch,
        })
    }

    pub async fn upload(self) -> Result<()> {
        let target = self.connect().await?;
        let existing = target.current().await?;
        let zip = write_archive(Cursor::new(Vec::new())).await?.into_inner();
        let passphrase = self.passphrase;
        let content =
            AsyncHandler::spawn_blocking(move || encrypt(&zip, &passphrase).map(|data| STANDARD.encode(data)))
                .await??;
        let mut body = serde_json::json!({
            "message": "Back up Clash Verge Rev settings",
            "branch": target.branch,
        });
        body["content"] = content.into();
        if let Some(file) = existing {
            body["sha"] = file.sha.into();
        }
        check(target.client.put(target.file).json(&body).send().await?)?;
        Ok(())
    }

    pub async fn download(self) -> Result<Vec<u8>> {
        let target = self.connect().await?;
        let file = target
            .current()
            .await?
            .context("No GitHub backup found in this branch and folder")?;
        ensure!(file.size <= MAX_BYTES, SIZE_ERROR);
        // Fetch the exact revision, including archives above the Contents API's inline limit.
        let mut blob = target.repo;
        blob.path_segments_mut()
            .map_err(|()| anyhow!("Invalid repository"))?
            .extend(["git", "blobs", &file.sha]);
        let mut response = check(
            target
                .client
                .get(blob)
                .header(header::ACCEPT, "application/vnd.github.raw+json")
                .send()
                .await?,
        )?;
        let mut bytes = Vec::with_capacity(file.size);
        while let Some(chunk) = response.chunk().await? {
            ensure!(bytes.len() + chunk.len() <= file.size, "Invalid GitHub backup size");
            bytes.extend_from_slice(&chunk);
        }
        ensure!(bytes.len() == file.size, "Incomplete GitHub backup");
        let passphrase = self.passphrase;
        AsyncHandler::spawn_blocking(move || decrypt(&bytes, &passphrase)).await?
    }
}

impl Destination {
    async fn current(&self) -> Result<Option<BackupFile>> {
        let mut url = self.file.clone();
        url.query_pairs_mut().append_pair("ref", &self.branch);
        let response = self.client.get(url).send().await?;
        if matches!(response.status(), StatusCode::NOT_FOUND | StatusCode::CONFLICT) {
            return Ok(None);
        }
        let file: BackupFile = check(response)?.json().await?;
        ensure!(file.kind == "file", "Expected a GitHub backup file");
        Ok(Some(file))
    }
}
