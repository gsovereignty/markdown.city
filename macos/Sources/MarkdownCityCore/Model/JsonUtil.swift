import Foundation

public enum JsonUtil {
    /// Escapes a string as a JSON string literal (without surrounding quotes handled by caller helper).
    /// Matches JSON.stringify: escapes quote, backslash and control characters; leaves other UTF-8 intact.
    public static func escape(_ s: String) -> String {
        var out = "\""
        for scalar in s.unicodeScalars {
            switch scalar.value {
            case 0x22: out += "\\\""
            case 0x5c: out += "\\\\"
            case 0x08: out += "\\b"
            case 0x0c: out += "\\f"
            case 0x0a: out += "\\n"
            case 0x0d: out += "\\r"
            case 0x09: out += "\\t"
            case 0x00...0x1f:
                out += String(format: "\\u%04x", scalar.value)
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        out += "\""
        return out
    }

    public static func stringArray(_ a: [String]) -> String {
        "[" + a.map { escape($0) }.joined(separator: ",") + "]"
    }

    public static func tags(_ t: [[String]]) -> String {
        "[" + t.map { stringArray($0) }.joined(separator: ",") + "]"
    }
}

public func jsonNumber(_ n: Int64) -> String { String(n) }
