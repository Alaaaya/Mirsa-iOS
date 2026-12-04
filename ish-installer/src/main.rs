// Technical output is opt-in, including asynchronous advertisement workers.
static DEBUG: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);
macro_rules! println {
    ($($arg:tt)*) => { if crate::DEBUG.load(std::sync::atomic::Ordering::Relaxed) { std::println!($($arg)*); } };
}
macro_rules! eprintln {
    ($($arg:tt)*) => { if crate::DEBUG.load(std::sync::atomic::Ordering::Relaxed) { std::eprintln!($($arg)*); } };
}
mod diagnostics;
mod screen;
mod terminal;
use idevice::remote_pairing::{
    PAIRABLE_HOST_SERVICE_TYPE, PairableHost, PairableHostInfo, PeerDevice, RpPairingFile,
    RpPairingSocket,
};
mod advertise;
mod auth_read;
mod compat;
mod discovery;
mod ios_ux;
mod read_log;
mod record_store;
mod service_check;
mod test_install;
mod install_protocol;
mod mirsa_update;
mod handoff;
mod setup_transfer;
mod setup_install;
use advertise::Advertisement;
use rand::RngExt;
use std::{
    error::Error,
    fs::{self},
    io::{self, Read, Write},
    os::unix::fs::{PermissionsExt},
    path::Path,
    time::Duration,
};

type Result<T> = std::result::Result<T, Box<dyn Error>>;

fn save_record(
    dir: &Path,
    record: &RpPairingFile,
    host: &PairableHostInfo,
    peer: &PeerDevice,
    old: Option<&[u8]>,
) -> Result<()> {
    // Preserve the upstream top-level fields for existing RpPairingFile readers,
    // plus versioned identity metadata needed by a future Mirsa native importer.
    let mut data: plist::Dictionary = plist::from_bytes(&record.to_bytes())?;
    if record.peer_public_key.is_none() || record.peer_identifier.as_deref() != Some(&peer.account_id) {
        return Err("authenticated peer pin missing".into());
    }
    data.insert("mirsa_schema".into(), plist::Value::Integer(2.into()));
    let mut host_data = plist::Dictionary::new();
    for (key, value) in [
        ("identifier", &host.identifier),
        ("udid", &host.udid),
        ("name", &host.name),
        ("model", &host.model),
    ] {
        host_data.insert(key.into(), plist::Value::String(value.clone()));
    }
    host_data.insert("alt_irk".into(), plist::Value::Data(host.alt_irk.to_vec()));
    host_data.insert(
        "wire_protocol_version".into(),
        plist::Value::Integer(host.wire_protocol_version.into()),
    );
    data.insert("mirsa_host".into(), plist::Value::Dictionary(host_data));
    let mut peer_data = plist::Dictionary::new();
    for (key, value) in [
        ("account_id", &peer.account_id),
        ("udid", &peer.remotepairing_udid),
        ("name", &peer.name),
        ("model", &peer.model),
    ] {
        peer_data.insert(key.into(), plist::Value::String(value.clone()));
    }
    peer_data.insert("alt_irk".into(), plist::Value::Data(peer.alt_irk.clone()));
    data.insert("mirsa_peer".into(), plist::Value::Dictionary(peer_data));
    let mut bytes = Vec::new();
    plist::to_writer_xml(&mut bytes, &data)?;

    record_store::publish(dir, &bytes, old)?;
    Ok(())
}

#[tokio::main(flavor = "current_thread")]
async fn main() {
    DEBUG.store(
        std::env::args().any(|a| a == "--debug"),
        std::sync::atomic::Ordering::Relaxed,
    );
    if let Err(err) = run().await {
        if std::env::args().any(|a| {
            a == "--diagnose-device"
                || a == "--read-device"
                || a == "--setup-info" || a == "--install-setup-verified" || a == "--setup-secure-transfer"
                || a == "--check-services"
                || a == "--find-mirsa"
                || (a == "--test-info" || a == "--mirsa-update-info")
                || (a == "--install-test" || a == "--install-mirsa-update")
        }) {
            std::eprintln!("ما اكتمل اختبار الاتصال. ملف الاقتران ما تغيّر.");
            // Only our typed, fixed-vocabulary installation diagnostic crosses stderr.
            if std::env::args().any(|a| a == "--install-test" || a == "--install-mirsa-update" || a == "--mirsa-update-info" || a == "--setup-info" || a == "--install-setup-verified" || a == "--setup-secure-transfer") {
                if let Some(e) = err.downcast_ref::<install_protocol::InstallFailure>() {
                    std::eprintln!("MIRSA_INSTALL_V1 substage={} class={} protocol={}",canonical_setup_substage(e.substage),e.class,e.protocol);
                    if let Some(d)=&e.preflight {std::eprintln!("MIRSA_PREFLIGHT_V1 reason={} component={} team={}",d.reason,d.component,d.team);}
                } else {
                    std::eprintln!("MIRSA_INSTALL_V1 substage=install-connection class=ConnectionError protocol=none");
                }
            }
            if std::env::args().any(|a| (a == "--test-info" || a == "--mirsa-update-info") || (a == "--install-test" || a == "--install-mirsa-update")) {
                std::eprintln!("هالتجربة عبر Wi-Fi فقط. وصّل Wi-Fi وشغّل LocalDevVPN. لازم ملف اقتران آمن schema2؛ القديم بده إعادة اقتران صريحة بدون Apple ID.");
            } else { std::eprintln!("تأكد إن LocalDevVPN شغّال وجرّب مرة تانية."); }
            std::eprintln!("تفاصيل الاختبار بملف ~/.mirsa/read-device-debug.log");
        } else {
            let _ = err; // No device-controlled payloads, PINs or keys.
            std::eprintln!("توقف الاقتران الآمن. ما صار تسجيل دخول Apple ID أو تثبيت.");
            std::eprintln!("أعد أمر الاقتران لتوليد رمز جديد، بدون Apple ID.");
        }
        std::process::exit(1);
    }
}

// Canonical intake vocabulary only. The Setup-only strings are local code, never data.
fn canonical_setup_substage(s:&str)->&str {
 match s {
  "setup-info"=>"install-proxy-checkin",
  "setup-groups-unreadable"|"setup-groups-malformed"|"setup-groups-duplicate"=>"install-preflight",
  "setup-install-validate"|"setup-input"|"setup-identity"=>"install-validate",
  "setup-clock"|"setup-deadline"=>"install-total",
  "setup-vend"=>"handoff-vend",
  "setup-readonly"=>"install-validate",
  _ if s.starts_with("setup-")=>"install-helper",
  _=>s,
 }
}

async fn run() -> Result<()> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if args.first().is_some_and(|a|a=="--setup-secure-transfer" || a=="--install-setup-verified" || a=="--setup-info") {
        if !valid_signcheck_args(&args) {return Err("Setup transfer accepts one protected input".into())}
        #[cfg(feature="readonly")]
        if args[0]!="--setup-info" {return Err("Setup write unavailable in readonly mode".into())}
        #[cfg(feature="readonly")]
        {
            let dir=Path::new(&std::env::var("HOME")?).join(".mirsa");
            return tokio::time::timeout(Duration::from_secs(160),auth_read::run_wifi(&dir)).await?;
        }
        #[cfg(not(feature="readonly"))]
        {
            let dir=Path::new(&std::env::var("HOME")?).join(".mirsa");
            return tokio::time::timeout(Duration::from_secs(160),auth_read::run_wifi(&dir)).await?;
        }
    }
    // Standalone read-only diagnostic. No mixing with write/account modes.
    if args.iter().any(|a| a == "--diagnose-device") {
        if args.len() != 1 {
            return Err("diagnostic mode accepts no other arguments".into());
        }
        let dir = Path::new(&std::env::var("HOME")?).join(".mirsa");
        return tokio::time::timeout(Duration::from_secs(160), auth_read::run(&dir, false, false))
            .await?;
    }
    if args.iter().any(|a| (a == "--test-info" || a == "--mirsa-update-info") || (a == "--install-test" || a == "--install-mirsa-update")) {
        if !valid_signcheck_args(&args) { return Err("standalone Wi-Fi mode accepts one operation only".into()); }
        let dir = Path::new(&std::env::var("HOME")?).join(".mirsa");
        let budget = if (args[0] == "--install-test" || args[0] == "--install-mirsa-update") {480} else {160};
        return match tokio::time::timeout(Duration::from_secs(budget), auth_read::run_wifi(&dir)).await {
            Ok(v) => v,
            Err(_) if (args[0] == "--install-test" || args[0] == "--install-mirsa-update") => Err(install_protocol::failure("install-total", "TimeoutError").into()),
            Err(e) => Err(e.into()),
        };
    }
    if args == ["--capabilities"] {
        std::println!("{}", install_protocol::CAPABILITIES);
        return Ok(());
    }
    if args.iter().any(|a| a == "--version") {
        std::println!("Mirsa pairing probe 0.3.3 ({})", std::env::consts::ARCH);
        return Ok(());
    }
    if args.iter().any(|a| {
        a == "--diagnose-device"
            || a == "--read-device"
            || a == "--check-services"
            || a == "--find-mirsa"
            || (a == "--test-info" || a == "--mirsa-update-info")
            || (a == "--install-test" || a == "--install-mirsa-update")
    }) {
        let dir = Path::new(&std::env::var("HOME")?).join(".mirsa");
        return tokio::time::timeout(
            std::time::Duration::from_secs(160),
            auth_read::run(
                &dir,
                args.iter().any(|a| a == "--check-services"),
                args.iter().any(|a| a == "--find-mirsa"),
            ),
        )
        .await?;
    }
    let repair = args == ["--re-pair-secure"];
    if !repair && args != ["--pair-secure"] {
        return Err("use --pair-secure or --re-pair-secure only".into());
    }
    let seconds: u64 = std::env::var("MIRSA_PROBE_SECONDS")
        .unwrap_or_else(|_| "300".into())
        .parse()?;
    if !(1..=300).contains(&seconds) {
        return Err("MIRSA_PROBE_SECONDS must be 1..300".into());
    }
    let home = std::env::var("HOME")?;
    let dir = Path::new(&home).join(".mirsa");
    let _lease = record_store::lease(&dir)?;
    let old = if repair {
        let bytes = record_store::snapshot(&dir)?;
        let _: RpPairingFile = RpPairingFile::from_bytes(&bytes)?;
        std::println!("إعادة اقتران آمنة فقط، بدون Apple ID أو تثبيت. الملف القديم إله نسخة احتياطية بعد النجاح.");
        Some(bytes)
    } else {
        if fs::symlink_metadata(dir.join("pairing.plist")).is_ok() {
            return Err("existing record requires explicit --re-pair-secure".into());
        }
        None
    };
    let old_peer_udid = old.as_ref().map(|bytes| -> Result<String> {
        let root: plist::Dictionary = plist::from_bytes(bytes)?;
        Ok(root.get("mirsa_peer").and_then(plist::Value::as_dictionary)
            .and_then(|p|p.get("udid")).and_then(plist::Value::as_string)
            .filter(|s|!s.is_empty()).ok_or("legacy device identity missing")?.to_string())
    }).transpose()?;
    diagnostics::init_file(&dir)?;
    idevice::remote_pairing::set_pairing_observer(diagnostics::record);
    diagnostics::record("probe started; waiting for incoming TCP");
    let _terminal = terminal::Terminal::enter()?;
    discovery::browse();
    let listener = discovery::listener()?;
    let port = listener.local_addr()?.port();
    diagnostics::record(&format!(
        "listener bound={} SRV advertised_port={port}",
        listener.local_addr()?
    ));
    let pin = format!("{:06}", rand::rng().random_range(0..1_000_000));
    let suffix = format!("{:04X}", rand::rng().random_range(0..=65535u32));
    let host_name = format!("Mirsa {suffix}");
    let record = RpPairingFile::generate(&host_name);
    let host_info = PairableHostInfo::generate(&host_name, "Mac17,7");
    let saved_host_info = host_info.clone();
    let hostname = format!("Mirsa-{suffix}.local.");
    let txt = host_info.mdns_txt_records(&record.identifier);

    // Flush the code before registering or accepting a connection.
    println!("مرسى، اختبار الاقتران فقط");
    println!("رمز الاقتران");
    println!("\n    {pin}\n");
    let copied = ios_ux::copy_pin(&pin);
    println!("شغّل LocalDevVPN واسمح لـ iSH بالوصول للشبكة المحلية.");
    println!("الاقتران لا يشترط Wi-Fi. افتح الإعدادات، الخصوصية والأمان، نمط المطور.");
    println!("اختر Pair with Mirsa وأدخل الرمز الظاهر أعلاه.");
    println!("الاختبار ينتظر خمس دقائق كحد أقصى. ارجع إلى iSH لرؤية النتيجة.");
    println!("TCP port {port}");
    io::stdout().flush()?;
    diagnostics::start();
    eprintln!(
        "اختبار اختياري بعد مراقبة الوضع كما هو: طفي Wi-Fi وشغله مرة واحدة، تأكد LocalDevVPN متصل، ارجع واضغط Enter ثم افتح نمط المطور. هاد اختبار تحديث الاكتشاف، مو دليل إن الاقتران يحتاج Wi-Fi."
    );

    let advertisement = Advertisement::start(&record.identifier, &hostname, port, &txt)?;
    let caption = if copied {
        "منسوخ، الصقه بالإعدادات"
    } else {
        "احفظ الكود، واكتبه بالإعدادات"
    };
    let caption = &format!(
        "{caption}\nإذا ما ظهر الزر، طفي Wi-Fi وانتقل للبيانات\nارجع لهون واكبس Enter، بعدها شغّل Wi-Fi\nتأكد LocalDevVPN متصل وافتح نمط المطور\nاكبس Enter لإعادة الإرسال، q للخروج"
    );
    screen::show(&pin, caption);
    ios_ux::try_open_settings();
    let (enter_tx, mut enter_rx) = tokio::sync::mpsc::channel::<bool>(8);
    let (quit_tx, mut quit_rx) = tokio::sync::mpsc::channel::<()>(1);
    std::thread::spawn(move || {
        let mut input = std::io::stdin().lock();
        let mut byte = [0u8; 1];
        while matches!(input.read(&mut byte), Ok(1)) {
            match byte[0] {
                3 | b'q' | b'Q' => {
                    let _ = quit_tx.try_send(());
                    break;
                }
                b'\r' | b'\n' => {
                    let _ = enter_tx.try_send(true);
                }
                _ => {}
            }
        }
    });
    let monitor = async {
        let mut status = discovery::TunnelStatus::default();
        loop {
            // A dedicated blocking job keeps the pairing listener responsive.
            let reachable = tokio::task::spawn_blocking(discovery::check_tunnel)
                .await
                .unwrap_or(false);
            match status.observe(reachable) {
                Some(false) => screen::show(
                    &pin,
                    "تعذّر الوصول للاتصال\nافتح LocalDevVPN وفعّل الاتصال\nاكبس Enter لإعادة الإرسال، q للخروج",
                ),
                Some(true) => {
                    advertisement.refresh();
                    discovery::browse();
                    screen::show(&pin, caption);
                }
                None => {}
            }
            tokio::select! {
                _ = tokio::time::sleep(Duration::from_secs(2)) => {},
                Some(_) = enter_rx.recv() => {
                    advertisement.refresh();
                    discovery::browse();
                    screen::show(&pin, caption);
                }
            }
        }
    };
    let result: Result<()> = tokio::select! {
        _ = monitor => unreachable!(),
        Some(()) = quit_rx.recv() => Err("تم إيقاف الاختبار.".into()),
        r = async {
            loop {
                let (stream, peer_addr) = listener.accept().await?;
                diagnostics::record(&format!("TCP accepted peer={} local={:?}; handshake starting", peer_addr, stream.local_addr()));
                if !discovery::pairing_source_allowed(peer_addr.ip()) {
                    diagnostics::record("TCP rejected: source outside fixed local-route allowlist");
                    return Err("unexpected pairing source".into());
                }
                let socket = RpPairingSocket::new_device(stream);
                let mut host = PairableHost::new(socket, host_info.clone()).with_setup_pin(pin.clone())?;
                let mut attempt_record = record.clone();
                let attempt = tokio::time::timeout(Duration::from_secs(120),
                    host.accept(&mut attempt_record, |_| async {})).await;
                match attempt {
                    Ok(Ok(peer)) => {
                        if old_peer_udid.as_ref().is_some_and(|id|id != &peer.remotepairing_udid) {
                            return Err("re-paired device differs from saved device; old record preserved".into());
                        }
                        diagnostics::record("SRP M6 sent; authenticated peer identity validated; saving trust record");
                        save_record(&dir, &attempt_record, &saved_host_info, &peer, old.as_deref())?;
                        diagnostics::record("trust record saved; pairing successful");
                        break;
                    }
                    Ok(Err(_)) => return Err("pairing failed; single-use code expired".into()),
                    Err(_) => return Err("pairing timeout; single-use code expired".into()),
                }
            }
            std::println!("تم الاقتران الآمن وحفظ مفتاح التحقق للآيفون. الملف القديم محفوظ كنسخة احتياطية.");
            std::println!("ما صار تسجيل دخول Apple ID أو تثبيت.");
            Ok(())
        } => r,
        _ = tokio::time::sleep(Duration::from_secs(seconds)) => {
            Err("انتهت مهلة الاختبار بدون اكتمال الاقتران.".into())
        },
        _ = tokio::signal::ctrl_c() => {
            Err("تم إيقاف الاختبار.".into())
        }
    };
    diagnostics::record(if result.is_ok() {
        "probe result success"
    } else {
        "probe result error (see last recorded stage)"
    });
    screen::show(
        &pin,
        if result.is_ok() {
            "تم الاقتران بنجاح"
        } else {
            "توقف الاختبار، أعده مع --debug للتفاصيل"
        },
    );
    result
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::net::TcpListener;
    async fn srp_attempt(client_pin: &str) -> (String, String) {
        use idevice::remote_pairing::{RemotePairingClient, RpPairingSocketProvider};
        let listener = TcpListener::bind(("127.0.0.1", 0)).await.unwrap();
        let addr = listener.local_addr().unwrap();
        let server = async {
            let (stream, _) = listener.accept().await.unwrap();
            let mut record = RpPairingFile::generate("Mirsa");
            let mut responder = PairableHost::new(
                RpPairingSocket::new_device(stream),
                PairableHostInfo::generate("Mirsa", "Mac17,7"),
            )
            .with_setup_pin("123456".into())
            .unwrap();
            responder
                .accept(&mut record, |_| async {})
                .await
                .unwrap_err()
                .to_string()
        };
        let client = async {
            let stream = tokio::net::TcpStream::connect(addr).await.unwrap();
            let mut socket = RpPairingSocket::new(stream);
            socket
                .send_plain(
                    serde_json::json!({
                        "request":{"_0":{"handshake":{"_0":{
                            "hostOptions":{"attemptPairVerify":false},"wireProtocolVersion":26
                        }}}}
                    }),
                    0,
                )
                .await
                .unwrap();
            socket.recv_plain().await.unwrap();
            let mut client = RemotePairingClient::new(socket, "test-device");
            let mut record = RpPairingFile::generate("test-device");
            // Upstream initiating client sends no remotepairing_udid in M5.
            // Reaching that specific parser error proves SRP + M5 decryption,
            // not completion of pairing with a real iPhone.
            client
                .pair(&mut record, || async { client_pin.to_string() })
                .await
                .unwrap_err()
                .to_string()
        };
        tokio::time::timeout(Duration::from_secs(30), async {
            tokio::join!(server, client)
        })
        .await
        .unwrap()
    }

    #[tokio::test(flavor = "current_thread")]
    async fn correct_pin_reaches_decrypted_identity() {
        let (server, _) = srp_attempt("123456").await;
        assert!(server.contains("remotepairing_udid"), "{server}");
    }

    #[tokio::test(flavor = "current_thread")]
    async fn wrong_pin_is_rejected_before_identity() {
        let (server, _) = srp_attempt("654321").await;
        assert!(!server.contains("remotepairing_udid"), "{server}");
        assert!(server.to_lowercase().contains("srp"), "{server}");
    }

    #[test]
    fn private_record_roundtrip_no_overwrite() {
        let dir = std::env::temp_dir().join(format!("mirsa-probe-test-{}", std::process::id()));
        assert!(!dir.exists());
        let mut rec = RpPairingFile::generate("test");
        let key = RpPairingFile::generate("peer");
        rec.peer_public_key = Some(key.e_public_key);
        rec.peer_identifier = Some("test-account".into());
        rec.alt_irk = Some(vec![1;16]);
        let _lease = record_store::lease(&dir).unwrap();
        let host = PairableHostInfo::generate("Mirsa", "Mac17,7");
        let peer = PeerDevice {
            account_id: "test-account".into(),
            alt_irk: vec![1; 16],
            model: "test".into(),
            name: "test-device".into(),
            remotepairing_udid: "test-udid".into(),
        };
        save_record(&dir, &rec, &host, &peer, None).unwrap();
        let path = dir.join("pairing.plist");
        assert_eq!(
            fs::metadata(&path).unwrap().permissions().mode() & 0o777,
            0o600
        );
        let parsed = RpPairingFile::from_bytes(&fs::read(&path).unwrap()).unwrap();
        assert_eq!(parsed.private_key_bytes(), rec.private_key_bytes());
        let metadata: plist::Dictionary = plist::from_bytes(&fs::read(&path).unwrap()).unwrap();
        assert_eq!(metadata["mirsa_schema"].as_unsigned_integer(), Some(2));
        assert_eq!(
            metadata["mirsa_peer"].as_dictionary().unwrap()["udid"].as_string(),
            Some("test-udid")
        );
        let before = fs::read(&path).unwrap();
        assert!(save_record(&dir, &RpPairingFile::generate("other"), &host, &peer, None).is_err());
        assert_eq!(fs::read(path).unwrap(), before);
        fs::remove_dir_all(dir).unwrap();
    }
}

fn valid_signcheck_args(args: &[String]) -> bool {
    match args {
        [flag,path,snapshot] if flag == "--install-setup-verified" => [path,snapshot].iter().all(|v|!v.is_empty() && !v.starts_with("--")),
        [flag,path] if flag == "--setup-info" => !path.is_empty() && !path.starts_with("--"),
        [flag,path] if flag == "--setup-secure-transfer" => !path.is_empty() && !path.starts_with("--"),
        [flag,path] if flag == "--mirsa-update-info" => !path.is_empty() && !path.starts_with("--"),
        [flag,path,snapshot] if flag == "--install-mirsa-update" => !path.is_empty() && !path.starts_with("--") && !snapshot.is_empty() && !snapshot.starts_with("--"),
        [flag,path,snapshot,h,session] if flag == "--install-mirsa-update" && h == "--handoff" => [path,snapshot,session].iter().all(|v|!v.is_empty() && !v.starts_with("--")),
        [flag, path] if flag == "--test-info" => !path.is_empty() && !path.starts_with("--"),
        [flag, path, bundle] if flag == "--install-test" => !path.is_empty() && !path.starts_with("--") && crate::test_install::allowed(bundle),
        _ => false,
    }
}
#[cfg(test)]
mod wifi_cli_tests {
    #[test]
    fn exact_standalone_operations_only() {
        for args in [vec!["--setup-info","/tmp/private.plist"],vec!["--install-setup-verified","/tmp/setup.ipa","/tmp/snapshot.plist"],vec!["--setup-secure-transfer","/tmp/private.json"],vec!["--test-info","/tmp/private.plist"],vec!["--install-test","/tmp/test.ipa","com.alaa.mirsa.signcheck.ABCDE12345"]] {
            assert!(super::valid_signcheck_args(&args.iter().map(|s|s.to_string()).collect::<Vec<_>>()));
        }
        assert!(super::valid_signcheck_args(&["--install-mirsa-update","/tmp/a.ipa","/tmp/s.plist","--handoff","/tmp/h.plist"].iter().map(|s|s.to_string()).collect::<Vec<_>>()));
        for bad in [vec!["--setup-info","x","--setup-secure-transfer","y"],vec!["--setup-secure-transfer","x","--handoff","y"],vec!["--install-setup-verified","x"],vec!["--install-setup-verified","x","y","--handoff","z"],vec!["--install-mirsa-update","/tmp/a.ipa","/tmp/s.plist","--handoff"],vec!["--install-mirsa-update","/tmp/a.ipa","/tmp/s.plist","--other","/tmp/h"],vec!["--install-mirsa-update","/tmp/a.ipa","/tmp/s.plist","--handoff","--debug"]] {
            assert!(!super::valid_signcheck_args(&bad.iter().map(|s|s.to_string()).collect::<Vec<_>>()));
        }
        for args in [vec!["--test-info"],vec!["--test-info","--re-pair-secure"],vec!["--test-info","x","--read-device"],vec!["--install-test","x","com.alaa.mirsa.S72V3W2Y49"],vec!["--install-test","x","com.alaa.mirsa.signcheck.ABCDE12345","--pair-secure"]] {
            assert!(!super::valid_signcheck_args(&args.iter().map(|s|s.to_string()).collect::<Vec<_>>()));
        }
    }
}
