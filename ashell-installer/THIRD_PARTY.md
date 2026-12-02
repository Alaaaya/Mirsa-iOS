# Sources, dependencies and licenses

Original project Python/JS/CSS files in this directory were authored for this
task. No siboot source, assets, plist, protocol library or unlicensed implementation
was copied. Existing own engine commit f58db73 supplied protocol/context only;
its ELF/Rust executable is NOT reused or claimed to run on a-Shell.

Runtime packaged dependency: `srp 1.0.22`, cocagne/pysrp, MIT.
https://pypi.org/project/srp/1.0.22/
https://github.com/cocagne/pysrp
Pure wheel SHA256
`35aa8af053285a35683eb37182dcb2e46dbd85c7075d28e139f200d6bf16ea43`.
The release builder verifies this hash and includes upstream MIT LICENSE. Only
its Python modules are bundled, excluding optional `_ctsrp.py`. Production forces
`_pysrp`, not libcrypto ctypes. The upstream initializer is otherwise unchanged.

Its pure-Python runtime dependency `six 1.17.0`, MIT, is also checksum-pinned and
bundled with its MIT license. https://pypi.org/project/six/1.17.0/
Wheel SHA256 `4721f391ed90541fddacab5acf947aa0d3dc7d27b2e1e8eda2be8970586c3274`.

Required target-provided native dependency: cryptography, Apache-2.0 OR BSD-3-Clause.
https://cryptography.io/en/latest/
https://github.com/pyca/cryptography
No binary is redistributed here. Current low-level AES/serialization documentation
was retrieved and reviewed. Linux tests run on cryptography50.0.2 and separately
system41.0.7 where available; this does not establish a-Shell compatibility.

Researched, NOT bundled or used at runtime

`a-Shell`, holzschu/a-shell, BSD-3-Clause, source commit
2e70cafbe0f73edc53ddcc037a535839fbe3efdf. Public `internalbrowser`/`ios_system`
interface used without copying app implementation. Source Xcode project explicitly
embeds Python cryptography `_openssl`/`_padding` frameworks; actual device version
still needs probing. https://github.com/holzschu/a-shell

`ipasign 1.0`, Senophyx/ipasign, MIT according to package/repository LICENSE,
PyPI license metadata unset. 1.0 API is Key(p12,profile,password).sign(...),
NOT HEAD2.0 App.sign(Key). Wheel SHA256
`0efa56986a11875fdbccd1e8ba1a375045e19203b363c42513203bc35e82a86b`.
Native cryptography>=50.0.1, asn1crypto>=1.5.1 required. No signer adapter is
claimed. Low adoption and security/compatibility limitations documented README.
https://pypi.org/project/ipasign/1.0/
https://github.com/Senophyx/ipasign

`pymobiledevice3`, doronz88/pymobiledevice3, GPL-3.0-or-later, commit
f6ddc0e0ba886e480187b6f64245a86283e2bd80. Maintained, but native qh3 Rust QUIC,
pytun-pmd3 and other imports are not a demonstrated a-Shell runtime. No code copied.
https://github.com/doronz88/pymobiledevice3

Current own app FFI dependency `isideload 0.5.2`, MIT, registry archive checksum
`7cab6348bffd8f32c9358b80c8723bc1da45ad97b0c1f30a1533ade22d4d9496`.
Exact source inspected for storage format, not substituted with older vendor
assumptions. https://crates.io/crates/isideload/0.5.2
Existing Rust signer LGPL dependencies are not redistributed by this Python build.

Development-only Playwright is Apache-2.0 and not packaged. Python unittest and
Node built-ins provide normal tests. Browser download follows its own license.

Offline SRP test fixture is cross-checked against RustCrypto srp0.7.0-rc.3
with SHA256 and username_in_x=false, the exact own-engine dependency. A, M1, M2
and session key matched, using synthetic credentials only. No Rust executable
or build cache is packaged.
