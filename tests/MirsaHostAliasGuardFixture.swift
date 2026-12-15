#if MIRSA_HOST_ALIAS_FIXTURE
import Foundation
@main struct MirsaHostAliasGuardFixture {
    static func main() {
        let fixtures = [
            ("/var", "/private/var"),
            ("/var/mobile/Containers/Data/Application/ABC/tmp/job", "/private/var/mobile/Containers/Data/Application/ABC/tmp/job"),
            ("/private/var/mobile/host/tmp", "/private/var/mobile/host/tmp"),
            ("/variable/host", "/variable/host"),
            ("/various/host", "/various/host"),
            ("/some/var/host", "/some/var/host"),
            ("/tmp/host", "/tmp/host"),
            ("/var/mobile/host/tmp/link/guest", "/private/var/mobile/host/tmp/link/guest"),
            ("/var/mobile/host/tmp/link/../guest", "/private/var/mobile/host/tmp/link/../guest")
        ]
        for (input, expected) in fixtures {
            precondition(MirsaContainerCleanup.canonicalHostContainerPath(input, darwinAliases: true) == expected)
            precondition(MirsaContainerCleanup.canonicalHostContainerPath(input, darwinAliases: false) == input)
        }
        print("PASS host alias pure lexical conversion, no descendant resolution")
    }
}
#endif
