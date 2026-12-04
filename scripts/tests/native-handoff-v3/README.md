Offline synthetic v3 framing fixture

Frozen contract d24b9e899665888b59d1fc0821a1d41fa30be2ba.
These tests are not a sender, recipient importer or native app integration.
No devices, real signing/pairing material, Apple auth, network or credentials.

Variant B Swift source was frozen independently at SHA256
880bf12ad5945632dc0c7a4f223cfb44edfd9bba0f37b65239468a3dabaf3623
and inputs at dbeeb8e271178c5234ebe42ecb07ac5828f1a10f9895e0e250bf08d7d66c34dc
BEFORE Python B outputs were generated. python-expected.json was then frozen
using Python cryptography41.0.7 before independent Swift execution. python-reference.py records its generator, intentionally NOT
used by Swift and not run by the macOS comparison. It uses maintained HKDF and
AESGCM with a16byte trailing tag. Its local twelve AEAD mutations passed.

Independence audit: original vector A's digest was inadvertently exposed to the
Swift author through a context search, though Python source/results were not
opened or used. Do NOT claim that vector was fully blind. For this reason a new
vector B was chosen and frozen by the independent Swift author before Python B
outputs were generated; no B outputs were shared back. Preserve that separation until
Swift execution freezes output. Run standalone Swift on macOS using system CryptoKit,
then compare exact independent outputs with standard-library compare.py.

Plaintext is literal UTF8 without trailing newline or space and is deliberately
NOT a valid typed credential payload. It tests exact crypto framing only.
Do not claim schema positive coverage, Apple certificate authorization,
nonweak Ed25519 validation, device proof, signed identity, private channel,
native interoperability or feature enablement based on passing these vectors.
All those gates remain open and feature stays NOT_CONFIGURED.

No toolchain install or third-party package fetch is required or allowed.
No results can be claimed until actual macOS execution succeeds.
