// SPDX-License-Identifier: MIT
import Foundation
import Testing
@testable import AppCore

// Synthetic text in the shape of PEM. Never real material.
private func pem(_ label: String, _ word: String = "U1lOVEhFVElD") -> String { "-----BEGIN \(label)-----\n\(word)\n-----END \(label)-----" }
private let authority = "<ca>\nreadable text of the provider\n\(pem("CERTIFICATE"))\n</ca>"
private let identity = "<cert>\n\(pem("CERTIFICATE", "Q0xJRU5U"))\n</cert>\n<key>\n\(pem("PRIVATE KEY"))\n</key>"
private func file(_ lines: String..., body: String = authority + "\nauth-user-pass", client: String = "client\ndev tun\nremote vpn.example.com 1194 udp") -> Data {
    Data(([client] + lines + [body]).joined(separator: "\n").utf8)
}
private func profile(_ data: Data) throws -> OVProfile { try #require(OpenVPNImport.read(data).profile) }
private func reason(_ data: Data) -> OVImportError.Code? {
    do { _ = try OpenVPNImport.read(data); return nil } catch { return (error as? OVImportError)?.code }
}

@Suite struct OpenVPNImportTests {
    @Test func aCommonFileBecomesOnlyWhatIsAllowed() throws {
        let document = try OpenVPNImport.read(file(
            "resolv-retry infinite", "nobind", "persist-key", "persist-tun", "verb 3 # quiet", "; a comment", "cipher AES-256-GCM",
            "auth SHA256", "remote-cert-tls server", "verify-x509-name \"CN=server one, O=Example\" subject", "reneg-sec 0", "tls-version-min 1.2",
            body: authority + "\n" + identity + "\n<tls-auth>\n# 2048 bit\n\(pem("OpenVPN Static key V1", "0011"))\n</tls-auth>\nkey-direction 1\nauth-user-pass"))
        let profile = try #require(document.profile)
        #expect(document.notes.isEmpty && document.missing.isEmpty && document.username == nil)
        #expect(profile.metadata == OVMetadata(formatVersion: 1, servers: [try OVServer(host: "vpn.example.com", port: 1194, tcp: false)],
                                               needsAccount: true, lockedKey: false, hasCertificate: true))
        #expect(profile.text() == """
        client
        dev tun
        cipher "AES-256-GCM"
        auth "SHA256"
        remote-cert-tls "server"
        verify-x509-name "CN=server one, O=Example" "subject"
        reneg-sec "0"
        tls-version-min "1.2"
        key-direction "1"
        remote vpn.example.com 1194 udp
        auth-user-pass
        <ca>
        \(pem("CERTIFICATE"))
        </ca>
        <cert>
        \(pem("CERTIFICATE", "Q0xJRU5U"))
        </cert>
        <key>
        \(pem("PRIVATE KEY"))
        </key>
        <tls-auth>
        \(pem("OpenVPN Static key V1", "0011"))
        </tls-auth>

        """)
        #expect(try OpenVPNImport.read(Data(profile.text().utf8)).profile == profile)
        #expect(!String(describing: document).contains("SYNTH") && !String(reflecting: profile).contains("SYNTH"))
    }

    @Test func serversComeFromEveryPlaceAndNamesAreReplacedLater() throws {
        let data = file("port 443", "proto tcp-client", "remote 203.0.113.7", "remote 203.0.113.7 443 tcp4", "remote 2001:db8::1 1194 udp",
                        "remote v6.example.com 1194 udp6", "<connection>\nremote b.example.com 8443\nproto udp\nconnect-timeout 5\n</connection>")
        let document = try OpenVPNImport.read(data), profile = try #require(document.profile)
        #expect(profile.metadata.servers.map { "\($0.host) \($0.port) \($0.tcp)" } ==
                ["vpn.example.com 1194 false", "203.0.113.7 443 true", "b.example.com 8443 false"])
        #expect(document.notes == [.ipv6Servers])
        let resolved = profile.text(addresses: ["vpn.example.com": "198.51.100.4"])
        #expect(resolved.contains("remote 198.51.100.4 1194 udp\nremote 203.0.113.7 443 tcp\nauth"))
        #expect(!resolved.contains("example.com"))
        #expect(reason(file(client: "client\nremote 2001:db8::1")) == .ipv6)
        #expect(reason(file(client: "client\ndev tun")) == .server)
        for bad in ["remote", "remote a b", "remote a.example.com 0", "remote a.example.com 1194 sctp", "remote -x 1", "remote 1.2.3 1194"] {
            #expect(reason(file(bad)) == .value, "\(bad)")
        }
    }

    @Test func scriptsAndRoutesNeverReachTheEngineAndAreTold() throws {
        let document = try OpenVPNImport.read(file("script-security 2", "up /etc/openvpn/update-resolv-conf", "down \"/tmp/a b.sh\" now", "plugin evil.so",
            "route 10.0.0.0 255.0.0.0", "redirect-gateway def1", "dhcp-option DOMAIN corp", "dhcp-option DNS 10.0.0.53", "route-nopull",
            "setenv SECRET value", "setenv opt block-outside-dns", "log /tmp/x", "status /tmp/y 5", "management 127.0.0.1 7505"))
        #expect(document.notes == [.scripts, .routes])
        let text = try #require(document.profile).text()
        #expect(text.split(separator: "\n").filter { !$0.hasPrefix("-----") }.map { $0.split(separator: " ")[0] } ==
                ["client", "dev", "dhcp-option", "remote", "auth-user-pass", "<ca>", "U1lOVEhFVElD", "</ca>"])
        #expect(text.contains("dhcp-option \"DNS\" \"10.0.0.53\""))
    }

    @Test func whatCannotBeDroppedIsRefusedByName() {
        let cases: [(String, OVImportError.Code)] = [
            ("dev tap0", .tap), ("dev-type tap", .tap), ("secret static.key", .staticKey), ("tls-crypt-v2 k", .cryptV2),
            ("<tls-crypt-v2>\nx\n</tls-crypt-v2>", .cryptV2), ("pkcs12 me.p12", .bundle), ("pkcs11-id x", .hardwareKey),
            ("cryptoapicert \"SUBJ:x\"", .hardwareKey), ("static-challenge \"Code\" 1", .oneTimeCode), ("http-proxy p 80", .proxy),
            ("socks-proxy p", .proxy), ("mode server", .notClient), ("server 10.0.0.0 255.0.0.0", .notClient), ("remote-cert-tls client", .notClient),
            ("cipher none", .unencrypted), ("data-ciphers AES-256-GCM:none", .unencrypted), ("setenv opt cipher none", .unencrypted),
            ("tls-verify /bin/true", .unsupported), ("verify-hash aa", .unsupported), ("capath /etc", .unsupported), ("crl-verify d dir", .unsupported),
            ("peer-fingerprint aa", .unsupported), ("fragment 1300", .unsupported), ("auth-user-pass-verify x", .unsupported), ("something-new 1", .unsupported),
            ("cipher", .value), ("cipher A B", .value), ("cipher AES\u{e9}", .value), ("tun-mtu 100", .value), ("reneg-sec -1", .value), ("reneg-sec 01", .value),
            ("verify-x509-name x other", .value), ("cipher AES-256-GCM\ncipher AES-128-GCM", .duplicate), ("BadName 1", .syntax), ("auth \"SHA1", .syntax),
            ("verify-x509-name \"a\\\"b\"", .syntax), ("<cert>", .syntax), ("<x y>\n</x y>", .syntax), ("verb \u{1}", .text),
            ("<connection>\nremote a.example.com\nhttp-proxy p 1\n</connection>", .proxy), ("<connection>\nup /x\n</connection>", .unsupported)
        ]
        for (line, code) in cases { #expect(reason(file(line)) == code, "\(line)") }
        #expect(reason(file(client: "dev tun\nremote a.example.com")) == .notClient)
        #expect(reason(Data(count: OpenVPNImport.byteLimit + 1)) == .limit && reason(Data()) == .syntax)
        #expect(throws: OVImportError(.unsupported, line: 4, name: "tls-verify")) { try OpenVPNImport.read(file("tls-verify /bin/true")) }
        // Newer files say themselves which directives may be skipped.
        #expect(reason(file("ignore-unknown-option something-new", "something-new 1")) == nil)
    }

    @Test func aServerWithoutProofOrAClientWithoutIdentityIsRefused() {
        #expect(reason(file(body: "auth-user-pass")) == .authority)
        #expect(reason(file(body: authority)) == .identity)
        #expect(reason(file(body: authority + "\nauth-user-pass\n<key>\n\(pem("PRIVATE KEY"))\n</key>")) == .identity)
        #expect(reason(file(body: "<ca>\n\(pem("PRIVATE KEY"))\n</ca>\nauth-user-pass")) == .material)
        #expect(reason(file(body: "<ca>\nnothing\n</ca>\nauth-user-pass")) == .material)
        #expect(reason(file(body: authority + "\n<tls-auth>\n\(pem("OpenVPN Static key V1"))\n</tls-auth>\n<tls-crypt>\n\(pem("OpenVPN Static key V1"))\n</tls-crypt>\nauth-user-pass")) == .duplicate)
    }

    @Test func filesAreNamedAndNeverOpened() throws {
        let data = file("ca \"C:\\\\Program Files\\\\vpn\\\\CA.crt\"", "cert ../../etc/client.crt", "key client.key", "tls-auth ta.key 1", "auth-user-pass /etc/pass",
                        body: "crl-verify crl.pem")
        let open = try OpenVPNImport.read(data)
        #expect(open.missing == ["CA.crt", "client.crt", "client.key", "ta.key", "crl.pem"] && open.profile == nil)
        var files = ["ca.crt": Data(pem("CERTIFICATE").utf8), "client.crt": Data(pem("CERTIFICATE").utf8),
                     "client.key": Data(pem("ENCRYPTED PRIVATE KEY").utf8), "ta.key": Data(pem("OpenVPN Static key V1").utf8)]
        #expect(try OpenVPNImport.read(data, files: files).missing == ["crl.pem"])
        files["CRL.pem"] = Data(pem("X509 CRL").utf8)
        let profile = try #require(OpenVPNImport.read(data, files: files).profile)
        #expect(profile.metadata.lockedKey && profile.metadata.needsAccount && profile.text().contains("key-direction \"1\""))
        #expect(!profile.text().contains("client.crt") && !profile.text().contains("/etc"))
        files["ta.key"] = Data("wrong".utf8)
        #expect(throws: OVImportError(.material, name: "ta.key")) { try OpenVPNImport.read(data, files: files) }
        #expect(reason(file("cert ..")) == .value)
    }

    @Test func anAccountInTheFileIsKeptApart() throws {
        let document = try OpenVPNImport.read(file(body: authority + "\n<auth-user-pass>\ntester\nsynthetic-secret\n</auth-user-pass>"))
        #expect(document.username == "tester" && document.password == "synthetic-secret")
        let profile = try #require(document.profile)
        #expect(profile.metadata.needsAccount && !profile.text().contains("secret"))
    }

    @Test func onlyAFileThatNamesCBCAllowsIt() throws {
        #expect(try profile(file("cipher AES-256-CBC")).allowsCBC && profile(file("data-ciphers AES-256-GCM:AES-128-CBC")).allowsCBC)
        #expect(try !profile(file("cipher AES-256-GCM")).allowsCBC && !profile(file()).allowsCBC && !profile(file("cipher BF-CBC")).allowsCBC)
    }

    @Test func chosenFilesAreReadWithoutFollowingLinks() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let real = folder.appendingPathComponent("a.ovpn"), link = folder.appendingPathComponent("b.ovpn")
        try file().write(to: real)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        #expect(try OVFileReader.read(real) == file())
        #expect(throws: OVImportError(.read)) { try OVFileReader.read(link) }
        #expect(throws: OVImportError(.read)) { try OVFileReader.read(folder) }
        #expect(OpenVPNImport.looksLikeWireGuard(Data("# x\n [Interface]\n".utf8)) && !OpenVPNImport.looksLikeWireGuard(file()))
    }

    @Test func aDraftHasOneProtocol() throws {
        var draft = ProfileDraft(name: "Office", backend: .openVPN)
        draft.openVPN = try profile(file()).metadata
        try Workspace(profiles: [draft], schemaVersion: 2).validate()
        #expect(throws: DraftError.unsupportedVersion) { try Workspace(profiles: [draft], schemaVersion: 1).validate() }
        let copy = try JSONDecoder().decode(ProfileDraft.self, from: JSONEncoder().encode(draft))
        #expect(copy == draft)
        draft.backend = .wireGuard
        #expect(throws: OVImportError(.metadata)) { try Workspace(profiles: [draft], schemaVersion: 2).validate() }
    }
}
