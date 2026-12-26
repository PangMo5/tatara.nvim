// SPDX-FileCopyrightText: 2026 PangMo5 and contributors
// SPDX-License-Identifier: AGPL-3.0-only

import Foundation
import Serialization
import SerializationJSON
import TataraCore

/// Project a typed result into the editable RPC tree directly. Only the transport
/// encodes the complete response as bytes, after the backend adds editor metadata.
struct RPCProjection: JSONSerializerProtocol {

  // MARK: Internal

  typealias BytesSerializer = JSONDirectSerializer.BytesSerializer
  typealias StructSerializer = Fields
  typealias DictionarySerializer = Fields
  typealias ArraySerializer = Elements

  final class Fields: JSONDictionarySerializer {

    // MARK: Lifecycle

    init(_ parent: RPCProjection, capacity: Int?, omitNil: Bool) {
      self.parent = parent
      self.omitNil = omitNil
      values.reserveCapacity(capacity ?? 0)
    }

    // MARK: Internal

    typealias KeySerializer = RPCProjection
    typealias ValueSerializer = RPCProjection

    let omitNil: Bool
    var values: [String: RPCValue] = [:]

    var structurePath: StructurePath {
      parent.structurePath
    }

    func valueSerializer(forKey key: UTF8Span, checkForEscapes _: Bool) -> RPCProjection {
      valueSerializer(forKey: key)
    }

    func valueSerializer(forKey key: UTF8Span) -> RPCProjection {
      RPCProjection(destination: .field(self, String(copying: key)))
    }

    /// All Tatara dictionaries have string keys. A non-string key requires
    /// an explicit wire format before it can be exposed to the editor.
    func keySerializer() throws(SerializationError) -> RPCProjection {
      throw .unsupportedType("Non-string RPC key")
    }

    func valueSerializer() throws(SerializationError) -> RPCProjection {
      throw .invalidValue("Missing RPC key")
    }

    func finish() {
      parent.emit(.object(values))
    }

    // MARK: Private

    private let parent: RPCProjection

  }

  final class Elements: JSONArraySerializer {

    // MARK: Lifecycle

    init(_ parent: RPCProjection, capacity: Int?) {
      self.parent = parent
      values.reserveCapacity(capacity ?? 0)
    }

    // MARK: Internal

    typealias ElementSerializer = RPCProjection

    var values: [RPCValue] = []

    var structurePath: StructurePath {
      parent.structurePath
    }

    func elementSerializer() -> RPCProjection {
      RPCProjection(destination: .element(self))
    }

    func finish() {
      parent.emit(.array(values))
    }

    // MARK: Private

    private let parent: RPCProjection

  }

  var structurePath: StructurePath {
    .init([])
  }

  static func project(_ value: some JSONSerializable) throws(SerializationError) -> RPCValue {
    let root = Root()
    try value.serialize(to: Self(destination: .root(root)))
    guard let result = root.result else { throw .invalidValue("Missing RPC result") }
    return result
  }

  func serializeNil() {
    // Omitted model properties remain absent in Lua. Explicit nulls in arrays
    // (particularly difftastic's alignment rows) retain their exact positions.
    if case .field(let fields, _) = destination, fields.omitNil {
      return
    }

    emit(.null)
  }

  func serialize(_ value: Bool) {
    emit(.bool(value))
  }

  func serialize(_ value: String) {
    emit(.string(value))
  }

  func serializeString(_ value: UTF8Span) {
    emit(.string(String(copying: value)))
  }

  func serialize(_ value: Int) throws(SerializationError) {
    guard let number = Double(exactly: value) else { throw .invalidValue("Inexact RPC integer") }
    try serialize(number)
  }

  func serialize(_ value: Double) throws(SerializationError) {
    guard value.isFinite, abs(value) <= 9_007_199_254_740_991 else { throw .invalidValue("Unsafe RPC number") }
    emit(.number(value))
  }

  func serialize(arbitraryPrecisionNumber text: UTF8Span) throws(SerializationError) {
    guard let number = Double(String(copying: text)) else { throw .invalidValue("Invalid RPC number") }
    try serialize(number)
  }

  func beginStruct(fieldCount: Int?) -> Fields {
    Fields(self, capacity: fieldCount, omitNil: true)
  }

  func beginDictionary(pairCount: Int?) -> Fields {
    Fields(self, capacity: pairCount, omitNil: false)
  }

  func beginArray(elementCount: Int?) -> Elements {
    Elements(self, capacity: elementCount)
  }

  // MARK: Private

  private final class Root {
    var result: RPCValue?
  }

  private enum Destination {
    case root(Root)
    case field(Fields, String)
    case element(Elements)
  }

  private let destination: Destination

  private func emit(_ value: RPCValue) {
    switch destination {
    case .root(let root): root.result = value
    case .field(let fields, let key): fields.values[key] = value
    case .element(let elements): elements.values.append(value)
    }
  }

}
