mod archive;
mod pairing;
mod private;

use clap::{Parser, Subcommand};
use serde_json::json;
use std::path::PathBuf;
use std::time::Duration;

type Result<T> = std::result::Result<T, Error>;
#[derive(Debug)]
struct Error {
    code: &'static str,
    message: &'static str,
    exit: u8,
}
fn err(code: &'static str, message: &'static str) -> Error {
    Error { code, message, exit: 1 }
}
fn unavailable() -> Error {
    Error {
        code: "SIGNING_UNIMPLEMENTED",
        message: "Local Apple signing and installation are not implemented. Nothing was installed. Only offline verification and experimental pairing diagnostics are available.",
        exit: 78,
    }
}
fn emit(value: serde_json::Value) {
    println!("{value}");
}
#[derive(Parser)]
#[command(version, about = "Experimental local-only IPA tools. No Apple login or automatic signing.")]
struct Args {
    #[command(subcommand)]
    command: Action,
}
#[derive(Subcommand)]
enum Action {
    /// Verify digest and IPA structure offline. This does not verify Apple signatures.
    Verify {
        #[arg(long)] ipa: PathBuf,
        #[arg(long)] sha256: String,
    },
    /// Signing is deliberately unavailable, exits 78 without reading credentials.
    Install {
        #[arg(long)] ipa: PathBuf,
        #[arg(long)] sha256: String,
        #[arg(long)] state_dir: Option<PathBuf>,
    },
    /// EXPERIMENTAL. Advertise a PIN-protected pairable host using minis-bonjour.
    Pair {
        #[arg(long)] state_dir: PathBuf,
        /// Acknowledge that foreground suspension can prevent first pairing.
        #[arg(long, required = true)] experimental_foreground: bool,
        #[arg(long, default_value_t = 180, value_parser = clap::value_parser!(u64).range(10..=600))]
        timeout_secs: u64,
    },
    /// Verify a saved record and establish TLS/RSD via LocalDevVPN, without installing.
    Probe {
        #[arg(long)] state_dir: PathBuf,
        #[arg(long, default_value_t = 49152, value_parser = clap::value_parser!(u16).range(1..))]
        port: u16,
    },
    /// Import your own existing RemotePairing plist into private local state.
    ImportPairing {
        #[arg(long)] state_dir: PathBuf,
        #[arg(long)] pairing_file: PathBuf,
    },
}
#[tokio::main]
async fn main() -> std::process::ExitCode {
    // Secret-bearing upstream errors/panics must not enter terminal transcripts.
    // No tracing subscriber is registered, and no network logger is initialized.
    std::panic::set_hook(Box::new(|_| {
        eprintln!("Internal failure. Diagnostic details suppressed to protect private state.");
    }));
    match run(Args::parse()).await {
        Ok(()) => std::process::ExitCode::SUCCESS,
        Err(e) => {
            emit(json!({"ok": false, "code": e.code, "message": e.message}));
            std::process::ExitCode::from(e.exit)
        }
    }
}
async fn run(args: Args) -> Result<()> {
    match args.command {
        Action::Install { .. } => Err(unavailable()),
        Action::Verify { ipa, sha256 } => {
            let snapshot = archive::VerifiedIpa::open(&ipa, &sha256)?;
            emit(json!({"ok":true,"stage":"verified_offline","sha256":snapshot.digest,
                "bundle_id":snapshot.bundle_id,"has_signature_files":snapshot.has_signature_files,
                "apple_signature_verified":false,"installed":false}));
            Ok(())
        }
        Action::Pair { state_dir, experimental_foreground: _, timeout_secs } => {
            let state = private::State::open(&state_dir)?;
            let _lock = state.lock()?;
            pairing::pair(&state, Duration::from_secs(timeout_secs)).await
        }
        Action::Probe { state_dir, port } => {
            let state = private::State::open(&state_dir)?;
            let _lock = state.lock()?;
            let connection = pairing::connect(&state, port).await?;
            emit(json!({"ok":true,"stage":"rsd_connected","services":connection.handshake.services.len(),
                "installed":false,"apple_login":false}));
            Ok(())
        }
        Action::ImportPairing { state_dir, pairing_file } => {
            let state = private::State::open(&state_dir)?;
            let _lock = state.lock()?;
            pairing::import(&state, &pairing_file)
        }
    }
}
