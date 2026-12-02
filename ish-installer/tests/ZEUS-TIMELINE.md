Isolated dynamic comparison, December 2 2026

No real credentials, pairing files, or external network access were used.
Zeus ran under qemu-i386 in a fresh network namespace, loopback only, with
a synthetic iSH rootfs. Network syscalls were additionally traced on the
host to decode socket addresses that qemu's -strace prints as pointers.

Observed order, relative to first PTR browse send (host tracing adds overhead)
t+0.000 UDP ephemeral source, PTR _remotepairing._tcp.local to 127.0.0.1:5353
t+0.003 same query to 10.7.0.1:5353, ENETUNREACH in isolated namespace
t+0.832 create IPv6 TCP listener
t+0.852 IPV6_V6ONLY=0
t+0.894 bind [::]:61295
t+0.913 listen backlog 16
t+1.321 connect local TCP self check to 127.0.0.1:61295
t+1.380 connect 10.7.0.1:62078, ENETUNREACH
t+1.389 first announcement, both loopbacks, ephemeral UDP sockets, TTL 600
t+1.475 self-check writes ZEUS-SELF (9 bytes)
There were route-selection UDP connect calls to multicast, 1.1.1.1:53,
and IPv6 DNS. They do not transmit DNS requests by themselves.
No connection to TCP 58783 was observed in this exercised path.
The lockdownd connection attempt repeated approximately every two seconds.
A second namespace run supplied 10.7.0.1:62078 with a dummy accept server:
Zeus connected then closed without sending a plist or other payload.

Do NOT mistake shutdown goodbyes for repeat announcements.
In the short non-host-strace run, first announcements were followed by
TTL=0 packets at +0.305 and +0.408 seconds when the fake UI closed.
Thus this run does not establish Zeus's sustained advertisement interval.
It also cannot establish device-side mDNS query responses or Settings TXT
validation. The fake Zeus self-check is not proof of a real device pairing.

Mirsa 0.1.6 changes
Send the same PTR browse to both loopback and tunnel before listening.
Use dual-stack IPv6 TCP listener, backlog 16, with IPv4 fallback for iSH.
Check the tunnel TCP socket initially and every 2s, without sending commands.
Keep independent IPv4/IPv6 ephemeral mDNS sockets (already fixed in 0.1.5).
Keep TTL 600 and existing 2s refresh. Answer relevant queries received on
our ephemeral sockets with fixed local-destination announcements. This is
not a claim of a complete mDNS responder or multicast membership.
Normal TXT remains generated from Mirsa identity (model Mac17,7, ver26,
minVer17). Captured Zeus TXT including authTag passes the byte-exact fixture
test, but physical Settings acceptance of either set remains unverified.
Do not replace the cryptographic authTag with another program's tag and
claim pairing success. No physical-device success is claimed.
