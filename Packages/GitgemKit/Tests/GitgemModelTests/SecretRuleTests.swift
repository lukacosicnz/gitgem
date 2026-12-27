import Foundation
import GitgemModel
import Testing

@Suite struct SecretRuleTests {
    @Test func standardSecretPatterns() {
        let rule = SecretRule(Settings.usualSecrets + ["config/*.json"])
        for path in [".env", "app/.env.local", "a/b/server.pem", "server.key", "cert.p12", "credentials.json", "config/prod.json"] {
            #expect(rule.matches(path), "\(path)")
        }
        for path in [".env.example", "app/.env.sample", "app/.env.template", "app/.env.defaults", "env.swift", "Credentials.swift", "credentials/readme.md", "app/config/prod.json", "config/eu/prod.json", "server.pem.txt"] {
            #expect(!rule.matches(path), "\(path)")
        }
    }

    @Test func directoryPatternsMatchFilesInside() {
        let unanchored = SecretRule(["private/"])
        for path in ["private/key.txt", "private/sub/key.txt", "app/private/key.txt", "app/private/a/b.txt"] {
            #expect(unanchored.matches(path), "\(path)")
        }
        for path in ["private", "private.txt", "myprivate/key.txt", "private/.env.example"] {
            #expect(!unanchored.matches(path), "\(path)")
        }

        let anchored = SecretRule(["/private/", "config/secrets/"])
        for path in ["private/key.txt", "private/sub/key.txt", "config/secrets/a.json", "config/secrets/eu/a.json"] {
            #expect(anchored.matches(path), "\(path)")
        }
        for path in ["app/private/key.txt", "app/config/secrets/a.json", "config/secrets"] {
            #expect(!anchored.matches(path), "\(path)")
        }
    }

    @Test func leadingSlashAndDotSlashAnchorToRoot() {
        let rule = SecretRule(["/config/prod.json", "./a/b", "/.env", "./local.key"])
        for path in ["config/prod.json", "a/b", ".env", "local.key"] {
            #expect(rule.matches(path), "\(path)")
        }
        for path in ["app/config/prod.json", "x/a/b", "app/.env", "sub/local.key"] {
            #expect(!rule.matches(path), "\(path)")
        }
    }

    @Test func doubleStarMatchesAcrossNestedDirectories() {
        let rule = SecretRule(["**/private/x", "config/**/*.json", "secrets/**"])
        for path in ["private/x", "a/private/x", "a/b/private/x", "config/prod.json", "config/eu/prod.json", "config/eu/west/prod.json", "secrets/a.txt", "secrets/a/b.txt"] {
            #expect(rule.matches(path), "\(path)")
        }
        for path in ["a/private/y", "app/config/prod.json", "config/prod.txt", "secrets", "app/secrets/a.txt"] {
            #expect(!rule.matches(path), "\(path)")
        }
        #expect(SecretRule(["**"]).matches("a.txt") && SecretRule(["**"]).matches("a/b/c.txt"))
        #expect(!SecretRule(["**"]).matches(".env.example"))
    }

    @Test func globClassesEscapesAndEmptyInputs() {
        let rule = SecretRule(["id_[rd]sa", "key_[!0-9].txt", "k_[^a-c].txt", #"\*.txt"#, "[x", "a\\", "", "/", "./"])
        #expect(rule.matches("id_rsa") && rule.matches("id_dsa") && !rule.matches("id_xsa"))
        #expect(rule.matches("key_a.txt") && !rule.matches("key_5.txt"))
        #expect(rule.matches("k_z.txt") && !rule.matches("k_b.txt"))
        #expect(rule.matches("*.txt") && !rule.matches("foo.txt"))
        #expect(rule.matches("[x") && rule.matches("a\\"))
        #expect(!rule.matches("") && !rule.matches("/"))
        #expect(!SecretRule([""]).matches(""))
    }

    @Test func pathologicalWildcardsDoNotBacktrackExponentially() {
        let pattern = String(repeating: "*a", count: 30) + "b"
        let path = String(repeating: "a", count: 60) + "c"
        #expect(!SecretRule([pattern]).matches(path))
        let deepPattern = String(repeating: "**/", count: 20) + "secret"
        let deepPath = (0..<25).map { "d\($0)" }.joined(separator: "/") + "/other"
        #expect(!SecretRule([deepPattern]).matches(deepPath))
    }

    @Test func invertedAndLeadingBracketClassesTokenizeCleanly() {
        let invertedFollowed = SecretRule(["[z-a][0-9]"])
        for path in ["5", "]", "[", "a5", "[z-a]5"] { #expect(!invertedFollowed.matches(path), "\(path)") }
        let invertedOnly = SecretRule(["[z-a]"])
        for path in ["a", "z", "[z-a]"] { #expect(!invertedOnly.matches(path), "\(path)") }
        let negatedInverted = SecretRule(["[!z-a]"])
        #expect(negatedInverted.matches("x") && !negatedInverted.matches("[!z-a]"))
        let leadingClose = SecretRule(["[]a]", "[!]a]", "[]", "[z-a"])
        #expect(leadingClose.matches("]") && leadingClose.matches("a") && leadingClose.matches("[]") && leadingClose.matches("[z-a"))
        #expect(SecretRule(["[!]a]"]).matches("x") && !SecretRule(["[!]a]"]).matches("]") && !SecretRule(["[!]a]"]).matches("a"))
    }
}
