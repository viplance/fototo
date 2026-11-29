import Foundation
import ImageIO
import LocalAuthentication
import Security
import UniformTypeIdentifiers

enum AIProvider: String, CaseIterable, Identifiable {
    case openAI = "OpenAI"
    case gemini = "Gemini"

    private static let preferredGeminiModel = "gemini-nano-banana-2.1"

    var id: String { rawValue }

    var endpoint: String {
        switch self {
        case .openAI: "https://api.openai.com/v1"
        case .gemini: "https://generativelanguage.googleapis.com/v1beta"
        }
    }

    func recommended(from models: [String]) -> String? {
        switch self {
        case .openAI:
            return models.first { $0.hasSuffix("-flare") }
                ?? models.first { $0 == "gpt-image-1-mini" } ?? models.first
        case .gemini:
            return models.first { $0 == Self.preferredGeminiModel }
                ?? models.first { $0.contains("flash") && !$0.contains("lite") }
                ?? models.first { $0.contains("flash") } ?? models.first
        }
    }

    static func geminiImageModel(named resourceName: String, methods: [String]) -> String? {
        let prefix = "models/"
        guard resourceName.hasPrefix(prefix), methods.contains("generateContent") else { return nil }
        let model = String(resourceName.dropFirst(prefix.count))
        guard model.hasPrefix("gemini-"),
              model.hasPrefix("gemini-nano-banana-") || model.split(separator: "-").contains("image") else { return nil }
        return model
    }

    private var keyQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "enotix.Fototo.AI",
         kSecAttrAccount as String: rawValue]
    }

    private func protectedKeyQuery(allowInteraction: Bool) -> [String: Any] {
        var query = keyQuery
        query[kSecUseDataProtectionKeychain as String] = true
        if !allowInteraction {
            let context = LAContext()
            context.interactionNotAllowed = true
            query[kSecUseAuthenticationContext as String] = context
        }
        return query
    }

    func key(allowInteraction: Bool = false) throws -> String? {
        let protectedQuery = protectedKeyQuery(allowInteraction: allowInteraction)
        if let key = try readKey(matching: protectedQuery, allowMissingEntitlement: true) { return key }

        if allowInteraction {
            guard let key = try readKey(matching: keyQuery) else { return nil }
            try storeProtectedKeyIfAvailable(key)
            return key
        }

        // Metadata lookup does not read the secret or trigger the legacy item's access dialog.
        var metadata = keyQuery
        metadata[kSecReturnAttributes as String] = true
        var attributes: CFTypeRef?
        let status = SecItemCopyMatching(metadata as CFDictionary, &attributes)
        if status == errSecSuccess { throw AIError.keychainPermission }
        if status == errSecItemNotFound { return nil }
        try checkKeychain(status)
        return nil
    }

    private func readKey(matching query: [String: Any], allowMissingEntitlement: Bool = false) throws -> String? {
        var query = query
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound || (allowMissingEntitlement && status == errSecMissingEntitlement) { return nil }
        try checkKeychain(status)
        return (result as? Data).flatMap { String(data: $0, encoding: .utf8) }
    }

    func saveKey(_ key: String) throws {
        if key.isEmpty {
            try checkKeychain(SecItemDelete(keyQuery as CFDictionary), allowing: [errSecItemNotFound])
            let query = protectedKeyQuery(allowInteraction: true)
            try checkKeychain(SecItemDelete(query as CFDictionary), allowing: [errSecItemNotFound, errSecMissingEntitlement])
        } else if try !storeProtectedKeyIfAvailable(key) {
            try checkKeychain(write(key, matching: keyQuery))
        }
    }

    @discardableResult
    private func storeProtectedKeyIfAvailable(_ key: String) throws -> Bool {
        let query = protectedKeyQuery(allowInteraction: false)
        let status = write(key, matching: query, accessibility: kSecAttrAccessibleWhenUnlockedThisDeviceOnly)
        if status == errSecMissingEntitlement { return false }
        try checkKeychain(status)
        return true
    }

    private func write(_ key: String, matching query: [String: Any], accessibility: CFString? = nil) -> OSStatus {
        let data = Data(key.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        guard status == errSecItemNotFound else { return status }

        var item = query
        item[kSecValueData as String] = data
        if let accessibility { item[kSecAttrAccessible as String] = accessibility }
        return SecItemAdd(item as CFDictionary, nil)
    }

    private func checkKeychain(_ status: OSStatus, allowing allowed: [OSStatus] = []) throws {
        if status == errSecSuccess || allowed.contains(status) { return }
        if status == errSecInteractionNotAllowed || status == errSecAuthFailed || status == errSecUserCanceled {
            throw AIError.keychainPermission
        }
        throw AIError.keychain(status)
    }

}

enum AIError: LocalizedError {
    case keychain(OSStatus), keychainPermission, http(Int), noImage

    var errorDescription: String? {
        switch self {
        case .keychain(let status): "Keychain (\(status))"
        case .keychainPermission:
            L.ai("Access to the saved key requires permission.", "Для доступа к сохранённому ключу требуется разрешение.")
        case .http(let status): "HTTP \(status)"
        case .noImage: L.ai("The model returned no usable image.", "Модель не вернула пригодное изображение.")
        }
    }
}

struct AIService: Sendable {
    let provider: AIProvider
    let key: String
    var session: URLSession = .shared

    private func request(_ path: String, query: [URLQueryItem] = []) -> URLRequest {
        var components = URLComponents(string: provider.endpoint + path)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!, timeoutInterval: 300)
        switch provider {
        case .openAI: request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        case .gemini: request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        }
        return request
    }

    private func send<T: Decodable>(_ request: URLRequest, as type: T.Type) async throws -> T {
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw AIError.http(status) }
        return try JSONDecoder().decode(type, from: data)
    }

    private struct OpenAIModels: Decodable {
        struct Model: Decodable { let id: String }
        let data: [Model]
    }

    private struct GeminiModels: Decodable {
        struct Model: Decodable {
            let name: String
            let supportedGenerationMethods: [String]?
        }
        let models: [Model]?
        let nextPageToken: String?
    }

    func models() async throws -> [String] {
        var names: [String] = []
        switch provider {
        case .openAI:
            let response = try await send(request("/models"), as: OpenAIModels.self)
            names = response.data.map(\.id).filter {
                ($0.hasPrefix("gpt-image-") && $0 != "gpt-image-1") || $0 == "chatgpt-image-latest"
            }
        case .gemini:
            var token: String?
            repeat {
                let query = token.map { [URLQueryItem(name: "pageToken", value: $0)] } ?? []
                let page = try await send(request("/models", query: query), as: GeminiModels.self)
                names += (page.models ?? []).compactMap { model in
                    AIProvider.geminiImageModel(named: model.name, methods: model.supportedGenerationMethods ?? [])
                }
                token = page.nextPageToken
            } while token != nil
        }
        return Set(names).sorted { $0.localizedStandardCompare($1) == .orderedDescending }
    }

    private struct OpenAIImage: Decodable {
        struct Image: Decodable { let b64_json: Data? }
        let data: [Image]
    }

    private struct GeminiImage: Decodable {
        struct InlineData: Decodable { let data: Data? }
        struct Part: Decodable { let inlineData: InlineData?; let thought: Bool? }
        struct Content: Decodable { let parts: [Part]? }
        struct Candidate: Decodable { let content: Content? }
        let candidates: [Candidate]?
    }

    func edit(_ source: URL, model: String, prompt: String) async throws -> Data {
        // Normalize unsupported formats, apply orientation and keep inline requests under provider limits.
        guard let thumbnail = Imaging.thumbnail(source, size: 3072) else { throw AIError.noImage }
        let buffer = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(buffer, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw AIError.noImage }
        CGImageDestinationAddImage(writer, thumbnail, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        guard CGImageDestinationFinalize(writer) else { throw AIError.noImage }
        let image = buffer as Data

        let result: Data?
        switch provider {
        case .openAI:
            let boundary = UUID().uuidString
            var request = request("/images/edits")
            request.httpMethod = "POST"
            request.setValue("multipart/form-data; boundary=" + boundary, forHTTPHeaderField: "Content-Type")
            var body = Data()
            for (name, value) in [("model", model), ("prompt", prompt), ("quality", "medium")] {
                body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
            }
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"image[]\"; filename=\"photo.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8))
            body.append(image)
            body.append(Data("\r\n--\(boundary)--\r\n".utf8))
            request.httpBody = body
            result = try await send(request, as: OpenAIImage.self).data.first?.b64_json
        case .gemini:
            var request = request("/models/\(model):generateContent")
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let parts: [[String: Any]] = [
                ["inlineData": ["mimeType": "image/jpeg", "data": image.base64EncodedString()]],
                ["text": prompt]
            ]
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "contents": [["parts": parts]],
                "generationConfig": ["responseModalities": ["TEXT", "IMAGE"]]
            ])
            let response = try await send(request, as: GeminiImage.self)
            result = response.candidates?.flatMap { $0.content?.parts ?? [] }
                .first { $0.thought != true && $0.inlineData?.data != nil }?.inlineData?.data
        }
        guard let result, let decoded = CGImageSourceCreateWithData(result as CFData, nil),
              CGImageSourceCreateImageAtIndex(decoded, 0, nil) != nil else { throw AIError.noImage }
        return result
    }
}
