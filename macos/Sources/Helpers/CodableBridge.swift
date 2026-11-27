import Cocoa

/// A wrapper that allows a Swift Codable to implement NSSecureCoding.
class CodableBridge<Wrapped: Codable>: NSObject, NSSecureCoding {
    private let data: Data

    init(_ value: Wrapped) {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        try? archiver.encodeEncodable(value, forKey: "value")
        data = archiver.encodedData
    }

    static var supportsSecureCoding: Bool { return true }

    required init?(coder aDecoder: NSCoder) {
        guard let data = aDecoder.decodeObject(of: NSData.self, forKey: "data") as? Data else { return nil }
        self.data = data
    }

    /// Read the same archived value as a lightweight type before decoding live objects.
    func decode<Value: Decodable>(as type: Value.Type) -> Value? {
        guard let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        return unarchiver.decodeDecodable(type, forKey: "value")
    }

    func decode() -> Wrapped? {
        decode(as: Wrapped.self)
    }

    func encode(with aCoder: NSCoder) {
        aCoder.encode(data, forKey: "data")
    }
}
