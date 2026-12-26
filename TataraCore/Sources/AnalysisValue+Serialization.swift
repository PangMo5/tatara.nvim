// SPDX-FileCopyrightText: 2026 PangMo5 and contributors
// SPDX-License-Identifier: AGPL-3.0-only

import Foundation
import Serialization
import SerializationJSON

extension AnalysisValue: JSONSerializable, JSONDeserializable {

  // MARK: Public

  public static func deserialize(
    from decoder: consuming some JSONDeserializerProtocol & ~Copyable &
      ~Escapable
  ) throws(DeserializationError) -> Self {
    try decoder.deserializeAny(Visitor())
  }

  public func serialize(
    to serializer: consuming some JSONSerializerProtocol & ~Copyable &
      ~Escapable
  ) throws(SerializationError) {
    switch self {
    case .null: try serializer.serializeNil()

    case .bool(let value): try serializer.serialize(value)

    case .number(let value):
      if let integer = Int(exactly: value) {
        try serializer.serialize(integer)
      } else {
        try serializer.serialize(value)
      }

    case .string(let value): try serializer.serialize(value)

    case .array(let values): try serializer.serialize(values)

    case .object(let fields): try serializer.serialize(fields)
    }
  }

  // MARK: Private

  private struct Visitor: JSONDeserializationVisitor {
    typealias DeserializedValue = AnalysisValue

    var prefersArbitraryPrecisionNumbers: Bool {
      true
    }

    func visit(deserializer: inout some JSONDictionaryDeserializer & ~Copyable & ~Escapable) throws(DeserializationError)
      -> AnalysisValue
    {
      var object = [String: AnalysisValue]()
      while let key = try deserializer.nextKey() {
        guard object[key] == nil else { throw .dataCorrupted(message: "Duplicate RPC key") }
        object[key] = try deserializer.nextValue().deserialize(AnalysisValue.self)
      }

      return .object(object)
    }

    func visit(deserializer: inout some JSONArrayDeserializer & ~Copyable & ~Escapable) throws(DeserializationError)
      -> AnalysisValue
    {
      var array = [AnalysisValue]()
      while let element = try deserializer.nextElement() {
        array.append(try element.deserialize(AnalysisValue.self))
      }

      return .array(array)
    }

    func visitArbitraryPrecisionNumber(_ span: UTF8Span) throws(DeserializationError) -> AnalysisValue {
      try visitArbitraryPrecisionNumber(String(copying: span))
    }

    func visitArbitraryPrecisionNumber(_ value: String) throws(DeserializationError) -> AnalysisValue {
      // Double accepts leading zeroes and an empty fractional part. Neither
      // is valid on the JSON wire, even when an RPC field is ignored later.
      let bytes = value.utf8.dropFirst(value.hasPrefix("-") ? 1 : 0)
      guard let first = bytes.first, (48 ... 57).contains(first) else {
        throw .dataCorrupted(message: "Invalid RPC number")
      }

      if first == 48, let next = bytes.dropFirst().first, (48 ... 57).contains(next) {
        throw .dataCorrupted(message: "Leading zero in RPC number")
      }

      if let dot = bytes.firstIndex(of: 46) {
        guard let next = bytes[dot...].dropFirst().first, (48 ... 57).contains(next) else {
          throw .dataCorrupted(message: "Empty fraction in RPC number")
        }
      }

      guard let number = Double(value), number.isFinite, abs(number) <= 9_007_199_254_740_991 else {
        throw .dataCorrupted(message: "Invalid or inexact RPC number")
      }

      return .number(number)
    }

    func visit(_ value: Bool) -> AnalysisValue {
      .bool(value)
    }

    func visitNone() -> AnalysisValue {
      .null
    }

    func visitUTF8Bytes(_ value: UTF8Span) -> AnalysisValue {
      .string(String(copying: value))
    }

    func visitString(_ value: String) -> AnalysisValue {
      .string(value)
    }
  }

}
