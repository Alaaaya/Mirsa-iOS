"""Process-wide offline laboratory boundary. No live authorization is accepted."""
import sys

_installed = False
BLOCKED = []


class OfflineOnlyError(RuntimeError):
    pass


def install():
    global _installed
    if _installed:
        return
    def audit(event, args):
        if event.startswith('socket.') or event in (
            'urllib.Request', 'http.client.connect', 'subprocess.Popen',
            'os.system', 'os.exec', 'os.posix_spawn'):
            # Event names only. Never retain URLs, account data or arguments.
            BLOCKED.append(event)
            raise OfflineOnlyError('Network and process execution are disabled in the offline laboratory')
    sys.addaudithook(audit)
    _installed = True


# Importing the laboratory seals it before any upstream modules are loaded.
install()
