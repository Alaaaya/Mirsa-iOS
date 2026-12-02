Mirsa iSH pairing probe

This is step 1 only. It does not install or sign an IPA, sign in to Apple,
refresh certificates, or implement background re-signing.

Run in stock iSH on the iPhone, with LocalDevVPN connected. Permit Local Network.
The six-digit setup code is printed before advertising and before leaving iSH.
It is automatically written to /dev/clipboard (truncated, no newline) when the
device exists. No pasteboard contents are read. Paste it in Settings.
The terminal instructions use مرسى.

When /dev/location exists, opening it requests the iSH location/background
facility. Coordinates are only read into a discarded buffer, never logged,
stored or transmitted. This keeps iSH eligible for background execution while
Settings is foreground; it is not a guarantee against iOS suspension. Allow
location if comfortable, toggle Wi-Fi off/on, then open Settings, Privacy &
Security, Developer Mode, Pair with Mirsa. Return to iSH to see success or error.
There is a ten-minute timeout; MIRSA_PROBE_SECONDS can shorten it for testing.
A pairing error exits with nonzero status. Existing pairing files are never
overwritten.

Settings navigation

Stock upstream iSH has a native URL handler for tapped terminal links, but no
documented shell open command or /proc URL bridge was found. If a locally
installed open exists, the probe attempts App-prefs:root=Privacy&path=DEVELOPER_MODE,
then prefs:root=Privacy&path=DEVELOPER_MODE, then App-prefs: after rejected requests.
These are private, unverified URLs. Exit status 0 is NOT proof that iOS opened
the right pane, so the manual path is always shown. No Settings URL is claimed
working on a physical device. On the Linux test host the iSH-only attempt is
correctly skipped.

Protocol and advertising

The SRP responder is MIT-licensed jkcoxson/idevice at
49e95846aede47a819177fcd51fcfbf92f1087a1, vendored to make the small, auditable
preselected-PIN patch reproducible. See vendor/idevice/LICENSE.txt.
The patch adds with_setup_pin, validates six ASCII digits, and uses that code
instead of generating it after M1. No Zeus binary/source was copied or executed.

The responder performs real 3072-bit SRP with SHA-512, M5 decryption and M6
identity exchange. It does not simulate successful pairing.

Stock upstream iSH fs/sock.h does not translate IP_ADD_MEMBERSHIP,
IP_MULTICAST_IF or IP_MULTICAST_TTL. The initial mdns-sd implementation therefore
could not be used unchanged. This probe uses simple-dns to encode actual
PTR/SRV/TXT/A records for _remotepairing-pairable-host._tcp.local. and socket2
with supported SO_REUSEADDR/IP_TTL. It sends unsolicited announcements every
two seconds to multicast, loopback and the selected local IPv4 address, all
from UDP port 5353. No multicast join/interface selection is required.
TXT name is Mirsa; the DNS instance is the protocol identifier.
TTL is 15 seconds, with a goodbye on normal shutdown. On platforms supporting
IP_MULTICAST_TTL it is set to 255. On stock iSH that option may fail, leaving
multicast TTL at the platform default; unicast still uses supported IP_TTL=255.
The send-only/unicast fallback is EXPERIMENTAL on physical iOS and its native
mDNSResponder may ignore it. It is not proof that Pair with Mirsa appears.
The first routed IPv4 address may be the VPN address. No LAN scan is performed.

Verified locally

cargo test passes 5 tests. Correct SRP PIN reaches the decrypted M5 peer
identity parser. Wrong PIN fails SRP before that parser. The upstream initiating
test client omits remotepairing_udid, so the correct-PIN test intentionally
stops there; it is NOT a full pairing test.
The storage test roundtrips the upstream record, validates metadata and 0600
permissions, and verifies non-overwrite. The DNS test parses actual encoded
records. Clipboard test verifies truncation, leading zeroes and no file creation.

The release executable runs under qemu-i386, prints PIN before advertising and
exits 1 on timeout without claiming success. tcpdump sees genuine mDNS packets.
A separate avahi-browse for the exact service type detects and resolves the
instance, host, port and TXT name=Mirsa, then receives service removal.
avahi-browse -a without querying the exact type did not discover it; this
minimal probe intentionally has no _services._dns-sd enumeration responder.

Unverified

Physical iSH execution and iOS multicast/privacy behavior, Settings visibility,
physical clipboard paste, opening Settings private URLs, a full real-device
SRP pairing, importing the trust record into native Mirsa, and reuse for a
tunnel are all unverified. qemu-i386 is not a substitute for the iSH emulator.
There is no promise that iOS allows permanent credentials, unattended
background refresh, or automatic certificate recovery. Those are later phases.

Storage contract, version 1

Only after responder.accept returns, ~/.mirsa/pairing.plist is written in a
0700 directory with mode 0600. Publishing is atomic and never replaces existing
trust. A stale .pending file can indicate interrupted disk I/O; it is not a
valid record and must not be imported.

This is a remote-pairing record, NOT a USB lockdownd pairing plist.
Upstream fields remain at the top level so RpPairingFile::from_bytes can read it.
public_key and private_key are host Ed25519 key Data, identifier is the
persistent pairing identity, and alt_irk is the phone's discovery key.
mirsa_schema is integer 1.
mirsa_host stores identifier, udid, name, model, wire_protocol_version and
the host's own alt_irk Data. These values must be reused, not regenerated.
mirsa_peer stores account_id, udid, name, model and the phone's alt_irk Data.
No Apple password, session, setup PIN, location or certificate is stored here.

iSH and native Mirsa have different sandboxes. Reuse will require an explicit
secure import into Mirsa's Keychain (ThisDeviceOnly), not reading iSH's home
directory directly or embedding secrets into a public URL. That import and
a real pair-verify/tunnel test are intentionally deferred. Future background
refresh, certificate recovery and failed-step resumption must preserve this
identity but require their own validated iOS implementation.


Version 0.1.1 device fix

Physical iOS 27/iSH confirmed download/SHA, printed code, clipboard copy and TCP
listener creation. The subsequent address-in-use failure is consistent with
the old UDP 5353 bind, now explicitly labeled. UDP binding now sets SO_REUSEADDR,
tries SO_REUSEPORT nonfatally, and tries source port 5353. If occupied or denied,
a fresh socket binds an ephemeral source port. Destination remains UDP 5353.
Syscall, protocol and port are printed on network errors; startup prints actual
source port. Set MIRSA_PROBE_FORCE_EPHEMERAL=1 to bypass source 5353 intentionally.

Ephemeral-source responses may be rejected by a conforming native mDNS client.
Avoiding the bind error is NOT proof of Settings discovery. The physical device
must verify that next. Tests deliberately hold an exclusive UDP port and verify
fallback plus actual datagram transmission. The probe still has no pairing
success claim before real SRP acceptance.
