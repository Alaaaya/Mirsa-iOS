import argparse
import ctypes
import json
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


def wizard(language="ar", directory=None):
    ar = language == "ar"
    store = StateStore(directory)
    with store.locked():
        remove_orphaned_workspaces(store.path)
        session = Session(store.path)
        server = make_server(session)
        worker = threading.Thread(target=server.serve_forever, daemon=True)
        worker.start()
        url = "http://127.0.0.1:" + str(server.server_port) + "/#token=" + session.token
        print("Mirsa " + __version__)
        print("Next time, just type mirsa")
        print("نسخة تحضير فقط، مو مثبّت جاهز." if ar else "Preparation build only, NOT a working installer.")
        for text in (["فعّل وضع المطور", "وصّل LocalDevVPN على Wi-Fi", "اسمح بالشبكة المحلية", "خلّي a-Shell مفتوح"] if ar else
                     ["Enable Developer Mode", "Connect LocalDevVPN on Wi-Fi", "Allow Local Network", "Keep a-Shell open"]):
            print(text)
        print("Picture in Picture مو متوفر." if ar else "Picture in Picture is unavailable.")
        print("اضغط Return لفتح الصفحة. quit للإغلاق، log للتشخيص." if ar else
              "Press Return to open the navigator. quit closes; log shows safe diagnostics.")
        try:
            while True:
                try:
                    text = input().strip()
                except EOFError:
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
            remove_orphaned_workspaces(store.path)


def main(argv=None):
    parser = argparse.ArgumentParser(prog="mirsa", description="Original a-Shell preparation build, not a complete installer")
    parser.add_argument("command", nargs="?", choices=("wizard", "doctor", "refresh", "install", "version", "servers"), default="wizard")
    parser.add_argument("--lang", choices=("ar", "en"), default="ar")
    parser.add_argument("--state-dir", help=argparse.SUPPRESS)
    args = parser.parse_args(argv)
    try:
        if args.command == "version":
            print(__version__)
        elif args.command == "doctor":
            print(json.dumps(doctor(), ensure_ascii=False, indent=2))
        elif args.command in {"refresh", "install"}:
            require_installer()  # Fails before state/login/network/prompt.
        elif args.command == "servers":
            from .anisette import servers, DISCLOSURE
            print(DISCLOSURE[args.lang])
            print(json.dumps(servers(), ensure_ascii=False, indent=2))
        else:
            wizard(args.lang, args.state_dir)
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
