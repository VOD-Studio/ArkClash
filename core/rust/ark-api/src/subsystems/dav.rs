use std::{
    fs::File,
    path::{Path, PathBuf},
    time::Duration,
};

use ark_backup_core::{
    archive::MAX_ARCHIVE,
    dav::{DavOperation, DavProgress, DavSettings, workspace_archive},
    error::{StoreError, StoreResult},
};
use ark_ctrl::{ApiError, SETTINGS_LIMIT};
use ark_ruletunnel::RuleTransport;
use axum::{
    body::Body,
    extract::State,
    http::{StatusCode, header},
};
use futures_util::StreamExt;
use rustix::fs::{AtFlags, Mode, OFlags, open, openat, unlinkat};
use serde::Deserialize;
use tokio::{
    io::{AsyncWriteExt, BufWriter},
    task::spawn_blocking,
    time::{Instant, timeout_at},
};
use tokio_util::{io::ReaderStream, sync::CancellationToken};

use super::{ApiResult, Shared, decode, invalid, transport};

const INVALID: &str = "backup_dav_settings";
const BUFFER: usize = 64 << 10;

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct Request {
    boot_id: String,
    work: String,
    action: String,
    dav: Credentials,
}

// 独立库允许旧备份中多余的字段，在线控制面只接受 UI 明确提交的四项。
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Credentials {
    #[serde(flatten)]
    settings: DavSettings,
}

fn changed() -> ApiError {
    ApiError::new(StatusCode::CONFLICT, "backup_changed")
}

fn failure(error: StoreError) -> ApiError {
    ApiError::new(StatusCode::BAD_REQUEST, error.to_user_error())
}

pub(super) async fn run(State(s): State<Shared>, body: Body) -> ApiResult<StatusCode> {
    let request: Request = decode(body, SETTINGS_LIMIT, INVALID).await?;
    let _guard = s.dav.try_lock().map_err(|_| changed())?;
    let view = s.engine.view();
    if !view.status.running || request.boot_id != view.status.boot_id {
        return Err(changed());
    }
    let home = view
        .options
        .home_dir
        .to_str()
        .ok_or_else(|| invalid("backup_io"))?;
    let file = workspace_archive(home, &request.work).map_err(failure)?;
    let operation = DavOperation::new(&request.dav.settings, &request.action).map_err(failure)?;
    let route = transport(&view);
    let cancel = &view.revision_cancel;
    let transfer = execute(
        operation,
        &file,
        &route,
        view.status.forward == "running",
        cancel,
    );
    cancel
        .run_until_cancelled(transfer)
        .await
        .ok_or_else(|| failure(StoreError::DavNetwork))?
        .map_err(failure)?;
    Ok(StatusCode::NO_CONTENT)
}

async fn execute(
    mut operation: DavOperation<'_>,
    file: &Path,
    route: &RuleTransport<'_>,
    forwarding: bool,
    cancel: &CancellationToken,
) -> StoreResult<()> {
    // 待机不按订阅规则选出口，仍走同一个受物理网络保护的拨号器。
    let proxy = if forwarding { "" } else { "DIRECT" };
    loop {
        let mut builder = operation.request();
        let body = if operation.uploading() {
            let (file, size) = upload(file.to_owned()).await?;
            builder = builder.header(header::CONTENT_LENGTH, size);
            Body::from_stream(ReaderStream::with_capacity(file, BUFFER))
        } else {
            Body::empty()
        };
        let request = builder.body(body).map_err(|_| StoreError::DavSettings)?;
        let start = Instant::now();
        let deadline = start + Duration::from_secs(128);
        let response = route
            .request_via(request, cancel, proxy, start + Duration::from_secs(60))
            .await
            .map_err(|_| StoreError::DavNetwork)?;
        match operation.receive(&response)? {
            DavProgress::Continue => (),
            DavProgress::Done => return Ok(()),
            DavProgress::Download(expected) => {
                let save = download(file.to_owned(), Body::new(response.into_body()), expected);
                return timeout_at(deadline, save)
                    .await
                    .map_err(|_| StoreError::DavNetwork)?;
            }
        }
    }
}

fn directory(path: &Path) -> StoreResult<File> {
    let flags = OFlags::RDONLY | OFlags::DIRECTORY | OFlags::CLOEXEC | OFlags::NOFOLLOW;
    open(path.parent().ok_or(StoreError::Io)?, flags, Mode::empty())
        .map(File::from)
        .map_err(|_| StoreError::Io)
}

async fn upload(path: PathBuf) -> StoreResult<(tokio::fs::File, u64)> {
    spawn_blocking(move || {
        let dir = directory(&path)?;
        let flags = OFlags::RDONLY | OFlags::CLOEXEC | OFlags::NOFOLLOW | OFlags::NONBLOCK;
        let input = File::from(
            openat(
                &dir,
                path.file_name().ok_or(StoreError::Io)?,
                flags,
                Mode::empty(),
            )
            .map_err(|_| StoreError::Io)?,
        );
        let meta = input.metadata().map_err(|_| StoreError::Io)?;
        if !meta.is_file() {
            return Err(StoreError::Io);
        }
        if meta.len() >= MAX_ARCHIVE {
            return Err(StoreError::Limit);
        }
        Ok((tokio::fs::File::from_std(input), meta.len()))
    })
    .await
    .map_err(|_| StoreError::Io)?
}

// 只有独占创建成功后才登记清理。即使客户端断开或超时丢弃 Future，也只删除原目录里的本次文件。
struct Pending {
    dir: File,
    path: PathBuf,
    saved: bool,
}

impl Drop for Pending {
    fn drop(&mut self) {
        if !self.saved
            && let Some(name) = self.path.file_name()
        {
            let _ = unlinkat(&self.dir, name, AtFlags::empty());
        }
    }
}

async fn download(path: PathBuf, body: Body, expected: Option<u64>) -> StoreResult<()> {
    let (mut pending, output) = spawn_blocking(move || -> StoreResult<_> {
        let dir = directory(&path)?;
        let flags = OFlags::WRONLY | OFlags::CLOEXEC | OFlags::CREATE | OFlags::EXCL;
        let output = openat(
            &dir,
            path.file_name().ok_or(StoreError::Io)?,
            flags,
            Mode::RUSR | Mode::WUSR,
        )
        .map_err(|_| StoreError::Io)?;
        Ok((
            Pending {
                dir,
                path,
                saved: false,
            },
            File::from(output),
        ))
    })
    .await
    .map_err(|_| StoreError::Io)??;
    let mut output = BufWriter::with_capacity(BUFFER, tokio::fs::File::from_std(output));
    let mut chunks = body.into_data_stream();
    let mut size = 0;
    while let Some(chunk) = chunks.next().await {
        let chunk = chunk.map_err(|_| StoreError::DavResponse)?;
        size += chunk.len() as u64;
        if size >= MAX_ARCHIVE {
            return Err(StoreError::Limit);
        }
        output.write_all(&chunk).await.map_err(|_| StoreError::Io)?;
    }
    if expected.is_some_and(|length| length != size) {
        return Err(StoreError::DavResponse);
    }
    output.flush().await.map_err(|_| StoreError::Io)?;
    output
        .get_ref()
        .sync_all()
        .await
        .map_err(|_| StoreError::Io)?;
    pending.saved = true;
    Ok(())
}

#[cfg(all(test, not(target_env = "ohos")))]
mod tests {
    use super::*;
    use axum::body::Bytes;
    use mahoro_core::{config::parse_and_validate, stats::ConnectionManager, tunnel::Tunnel};
    use tokio::{
        io::AsyncReadExt,
        net::{TcpListener, TcpStream},
        time::timeout,
    };

    #[tokio::test]
    async fn dav_rejects_unknown_or_positional_credentials() {
        let valid = Body::from(
            r#"{"bootId":"boot","work":"backup-1","action":"probe","dav":{"address":"https://example.org","username":"u","password":"secret","fileName":"f"}}"#,
        );
        let request: Request = decode(valid, SETTINGS_LIMIT, INVALID).await.unwrap();
        assert_eq!(request.dav.settings.file_name, "f");
        for dav in [
            r#"{"address":"https://example.org","username":"u","password":"secret","fileName":"f","extra":1}"#,
            r#"["https://example.org","u","secret","f"]"#,
        ] {
            let data =
                format!(r#"{{"bootId":"boot","work":"backup-1","action":"probe","dav":{dav}}}"#);
            let error = decode::<Request>(Body::from(data), SETTINGS_LIMIT, INVALID)
                .await
                .err()
                .unwrap();
            assert_eq!(error.status, StatusCode::BAD_REQUEST);
            assert_eq!(error.message, INVALID);
        }
    }

    async fn head(peer: &mut TcpStream) -> String {
        let mut data = Vec::new();
        while !data.ends_with(b"\r\n\r\n") {
            assert!(data.len() < 4096);
            data.push(peer.read_u8().await.unwrap());
        }
        String::from_utf8(data).unwrap().to_ascii_lowercase()
    }

    #[tokio::test]
    async fn detached_download_bypasses_rules_but_connected_upload_uses_them() {
        let folder = tempfile::tempdir().unwrap();
        let archive = folder.path().join("archive.zip");
        let direct = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let proxy = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let target = direct.local_addr().unwrap();
        let config = parse_and_validate(format!(
            "mode: rule\nfind-process-mode: 'off'\nproxies: [{{name: via, type: http, server: 127.0.0.1, port: {}}}]\nrules: ['MATCH,via']",
            proxy.local_addr().unwrap().port()
        ).as_bytes()).unwrap();
        let tunnel =
            Tunnel::from_validated_config(&config, None, ConnectionManager::new()).unwrap();
        let route = RuleTransport::new(&tunnel, &config.raw, || true);
        let server = async {
            let (mut peer, _) = direct.accept().await.unwrap();
            let request = head(&mut peer).await;
            assert!(request.starts_with("get /dav/arkclash/backup%20file.zip http/1.1\r\n"));
            peer.write_all(b"HTTP/1.1 206 Partial Content\r\nContent-Range: bytes 0-6/7\r\nContent-Length: 7\r\n\r\narchive").await.unwrap();
            for method in ["mkcol", "put"] {
                let (mut peer, _) = proxy.accept().await.unwrap();
                let connect = head(&mut peer).await;
                assert!(connect.starts_with(&format!("connect {target} http/1.1\r\n")));
                assert!(!connect.contains("authorization:"));
                peer.write_all(b"HTTP/1.1 200 OK\r\n\r\n").await.unwrap();
                let request = head(&mut peer).await;
                assert!(request.contains("\r\nauthorization: basic "));
                if method == "mkcol" {
                    assert!(request.starts_with("mkcol /dav/arkclash http/1.1\r\n"));
                    peer.write_all(b"HTTP/1.1 405 Method Not Allowed\r\nContent-Length: 0\r\n\r\n")
                        .await
                        .unwrap();
                } else {
                    assert!(
                        request.starts_with("put /dav/arkclash/backup%20file.zip http/1.1\r\n")
                    );
                    assert!(request.contains("\r\ncontent-length: 7\r\n"));
                    let mut payload = [0; 7];
                    peer.read_exact(&mut payload).await.unwrap();
                    assert_eq!(&payload, b"archive");
                    peer.write_all(b"HTTP/1.1 201 Created\r\nContent-Length: 0\r\n\r\n")
                        .await
                        .unwrap();
                }
            }
        };
        let client = async {
            let settings = DavSettings {
                address: format!("http://{target}/dav/"),
                file_name: "backup file.zip".into(),
                username: "test".into(),
                password: "test".into(),
            };
            let cancel = CancellationToken::new();
            for (action, forwarding) in [("download", false), ("upload", true)] {
                let operation = DavOperation::new(&settings, action).unwrap();
                execute(operation, &archive, &route, forwarding, &cancel)
                    .await
                    .unwrap();
            }
        };
        timeout(Duration::from_secs(5), async {
            tokio::join!(server, client)
        })
        .await
        .unwrap();
    }

    #[tokio::test]
    async fn canceled_or_short_download_is_removed_without_clobbering_existing_files() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("archive.zip");
        let (ready, signal) = tokio::sync::oneshot::channel();
        let body = Body::from_stream(futures_util::stream::once(async move {
            ready.send(()).unwrap();
            std::future::pending::<Result<Bytes, std::io::Error>>().await
        }));
        tokio::select! {
            _ = signal => (),
            _ = download(path.clone(), body, None) => panic!("premature download completion"),
        }
        assert!(!path.exists());
        assert!(matches!(
            download(path.clone(), Body::from("short"), Some(6)).await,
            Err(StoreError::DavResponse)
        ));
        assert!(!path.exists());
        std::fs::write(&path, b"keep").unwrap();
        assert!(matches!(
            download(path.clone(), Body::from("new"), None).await,
            Err(StoreError::Io)
        ));
        assert_eq!(std::fs::read(path).unwrap(), b"keep");
    }
}
