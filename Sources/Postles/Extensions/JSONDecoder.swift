import Foundation

extension JSONDecoder {
    static var postles: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .formatted(DateFormatter.jsonDateFormat)
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }
}
