import argparse
import ctypes
import json
import os
import shlex
import sys
import threading
from . import __version__
from .api import Session, make_server
from .errors import BoundaryError
from .handoff import remove_orphaned_workspaces
from .runtime import doctor, require_installer
from .security import StateStore


def open_navigator(url):
    # a-Shell native command already linked into the current process. This is
    # NOT subprocess, os.system, a new executable or a WASM program.
    lib = ctypes.CDLL(None)
    try:
        command = lib.ios_system
    except AttributeError as exc:
        raise BoundaryError("a-Shell internalbrowser is unavailable; no URL/token was printed") from exc
    command.argtypes = [ctypes.c_char_p]
    command.restype = ctypes.c_int
    if command(("internalbrowser " + shlex.quote(url)).encode()) != 0:
        raise BoundaryError("a-Shell could not open its local navigator")


def wizard(language="ar", directory=None, auto_open=False):
    ar = language == "ar"
    store = StateStore(directory)
    # Own pid, so a later install can stop this wizard before starting a new
    # one (a stale server would answer with the old page otherwise).
    from pathlib import Path
    pid_path = Path.home() / ".mirsa-installer" / "wizard.pid"
    try:
        pid_path.parent.mkdir(parents=True, exist_ok=True)
        pid_path.write_text(str(os.getpid()))
    except Exception:
        pid_path = None
    # Fallback: if install.sh could not record the build (BUILD file missing),
    # write it here from the env vars install.sh passes (head + payload hash).
    # The wizard already created the directory for the pidfile above.
    try:
        build_path = Path.home() / ".mirsa-installer" / "BUILD"
        if not build_path.exists():
            head = os.environ.get("MIRSA_BUILD_HEAD", "")
            payload = os.environ.get("MIRSA_BUILD_PAYLOAD", "")
            if head or payload:
                build_path.write_text("head=%s\npayload=%s\n" % (head, payload))
    except Exception:
        pass
    with store.locked():
        remove_orphaned_workspaces(store.path)
        session = Session(store.path)
        from .api import read_build_info, read_web_asset
        build = read_build_info()
        build_label = ""
        if build.get("head"):
            build_label = " — head " + build["head"][:7]
        if build.get("payload"):
            build_label += " — payload " + build["payload"][:7]
        _data, _source = read_web_asset("index.html")
        if _data is None:
            searched = []
            read_web_asset("index.html", searched)
            print("صفحة الواجهة مو موجودة. دوّرت هون: %s. أعد تثبيت الحزمة." % "; ".join(searched) if ar else
                  "Wizard page missing. Searched: %s. Reinstall the package." % "; ".join(searched))
        server = make_server(session, port=session.port)
        worker = threading.Thread(target=server.serve_forever, daemon=True)
        worker.start()
        # Persist the actual bound port with the token, so a later `mirsa`
        # run reopens the SAME session on the SAME port and the page (which
        # kept the token in storage) reconnects to it.
        session.save(port=server.server_port)
        url = "http://127.0.0.1:" + str(server.server_port) + "/?token=" + session.token
        # Fresh port, verified ours: ask the server for its own state (with
        # this session's token) and confirm it answers (a stale server on
        # the same port would fail the token check).
        try:
            import urllib.request
            req = urllib.request.Request(
                "http://127.0.0.1:" + str(server.server_port) + "/api/state",
                headers={"Authorization": "Bearer " + session.token})
            check = urllib.request.urlopen(req, timeout=5)
            _ok = check.status == 200
        except Exception:
            _ok = False
        print("Mirsa " + __version__ + build_label + " — port " + str(server.server_port) + (" — verified" if _ok else " — NOT VERIFIED"))
        if session.restored:
            # iOS may have suspended/killed the previous wizard in the
            # background; the session (same token, same port) is restored
            # so the page reconnects instead of showing "session ended".
            print("رجّعت الجلسة السابقة (نفس التوكن ونفس البورت). الصفحة بتعيد الاتصال لحالها." if ar else
                  "Restored the previous session (same token, same port). The page reconnects by itself.")
        print("كمّل من الصفحة: دخول Apple ID، بعدين التجهيز والتوقيع والتثبيت." if ar else "Continue on the page: Apple ID login, then provisioning, signing and install.")
        # Setup steps (Developer Mode, LocalDevVPN, Local Network, keep
        # a-Shell open) live in the wizard page checklist, not the terminal.
        if auto_open:
            try:
                open_navigator(url)
            except BoundaryError:
                print("ما قدرت افتح المتصفح الداخلي. شغّل mirsa من a-Shell." if ar else
                      "Cannot open the internal navigator. Run mirsa inside a-Shell.")
            print("الصفحة انفتحت. اضغط Ctrl+C للإغلاق." if ar else "Page opened. Press Ctrl+C to close.")
        else:
            print("اضغط Return لفتح الصفحة. quit للإغلاق، log للتشخيص." if ar else
                  "Press Return to open the navigator. quit closes; log shows safe diagnostics.")
        try:
            while True:
                try:
                    text = input().strip()
                except EOFError:
                    if auto_open:
                        # stdin is the curl pipe (EOF after the script): keep
                        # serving until Ctrl+C instead of exiting at once.
                        threading.Event().wait()
                    break
                if text == "quit":
                    break
                if text == "log":
                    # Fixed event codes only, no account/password/pairing/token values.
                    for event in list(session.events):
                        print(event["code"])
                elif not text:
                    try:
                        open_navigator(url)
                    except BoundaryError:
                        print("ما قدرت افتح المتصفح الداخلي. شغّل mirsa من a-Shell." if ar else
                              "Cannot open the internal navigator. Run mirsa inside a-Shell.")
                else:
                    print("Return / quit / log")
        finally:
            server.shutdown()
            server.server_close()
            worker.join(timeout=3)
            if session.downloaded:
                session.downloaded.unlink(missing_ok=True)
            if getattr(session, "signed_ipa", None):
                # The signed IPA embeds the handoff secrets; never leave
                # it on disk after the wizard exits.
                Path(session.signed_ipa).unlink(missing_ok=True)
            remove_orphaned_workspaces(store.path)
            if pid_path is not None:
                try:
                    pid_path.unlink(missing_ok=True)
                except Exception:
                    pass


def _pin_from_stdin():
    try:
        pin = input("PIN (6 digits shown on the iPhone): ").strip()
    except EOFError:
        raise BoundaryError("No PIN entered")
    if len(pin) != 6 or not pin.isdigit():
        raise BoundaryError("PIN must be 6 digits")
    return pin


def _open_session(args):
    """Build a DeviceSession from CLI args (pairing file loaded or created)."""
    from .device import DeviceSession
    from .pairing import RpPairingFile, generate_pairing_file

    if args.pairing_file:
        pairing_file = RpPairingFile.load(args.pairing_file)
    else:
        pairing_file = generate_pairing_file(args.label)
    session = DeviceSession(args.host, args.pairing_port, pairing_file, args.label)
    return session, pairing_file


def pair_command(args):
    from .device import DeviceSession, save_device  # noqa: F401  (kept for clarity)
    session, pairing_file = _open_session(args)
    try:
        port = session.pair()
        print("Paired. Tunnel port: %d" % port)
        print("UDID: %s" % session.open_services())
        # Remember the working address so the wizard's one-button run
        # reconnects without asking for the port again.
        save_device(Path.home() / "Documents" / ".mirsa-installer",
                    args.host, args.pairing_port, session.udid)
        if args.pairing_file:
            pairing_file.save(args.pairing_file)
            print("Pairing file saved: %s" % args.pairing_file)
        else:
            print("Pairing file (save it for next time):")
            print(pairing_file.to_bytes().decode("utf-8"))
    finally:
        session.close()
    return 0


def install_device_command(args):
    session, pairing_file = _open_session(args)
    try:
        session.pair(_pin_from_stdin)
        session.open_services()
        print("Device: %s" % session.udid)
        result = session.install_ipa(
            args.ipa,
            upload_progress=lambda done, total: print("Upload %d/%d" % (done, total)),
            install_progress=lambda pct: print("Install %d%%" % pct),
        )
        print("Installed: %s" % result.get("Status"))
        if args.pairing_file:
            pairing_file.save(args.pairing_file)
    finally:
        session.close()
    return 0


def _build_account(args):
    """Server pick + explicit consent + anisette provider + GrandSlam +
    AppleAccount. Returns (account, provider). The caller runs login()."""
    from .anisette import (servers, consent_record, DISCLOSURE,
                          RemoteV3AnisetteProvider, NeedsProvisioning,
                          IncorrectlyProvisioned)
    from .grandslam import GrandSlam, AppleAccount
    from .security import StateStore
    ar = args.lang == "ar"
    email = args.email
    if not email:
        raise BoundaryError("An Apple ID email is required (--email)")
    store = StateStore(args.state_dir)
    server_url = args.server
    if not server_url:
        print(DISCLOSURE[args.lang])
        found = servers()
        if not found:
            raise BoundaryError("No anisette server discovered")
        for i, s in enumerate(found):
            print("%d. %s (%s)" % (i + 1, s.get("name", ""), s["url"]))
        try:
            choice = int(input("Server number: " if not ar else "رقم السيرفر: ").strip())
            server_url = found[choice - 1]["url"]
        except (ValueError, IndexError):
            raise BoundaryError("Invalid server choice") from None
    # Explicit consent, typed by the user (never assumed).
    print(DISCLOSURE[args.lang])
    answer = input("Type I AGREE / اكتب موافق: ").strip()
    consent_record(server_url, answer, language=args.lang)
    provider = RemoteV3AnisetteProvider(server_url, store)
    info = provider.get_client_info()
    gs = GrandSlam(client_info=info["client_info"], user_agent=info["user_agent"])
    # Provision anisette if needed (up to 3 attempts, like isideload).
    for attempt in range(3):
        try:
            provider.get_anisette_data()
            break
        except NeedsProvisioning:
            provider.provision(gs)
        except IncorrectlyProvisioned:
            provider.provision(gs, force_reset=True)
    else:
        raise BoundaryError("Anisette provisioning did not complete")
    return AppleAccount(email, provider, grandslam=gs), provider


def _two_factor_prompt(state):
    print("Apple needs: %s" % state.kind)
    if state.kind == "needs_device_2fa":
        reply = input("Send the code to a trusted device? (devices/abort): ").strip().lower()
        return "devices" if reply == "devices" else "abort"
    if state.kind in ("needs_device_2fa_verification", "needs_sms_2fa_verification"):
        code = input("6-digit code (or resend/abort): ").strip()
        if code.lower() == "resend":
            return "resend"
        if code.lower() == "abort":
            return "abort"
        return "code:" + code
    if state.kind == "needs_sms_2fa":
        for n in state.numbers:
            print("  %s: %s (last two %s)" % (n.get("id"), n.get("numberWithDialCode"), n.get("lastTwoDigits")))
        choice = input("SMS number id (or abort): ").strip()
        return "sms:" + choice if choice.isdigit() else "abort"
    return "abort"


def apple_login_command(args):
    """Headless Apple ID login (device test path for Part 2).

    Reads the password from the terminal (never from argv), discovers a
    consented anisette server, provisions anisette if needed, runs the
    SRP login + 2FA state machine (2FA code read from stdin), and
    derives the xcode app token. Nothing is written to disk except the
    anisette state plist (device attestation, no account data). The
    password, SPD and tokens live in RAM only, for this run.
    """
    import getpass
    ar = args.lang == "ar"
    password = getpass.getpass("Apple password: " if not ar else "كلمة سر آبل: ")
    if not password:
        raise BoundaryError("Apple password required")
    account, provider = _build_account(args)
    try:
        state = account.login(password, two_factor_callback=_two_factor_prompt)
    finally:
        password = None
    first, last = account.get_name()
    print("Logged in as %s %s." % (first, last) if not ar else "تم تسجيل الدخول باسم %s %s." % (first, last))
    token = account.get_app_token()
    print("App token derived (xcode.auth), duration %ds." % token.duration if not ar else
          "تم اشتقاق توكن التطبيق (xcode.auth)، المدة %d ثانية." % token.duration)
    account.drop()
    return 0


def _run_provision(args, account, provider, udid):
    """Part 3 run (shared by `provision` and `install`).

    Returns the ProvisionResult. The private key stays in RAM; it is
    printed only as a SHA-256 fingerprint, never as bytes. Profiles are
    verified (Part 3 must-checks) before being reported.
    """
    from .devsession import DeveloperSession
    from .mobileprovision import parse_mobileprovision, verify_mobileprovision
    from . import provisioning as prov
    import hashlib
    token = account.get_app_token()
    dev = DeveloperSession(lambda: provider.get_anisette_data(),
                           token.token, account.adsid)
    # Extension suffixes come from the IPA (Part 4), but for the CLI the
    # user passes them explicitly (e.g. --extension .liveactivity).
    suffixes = [s if s.startswith(".") else "." + s for s in (args.extension or [])]
    def on_max(certs):
        print("Certificate limit reached (7460). Existing certificates:")
        for c in certs:
            print("  %s — %s (serial %s)" % (c.machine_name, c.certificate_id, c.serial_number))
        reply = input("Serials to revoke, comma-separated (or empty to stop): ").strip()
        return [s.strip() for s in reply.split(",") if s.strip()]
    result = prov.provision_all(dev, device_udid=udid,
        device_name=args.device_name or "iPhone",
        main_bundle=args.bundle or "com.alaa.mirsa",
        extension_suffixes=suffixes, app_name=args.app_name or "Mirsa",
        extensions_behavior=args.extensions_behavior or "reuse_main",
        on_max_certs=on_max)
    key_fp = hashlib.sha256(result.private_key_der).hexdigest()[:16]
    print("Team: %s (%s)" % (result.team.name, result.team.team_id))
    print("Certificate: %s (serial %s)" % (result.certificate.certificate_id,
                                           result.certificate.serial_number))
    print("Private key fingerprint (SHA-256, first 16 hex): %s" % key_fp)
    print("App Group: %s" % result.app_group)
    for identifier, profile in result.profiles.items():
        parsed = parse_mobileprovision(profile.encoded_profile)
        verify_mobileprovision(parsed, team_id=result.team.team_id,
            bundle_id=identifier, udid=udid,
            our_cert_der=result.certificate.cert_der,
            expected_app_groups=[result.app_group])
        print("Profile verified: %s (UUID %s, expires %s)" % (
            identifier, parsed.uuid, parsed.expiration_date))
    return result


def provision_command(args):
    """Headless provisioning (device test path for Part 3).

    Logs in (Part 2), then runs the full Part 3 flow: team, certificate
    (reuse-first, else CSR), device registration, App IDs, App Group,
    and per-bundle profiles. The private key stays in RAM for this run;
    it is printed only as a SHA-256 fingerprint, never as bytes. The
    profiles are verified (Part 3 must-checks) before being reported.
    On 7460 (max certs) the existing certs are listed and the user
    picks serials to revoke (never auto-revoke).
    """
    import getpass
    ar = args.lang == "ar"
    udid = args.udid
    if not udid or len(udid) != 40 or not all(c in "0123456789abcdefABCDEF" for c in udid):
        raise BoundaryError("A 40-hex UDID is required (--udid)")
    password = getpass.getpass("Apple password: " if not ar else "كلمة سر آبل: ")
    if not password:
        raise BoundaryError("Apple password required")
    account, provider = _build_account(args)
    try:
        state = account.login(password, two_factor_callback=_two_factor_prompt)
    finally:
        password = None
    first, last = account.get_name()
    print("Logged in as %s %s." % (first, last) if not ar else "تم تسجيل الدخول باسم %s %s." % (first, last))
    _run_provision(args, account, provider, udid)
    account.drop()
    return 0


def install_command(args):
    """Full headless install (Part 5 device test path).

    Pair -> open services (UDID from the device) -> Apple ID login ->
    provision -> download the Mirsa IPA -> explicit handoff approval ->
    sign with the handoff embedded -> upload + install. The Apple
    password lives in RAM until the install completes, then is cleared.
    The handoff files and the signed IPA are deleted on success AND on
    failure (transient_workspace).
    """
    import getpass
    from pathlib import Path
    from .installer import install_mirsa
    from .net import FEED_URL, public_json
    from .source import download, select
    ar = args.lang == "ar"
    if not args.pairing_port:
        raise BoundaryError("Pairing port is required (--pairing-port)")
    password = getpass.getpass("Apple password: " if not ar else "كلمة سر آبل: ")
    if not password:
        raise BoundaryError("Apple password required")
    session, pairing_file = _open_session(args)
    account = None
    try:
        session.pair(_pin_from_stdin)
        udid = session.open_services()
        print("Device: %s" % udid)
        account, provider = _build_account(args)
        state = account.login(password, two_factor_callback=_two_factor_prompt)
        first, last = account.get_name()
        print("Logged in as %s %s." % (first, last) if not ar else "تم تسجيل الدخول باسم %s %s." % (first, last))
        result_provision = _run_provision(args, account, provider, udid)
        private_dir = Path(args.state_dir or (Path.home() / ".mirsa-installer"))
        private_dir.mkdir(parents=True, exist_ok=True)
        try:
            private_dir.chmod(0o700)
        except OSError:
            pass
        release = select(public_json(FEED_URL))
        ipa_path = download(release, private_dir)
        print("Downloaded Mirsa %s, verified SHA-256." % release.version)
        # Explicit approval for the secret-in-IPA handoff (never assumed).
        print("The installer will embed your Apple ID password + private key "
              "inside the signed Mirsa IPA so Mirsa can import them on first "
              "launch, then delete the files. Type I AGREE / اكتب موافق to continue: "
              if not ar else
              "المثبّت رح يحط كلمة سر آبل والمفتاح الخاص جوا ملف مرسى الموقّع مشان "
              "مرسى يستوردن بأول تشغيل، وبعدين بيمسح الملفات. اكتب موافق للمتابعة: ")
        answer = input().strip()
        if answer not in ("I AGREE", "موافق"):
            raise BoundaryError("Handoff approval required")
        result = install_mirsa(
            session, account, password, result_provision, ipa_path, private_dir,
            progress=lambda *a: print("Install progress:", a),
            secret_bundle_approved=True)
        print("Installed Mirsa %s as %s." % (release.version, result.get("bundle_id")))
        from .device import save_device
        save_device(private_dir, args.host, args.pairing_port, session.udid)
        if args.pairing_file:
            pairing_file.save(args.pairing_file)
        return 0
    finally:
        password = None
        if account is not None:
            account.drop()
        session.close()


def main(argv=None):
    parser = argparse.ArgumentParser(prog="mirsa", description="a-Shell installer for Mirsa (Apple ID login, provisioning, signing, install)")
    parser.add_argument("command", nargs="?", choices=("wizard", "doctor", "refresh", "install", "version", "servers", "pair", "install-device", "apple-login", "provision"), default="wizard")
    parser.add_argument("--lang", choices=("ar", "en"), default="ar")
    parser.add_argument("--auto-open", action="store_true", help="Open the wizard page immediately, without waiting for Return")
    parser.add_argument("--state-dir", help=argparse.SUPPRESS)
    parser.add_argument("--host", default="127.0.0.1", help="Device IP on the LocalDevVPN")
    parser.add_argument("--pairing-port", type=int, default=0, help="Device pairing port (from mDNS _remotepairing._tcp)")
    parser.add_argument("--pairing-file", help="Path to the RpPairingFile plist (created when pairing fresh)")
    parser.add_argument("--ipa", help="Local .ipa to upload and install (install-device)")
    parser.add_argument("--label", default="Mirsa", help="Host label shown to the device")
    parser.add_argument("--email", help="Apple ID email (apple-login, provision)")
    parser.add_argument("--server", help="Anisette server URL (apple-login, provision; lists servers if omitted)")
    parser.add_argument("--udid", help="Device UDID, 40 hex (provision)")
    parser.add_argument("--device-name", help="Device display name (provision)")
    parser.add_argument("--bundle", help="Main bundle id, e.g. com.alaa.mirsa (provision)")
    parser.add_argument("--app-name", help="App display name (provision)")
    parser.add_argument("--extension", action="append", help="Extension suffix, e.g. .liveactivity (provision; repeatable)")
    parser.add_argument("--extensions-behavior", choices=("reuse_main", "register_all"), default="reuse_main", help="reuse_main (default) or register_all (provision)")
    args = parser.parse_args(argv)
    try:
        if args.command == "version":
            print(__version__)
        elif args.command == "doctor":
            print(json.dumps(doctor(), ensure_ascii=False, indent=2))
        elif args.command == "refresh":
            require_installer()  # Refresh (re-sign an installed app) is not implemented yet.
        elif args.command == "install":
            return install_command(args)
        elif args.command == "pair":
            if not args.pairing_port:
                raise BoundaryError("Pairing port is required (--pairing-port)")
            return pair_command(args)
        elif args.command == "install-device":
            if not args.pairing_port:
                raise BoundaryError("Pairing port is required (--pairing-port)")
            if not args.ipa:
                raise BoundaryError("An .ipa path is required (--ipa)")
            return install_device_command(args)
        elif args.command == "servers":
            from .anisette import servers, DISCLOSURE
            print(DISCLOSURE[args.lang])
            print(json.dumps(servers(), ensure_ascii=False, indent=2))
        elif args.command == "apple-login":
            return apple_login_command(args)
        elif args.command == "provision":
            return provision_command(args)
        else:
            wizard(args.lang, args.state_dir, auto_open=args.auto_open)
        return 0
    except BoundaryError:
        # Never print arbitrary exception text because third-party exceptions may
        # contain request bodies, filesystem paths, passwords or certificates.
        print("المسار الكامل مو جاهز. شغّل mirsa doctor للتفاصيل الآمنة." if args.lang == "ar" else
              "The complete installer is unavailable. Run mirsa doctor for safe capability details.", file=sys.stderr)
        return 2
    except KeyboardInterrupt:
        return 130


if __name__ == "__main__":
    raise SystemExit(main())
