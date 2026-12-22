# Private JIT integration status

JIT is not functional in this revision. Helper transport is disabled.

The coordinator implements the typed integration contract
`enable(from:pairing:targetHost:isCurrent:completion:) -> MirsaJITCancellation68`.
Calling `cancel()` before asynchronous completion produces `.cancelled`.
A stale `isCurrent` predicate also produces `.cancelled`.
Every current request produces an explicit `.unavailable(String)`, never
`.ready`. No share sheet, pairing read, tunnel, or debugger attachment starts.

There are independent disabled boundaries. The embedded action extension
cancels without loading its input. Its Rust FFI returns
`helper_transport_unavailable` without dereferencing pointers or opening a
connection. The dormant attach/detach implementation and protocol fixtures do
not establish an enabled transport or safe extension lifecycle.

## Blocking evidence

An action sheet may be cancelled while extension work continues. A returned
helper boolean, UI completion, or elapsed timeout cannot prove that a debugger
socket has closed. A one-use pre-attach authorization alone does not solve the
cleanup race.

Before enabling any transport, independently test fresh authorization tied to
the current host operation and exact process identity immediately before
attachment. Keep a separate operation lease until verified debugger detach and
socket cleanup, including cancellation and extension termination. Do not
release that lease because the logical guest reservation was cancelled.

Ordinary non-JIT launches must retain their existing behavior. A future JIT
launch must use the same process, an expiring single-use permit, a fresh
host-side executable-memory probe, and in-process guest entry. Relaunch,
account/app changes, stale generations and cancellation invalidate the permit.

iOS 26 and later remain unavailable. Earlier versions are not declared supported
by these source or portable tests. Trusted developer service/image readiness is
a prerequisite, not something pairing alone establishes.

## Validation boundaries

Portable Foundation contract, one-use lease, disabled-availability policy,
asynchronous coordinator cancellation, stale-operation and completion
fixtures are local tests. The coordinator fixture substitutes a minimal
presentation type and does not typecheck UIKit. The Linux C test checks only
the unsupported-platform branch.

Rust protocol fixtures use an in-memory transport and do not attach a debugger.
Native iOS compilation, extension scheduling, signed-device behavior and actual
JIT execution require independent verification. No device success, IPA, CI run
or public publication is established by this work.

Private device IPA packaging omits the disabled JIT helper extension. The existing trusted a-Shell upgrade signer authorizes only the original main and LiveActivity components. JIT remains unavailable; no identity-safety checks were weakened to add an unused component.
