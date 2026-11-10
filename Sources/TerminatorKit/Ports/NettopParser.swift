import Foundation

/// Parses `nettop -P -L 1 -J bytes_in,bytes_out -x` CSV output.
public enum NettopParser {
    /// Rows look like `Google Chrome H.1234,5,6,`; the header and any malformed rows are skipped.
    public static func parse(_ csv: String) -> [Int32: (bytesIn: UInt64, bytesOut: UInt64)] {
        var result: [Int32: (bytesIn: UInt64, bytesOut: UInt64)] = [:]
        for line in csv.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count >= 3,
                  let dot = fields[0].lastIndex(of: "."),
                  let pid = Int32(fields[0][fields[0].index(after: dot)...]),
                  let bytesIn = UInt64(fields[1]), let bytesOut = UInt64(fields[2])
            else { continue }
            let old = result[pid] ?? (0, 0)
            result[pid] = (old.bytesIn &+ bytesIn, old.bytesOut &+ bytesOut)
        }
        return result
    }
}
