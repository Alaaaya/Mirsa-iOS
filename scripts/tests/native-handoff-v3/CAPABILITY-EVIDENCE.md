Read-only capability evidence, December4

Producer source inspected at6f81f9378decdbcb3a4eea23458ef0527b58f1ab.
No source changes were made to producer. No device compatibility test occurred.

device_transport/device/session.py176 reads properties UniqueDeviceID but179
assigns saved peer_udid even without required live value. adapter.py242 also
permits absent live metadata. Therefore Session.udid/TransportSnapshot do not
prove live same-session identity. No strict handoff live-properties guard is
implemented or claimed.

pairing/identity.py57..64 HostIdentity.from_dict can invent alt_irk with os.urandom.
Its record loader normalizes legacy peer IRK. Therefore raw private plist
inspection before those conversions is mandatory. v3 conservatively rejects
persisted empty optional IRK; omission is allowed only if raw field absent.

device/services.py147 and173 expose AFC write/read helpers, not a demonstrated
HouseArrest VendContainer implementation or exclusive no-replace publication.
No fstat/owner/nlink/no-follow/protection/backup evidence was found in that path.
A truncated read(limit) is not EOF evidence; strict readers need limit+1.
Consumer-local enforcement and producer-verifiable channel properties remain
separate requirements. This inspection does not prove any safe channel exists.

No accepted cryptographic installed-main/extensions/groups or certificate
authorization evidence source is established. Lookup and container possession
are not that source. Parked Python CMS remains excluded. No candidate API is
asserted to supply the missing authority. Native strict source-level signing
guards also do not prove installed signature/resource seals or successful import.

Python41.0.7 provides framing primitives used by this synthetic fixture. macOS
system CryptoKit must be proven by actual CI import/execution, without package
fetch. The fixture does not validate Ed25519 nonweak points, Apple certificates,
typed credentials, storage policy, peer identity, native interoperability or
installation. A passing vector clears only the exact byte-framing comparison.

All missing capabilities remain blocking. Feature stays NOT_CONFIGURED.
