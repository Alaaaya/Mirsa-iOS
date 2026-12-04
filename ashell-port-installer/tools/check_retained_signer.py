"""Offline baseline test vectors executed against this port's packaged signer."""
import argparse
import importlib.util
from pathlib import Path
import sys
import unittest

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[2])
    args = parser.parse_args()
    root = args.root.resolve()
    vendor = root / "ashell-port-installer/app/vendor"
    sys.path.insert(0, str(vendor))
    import mirsa_ashell
    spec = importlib.util.spec_from_file_location(
        "retained_signer_vectors",
        root / "ish-installer/signcheck/live/vendor/tests/test_sign.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    suite = unittest.defaultTestLoader.loadTestsFromModule(module)
    if suite.countTestCases() != 36:
        raise RuntimeError("Retained vector count changed")
    result = unittest.TextTestRunner(verbosity=1).run(suite)
    loaded = [m for name, m in sys.modules.items()
              if name == "mirsa_ashell" or name.startswith("mirsa_ashell.")]
    if not all(Path(m.__file__).resolve().is_relative_to(vendor) for m in loaded):
        raise RuntimeError("Signer vectors imported an implementation outside the port")
    print("All loaded signer modules came from packaged app/vendor")
    return 0 if result.wasSuccessful() else 1

if __name__ == "__main__":
    raise SystemExit(main())
