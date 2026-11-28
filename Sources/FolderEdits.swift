import Foundation

enum AdjustmentParameter: String, CaseIterable, Sendable {
    case brightness, contrast, saturation, warmth, tint

    var keyPath: WritableKeyPath<Adjustments, Double> {
        switch self {
        case .brightness: \.brightness
        case .contrast: \.contrast
        case .saturation: \.saturation
        case .warmth: \.warmth
        case .tint: \.tint
        }
    }
}

struct PhotoEdits: Codable, Equatable, Sendable {
    var group = Adjustments()
    var offsets: [String: Double] = [:]
    var hdrOverride: Bool?
    var geometry: ImageGeometry?

    var effectiveHDR: Bool { hdrOverride ?? group.hdr }

    var effective: Adjustments {
        var result = group
        for parameter in AdjustmentParameter.allCases {
            let keyPath = parameter.keyPath
            result[keyPath: keyPath] = Self.clamp(group[keyPath: keyPath] + (offsets[parameter.rawValue] ?? 0))
        }
        result.hdr = effectiveHDR
        return result
    }

    var isValid: Bool {
        (geometry?.isValid ?? true) && AdjustmentParameter.allCases.allSatisfy { (-1...1).contains(group[keyPath: $0.keyPath]) } &&
            offsets.allSatisfy { AdjustmentParameter(rawValue: $0.key) != nil && (-2...2).contains($0.value) }
    }

    static func clamp(_ value: Double) -> Double { min(max(value, -1), 1) }
}

struct FolderEdits: Codable, Sendable {
    private(set) var version = 1
    var photos: [String: PhotoEdits] = [:]

    static func read(in folder: URL) throws -> Self {
        let data: Data
        do {
            data = try Data(contentsOf: file(in: folder))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return Self()
        }
        let document = try JSONDecoder().decode(Self.self, from: data)
        guard document.version == 1, document.photos.values.allSatisfy(\.isValid) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return document
    }

    func write(in folder: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        try data.write(to: Self.file(in: folder), options: .atomic)
    }

    private static func file(in folder: URL) -> URL {
        folder.appendingPathComponent(".fototo.json", isDirectory: false)
    }
}
