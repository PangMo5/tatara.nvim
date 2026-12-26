// SPDX-FileCopyrightText: 2026 PangMo5 and contributors
// SPDX-License-Identifier: AGPL-3.0-only

import Foundation
import Serialization
import SerializationJSON

// MARK: - TataraJSON

/// JSON for forge responses, caches and editor traffic. Persistent content keys use
/// their existing canonical encoding so upgrades can still find previous reviews.
package enum TataraJSON {
  package static func data(_ value: some JSONSerializable) throws(SerializationError) -> Data {
    try JSONSerializer().serialize(value) { span in span.withUnsafeBytes { Data($0) } }
  }

  package static func text(_ value: some JSONSerializable) throws(SerializationError) -> String {
    try JSONSerializer().serialize(value) { span in span.withUnsafeBytes { String(decoding: $0, as: UTF8.self) } }
  }

  package static func decode<T: JSONDeserializable>(_ type: T.Type, from data: Data) throws(DeserializationError) -> T {
    try JSONDeserializer().deserialize(type, from: data.bytes)
  }

  package static func decode<T: JSONDeserializable>(_ type: T.Type, from text: String) throws(DeserializationError) -> T {
    try JSONDeserializer().deserialize(type, from: text.utf8Span)
  }
}

// MARK: - URLString

package struct URLString: JSONSerializationStrategy, JSONDeserializationStrategy {
  package init() { }

  package func serialize(
    _ value: borrowing URL,
    to serializer: consuming some JSONSerializerProtocol & ~Copyable & ~Escapable,
  ) throws(SerializationError) {
    try serializer.serialize(value.absoluteString)
  }

  package func deserialize(
    from deserializer: consuming some JSONDeserializerProtocol & ~Copyable & ~Escapable
  ) throws(DeserializationError) -> URL {
    guard let url = try URL(string: deserializer.deserialize(String.self)) else {
      throw .dataCorrupted(message: "Invalid URL")
    }

    return url
  }
}

// MARK: - OptionalURLString

package struct OptionalURLString: JSONSerializationStrategy, JSONDeserializationStrategy {

  // MARK: Lifecycle

  package init() { }

  // MARK: Package

  package func serialize(
    _ value: borrowing URL?,
    to serializer: consuming some JSONSerializerProtocol & ~Copyable & ~Escapable,
  ) throws(SerializationError) {
    // The Swift ownership operator must apply to the optional binding.
    // swiftformat:disable:next redundantParens
    try serializer.serialize((copy value)?.absoluteString)
  }

  package func deserialize(
    from deserializer: consuming some JSONDeserializerProtocol & ~Copyable & ~Escapable
  ) throws(DeserializationError) -> URL? {
    if try deserializer.deserializeNil() {
      return nil
    }

    return try URLString().deserialize(from: deserializer)
  }

}

// MARK: - ReviewMarks

struct ReviewMarks: JSONSerializationStrategy, JSONDeserializationStrategy {
  func serialize(
    _ value: borrowing Set<String>,
    to serializer: consuming some JSONSerializerProtocol & ~Copyable & ~Escapable,
  ) throws(SerializationError) {
    try serializer.serialize(value.sorted())
  }

  func deserialize(
    from deserializer: consuming some JSONDeserializerProtocol & ~Copyable & ~Escapable
  ) throws(DeserializationError) -> Set<String> {
    try Set(deserializer.deserialize([String].self))
  }
}
