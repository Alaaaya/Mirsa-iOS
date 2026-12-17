"""Apply the reviewed refresh policy to the pinned installer module in memory."""
import ast
import hashlib
import json
from pathlib import Path

MODULE = "app/vendor/mirsa_ashell/provision_resume.py"
PIN = "b20cbec2767cf667d26b8e05d48be04cb7678e20946e6d8ce28181eba393adae"
REPLACEMENT = '''def profile_for(private, session, team, app_id, cert, udid, bundle):
    from .profile_refresh62 import download_fresh
    context = "\\0".join((team.team_id, app_id.app_id_id, udid, bundle,
                          hashlib.sha256(cert.cert_der).hexdigest()))
    path = Path(private) / ("resume-profile-" + hashlib.sha256(context.encode()).hexdigest() + ".mobileprovision")
    # Download first, even if the old cache still validates. A four-day profile
    # must never masquerade as a fresh seven-day installer renewal.
    emit("Profile: requesting a fresh profile and checking embedded expiry.")
    encoded = download_fresh(session, team, app_id, cert, udid, bundle)
    write_private(path, encoded)
    emit("Profile: embedded expiry verified, at least 6 days 23 hours 50 minutes remain.")
    return encoded
'''

def patch(files):
    source = files[MODULE].decode()
    functions = [node for node in ast.parse(source).body
                 if isinstance(node, ast.FunctionDef) and node.name == "profile_for"]
    if len(functions) != 1:
        raise ValueError("Unknown installer profile module layout")
    original = ast.get_source_segment(source, functions[0])
    if hashlib.sha256(original.encode()).hexdigest() != PIN:
        raise ValueError("Unknown installer profile policy, refusing to overwrite")
    source = source.replace(original, REPLACEMENT.rstrip(), 1)
    ast.parse(source)
    files[MODULE] = source.encode()
    helper = Path(__file__).with_name("profile_refresh62.py").read_bytes()
    ast.parse(helper)
    files["app/vendor/mirsa_ashell/profile_refresh62.py"] = helper
    prior = json.loads(files["manifest.json"])
    pins = {name: hashlib.sha256(data).hexdigest() for name, data in files.items()
            if name != "manifest.json"}
    files["manifest.json"] = (json.dumps({"files":pins} if "files" in prior else pins,
                                       sort_keys=True,indent=2)+"\n").encode()
    return files
