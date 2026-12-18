import Foundation

@main
struct UpdateChecks {
    static func main() throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let dmg = URL(fileURLWithPath: CommandLine.arguments[2])
        let manifest = try JSONDecoder().decode(MacUpdateManifest.self, from: data)
        try manifest.validate()
        precondition(manifest.changelog == "- Update support")
        let version = try MacUpdateVersion(manifest.version)
        let previous = try MacUpdateVersion("1.09")
        let next = try MacUpdateVersion("2.00")
        precondition(previous < version && version < next && !(version < version))
        for invalid in ["1.9", "1.10.0", "1.-1", "1.1a", "1."] {
            precondition((try? MacUpdateVersion(invalid)) == nil)
        }
        try MacUpdateClient.verifyChecksum(at: dmg, expected: manifest.sha256)
        do {
            try MacUpdateClient.verifyChecksum(at: dmg, expected: String(repeating: "0", count: 64))
            fatalError("Accepted a checksum mismatch")
        } catch MacUpdateError.checksumMismatch {}
        for change in [("https:", "http:"), ("doccolabs.com", "example.com"),
                       ("maxplorer-", "other-app-"), ("2026-12-18", "2026-02-30")] {
            let json = String(decoding: data, as: UTF8.self).replacingOccurrences(of: change.0, with: change.1)
            let invalid = try JSONDecoder().decode(MacUpdateManifest.self, from: Data(json.utf8))
            do {
                try invalid.validate()
                fatalError("Accepted invalid metadata")
            } catch MacUpdateError.invalidManifest {}
        }
        print("Update checks passed")
    }
}
