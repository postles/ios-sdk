import Foundation

class NetworkManager {
    var urlSession = URLSession.shared

    private let config: Config

    init?(config: Config) {
        guard let endpoint = URL(string: config.urlEndpoint), Self.isAllowed(endpoint: endpoint) else { return nil }
        self.config = config
    }

    static func isAllowed(endpoint: URL) -> Bool {
        guard endpoint.host != nil, let scheme = endpoint.scheme?.lowercased() else { return false }
        #if DEBUG
        return scheme == "https" || scheme == "http"
        #else
        return scheme == "https"
        #endif
    }

    func get<T: Decodable> (path: String, user: Alias, cursor: String? = nil) async throws -> T {
        let data = try await self.getData(path: path, user: user, cursor: cursor)
        return try JSONDecoder.postles.decode(T.self, from: data)
    }

    func getData(path: String, user: Alias, cursor: String? = nil) async throws -> Data {
        let query = cursor.map { [URLQueryItem(name: "cursor", value: $0)] } ?? []
        let request = try self.request(path: path, method: "GET", headers: Self.headers(for: user), query: query)
        let data: Data? = try await self.process(request: request)
        guard let data else { throw URLError(.badServerResponse) }
        return data
    }

    func post(path: String, object: Encodable, handler: ((Error?) -> Void)? = nil) {
        let request: URLRequest
        do {
            request = try self.request(path: path, method: "POST", object: object)
        } catch {
            handler?(error)
            return
        }
        self.process(request: request) { (result: Result<Data?, Error>) in
            switch result {
            case .failure(let error): handler?(error)
            case .success: handler?(nil)
            }
        }
    }

    func post<T: Decodable>(path: String, object: Encodable) async throws -> T {
        let request = try self.request(path: path, method: "POST", object: object)
        return try await self.process(request: request)
    }

    @discardableResult func put(path: String, object: Encodable, user: Alias? = nil) async throws -> Data? {
        let headers: [String: String?] = user.map { Self.headers(for: $0) } ?? [:]
        let request = try self.request(path: path, method: "PUT", headers: headers, object: object)
        return try await self.process(request: request)
    }

    @available(*, renamed: "process()")
    func process(request: URLRequest, handler: ((Result<Data?, Error>) -> Void)? = nil) {
        Task {
            do {
                let result = try await process(request: request)
                handler?(.success(result))
            } catch {
                handler?(.failure(error))
            }
        }
    }

    func process(request: URLRequest) async throws -> Data? {
        let (data, response) = try await self.urlSession.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            throw Self.error(body: data)
        }

        return data
    }

    func process<T: Decodable>(request: URLRequest) async throws -> T {
        let decoder = JSONDecoder.postles
        let data = try await self.process(request: request)
        if let data {
            return try decoder.decode(T.self, from: data)
        } else {
            throw URLError(.badServerResponse)
        }
    }

    static func headers(for user: Alias) -> [String: String?] {
        [
            "x-anonymous-id": user.anonymousId,
            "x-external-id": user.externalId
        ]
    }

    static let resubscribeLockedCode = 4004

    static func error(body: Data) -> Error {
        guard let response = try? JSONDecoder().decode(ErrorResponse.self, from: body),
              response.code == Self.resubscribeLockedCode else {
            return URLError(.badServerResponse)
        }
        return PostlesError.resubscribeLocked(message: response.error ?? "")
    }

    func request(
        path: String,
        method: String,
        headers: [String: String?] = [:],
        query: [URLQueryItem] = [],
        object: Encodable? = nil
    ) throws -> URLRequest {
        guard var url = URL(string: "\(config.urlEndpoint)/api/client/\(path)") else { throw URLError(.badURL) }
        if !query.isEmpty, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.queryItems = (components.queryItems ?? []) + query
            url = components.url ?? url
        }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        for (header, value) in headers {
            request.setValue(value, forHTTPHeaderField: header)
        }
        request.httpMethod = method
        if let object = object {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .formatted(DateFormatter.jsonDateFormat)
            encoder.keyEncodingStrategy = .convertToSnakeCase
            request.httpBody = try? encoder.encode(object)
        }
        return request
    }
}
