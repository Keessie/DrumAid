import Foundation

/// Shared helpers for the unit tests (test data lives in the bundle's TestData folder).
enum TestData {
    static func url(_ name: String, subdirectory: String = "TestData") throws -> URL {
        let bundle = Bundle(for: BundleToken.self)
        guard let url = bundle.url(forResource: name, withExtension: nil, subdirectory: subdirectory) else {
            throw NSError(domain: "tests", code: 1, userInfo: [NSLocalizedDescriptionKey: "missing \(subdirectory)/\(name)"])
        }
        return url
    }

    /// Minimal RIFF/WAVE reader: 16-bit PCM mono.
    static func loadWAV(_ name: String) throws -> [Float] {
        let data = try Data(contentsOf: url(name))
        func u32(_ o: Int) -> Int { Int(data[o]) | Int(data[o + 1]) << 8 | Int(data[o + 2]) << 16 | Int(data[o + 3]) << 24 }
        var pos = 12
        while pos + 8 <= data.count {
            let id = String(decoding: data[pos..<pos + 4], as: UTF8.self)
            let size = u32(pos + 4)
            if id == "data" {
                let count = size / 2
                var out = [Float](repeating: 0, count: count)
                for i in 0..<count {
                    var v = Int(data[pos + 8 + 2 * i]) | (Int(data[pos + 9 + 2 * i]) << 8)
                    if v >= 32768 { v -= 65536 }
                    out[i] = Float(v) / 32768.0
                }
                return out
            }
            pos += 8 + size + (size % 2)
        }
        throw NSError(domain: "tests", code: 2, userInfo: [NSLocalizedDescriptionKey: "no data chunk in \(name)"])
    }

    private final class BundleToken {}
}
