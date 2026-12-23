import Testing

@testable import PassesCore

/// `UriHost` against the answers of `java.net.URI("https://" + authority).getHost()` on OpenJDK
/// 17.0.19.
@Suite("URI host")
struct UriHostTests {

    private static let answers: [(String, String?)] = [
        ("example.com", "example.com"),
        ("a@b@example.com", nil),
        ("ex_ample.com", nil),
        ("a..b", nil),
        ("a-.com", nil),
        ("a.com.", "a.com."),
        ("a.1com", nil),
        ("123", "123"),
        ("1.2.3.4", "1.2.3.4"),
        ("256.1.1.1", nil),
        ("1.2.3.4.", nil),
        ("1.2.3", nil),
        ("example.com:", "example.com"),
        ("example.com:2147483647", "example.com"),
        ("example.com:2147483648", nil),
        (":80", nil),
        ("a@", nil),
        ("%zz@example.com", nil),
        ("%4@example.com", nil),
        ("%41@example.com", "example.com"),
        ("[::1]", "[::1]"),
        ("[1:2:3:4:5:6:7:8]", "[1:2:3:4:5:6:7:8]"),
        ("[fe80::1%25eth0]", "[fe80::1%25eth0]"),
        ("[fe80::1%eth0]", "[fe80::1%eth0]"),
        ("[fe80::1%]", nil),
        ("[::ffff:1.2.3.4]", "[::ffff:1.2.3.4]"),
        ("[1:2:3:4:5:6:7:8:9]", nil),
        ("[1:2:3:4:5:6:7]", nil),
        ("[::1:2:3:4:5:6:7:8]", nil),
        ("[1::2::3]", nil),
        ("[1:2:3:4:5:6:1.2.3.4]", "[1:2:3:4:5:6:1.2.3.4]"),
        ("\u{0080}@example.com", nil),
        ("\u{00A0}@example.com", nil),
        ("\u{00A1}@example.com", "example.com"),
        ("\u{00FC}@example.com", "example.com"),
        ("b\u{00FC}cher.example", nil),
    ]

    @Test func anAuthorityIsReadAsTheJdkReadsIt() {
        for (authority, host) in Self.answers {
            let link = "https://" + authority
            #expect(UriHost.of(link: link[...].unicodeScalars) == host, "\(authority.debugDescription)")
        }
    }
}
