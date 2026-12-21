import Foundation

enum RecordingDeviceService {
    static func fromFileName(_ name: String) -> String? {
        let stem = URL(fileURLWithPath: name)
            .deletingPathExtension()
            .lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stem.isEmpty else { return nil }
        return djiDevice(in: stem)
    }

    private static func djiDevice(in stem: String) -> String? {
        let tokens = stem
            .split { character in
                character == "_" || character == "-" || character == " " || character == "."
            }
            .map(String.init)
            .filter { !$0.isEmpty }
        guard let first = tokens.first, first.caseInsensitiveCompare("DJI") == .orderedSame else {
            return nil
        }

        var parts = ["DJI"]
        for token in tokens.dropFirst() {
            if isClipMarker(token) { break }
            parts.append(token)
        }
        return parts.joined(separator: " ")
    }

    private static func isClipMarker(_ token: String) -> Bool {
        if token.count == 1, token.unicodeScalars.allSatisfy(CharacterSet.letters.contains) {
            return true
        }
        let digits = token.unicodeScalars.filter(CharacterSet.decimalDigits.contains).count
        if digits == token.unicodeScalars.count, token.count >= 3 {
            return true
        }
        return digits >= 8
    }
}
