import Foundation

/// Bytes to text for whatever character set mail declares (or fails to).
enum Charset {
	static func decode(_ bytes: some Collection<UInt8>, label: String?) -> String {
		let name = label?.trimmed.trimmingCharacters(in: ["\"", "'"]).lowercased() ?? ""
		if name.isEmpty || name == "us-ascii" || name == "ascii" || name.hasPrefix("utf-8") || name == "utf8" || name.hasPrefix("unknown") || name.hasPrefix("x-unknown") {
			let data = Array(bytes)
			if let text = String(validating: data) { return text }
			// Declared (or implied) UTF-8 that is not: a legacy 8-bit set when nothing was declared,
			// otherwise UTF-8 with the broken characters marked.
			return name.hasPrefix("utf") ? String(utf8: data) : legacy(data)
		}
		let data = Data(bytes)
		// Browsers read these two labels as their Windows supersets; mail relies on it.
		let resolved = name == "iso-8859-1" || name == "latin1" ? "windows-1252" : name
		let encoding = CFStringConvertIANACharSetNameToEncoding(resolved as CFString)
		if encoding != kCFStringEncodingInvalidId {
			let native = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding))
			if let text = String(data: data, encoding: native) { return text }
			// One bad byte makes the whole conversion fail; single-byte sets fall back per byte.
			if resolved == "windows-1252" { return String(data: data, encoding: .isoLatin1) ?? "" }
			// A multi-byte character cut in half at the end of a partly fetched message.
			for cut in 1...3 where data.count > cut {
				if let text = String(data: data.dropLast(cut), encoding: native) { return text }
			}
		}
		return String(validating: Array(bytes)) ?? legacy(Array(bytes))
	}

	/// Undeclared 8-bit text. NuboMail's readers mostly get Central European mail, so that is the guess.
	private static func legacy(_ bytes: [UInt8]) -> String {
		// A UTF-8 character cut in half at the end is not a reason to give up on UTF-8.
		for cut in 1...3 where bytes.count > cut {
			if bytes[bytes.count - cut] >= 0xC0, let text = String(validating: Array(bytes.dropLast(cut))) { return text }
		}
		return String(data: Data(bytes), encoding: .windowsCP1250) ?? String(utf8: bytes)
	}
}

extension String {
	/// The bytes as UTF-8, or nil when they are not valid UTF-8.
	init?(validating bytes: [UInt8]) {
		guard bytes.allSatisfy({ $0 < 0x80 }) || Self.isUTF8(bytes) else { return nil }
		self.init(decoding: bytes, as: UTF8.self)
	}

	private static func isUTF8(_ bytes: [UInt8]) -> Bool {
		var decoder = UTF8(), iterator = bytes.makeIterator()
		while true {
			switch decoder.decode(&iterator) {
			case .scalarValue: continue
			case .emptyInput: return true
			case .error: return false
			}
		}
	}
}

/// Transfer encodings, decoded leniently: characters that do not belong are skipped.
enum TransferEncoding {
	private static let base64Values: [UInt8] = {
		var table = [UInt8](repeating: 0xFF, count: 256)
		for (value, byte) in "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8.enumerated() { table[Int(byte)] = UInt8(value) }
		table[Int(UInt8(ascii: "-"))] = 62; table[Int(UInt8(ascii: "_"))] = 63
		return table
	}()

	static func base64(_ input: ArraySlice<UInt8>) -> [UInt8] {
		var out: [UInt8] = []
		out.reserveCapacity(input.count * 3 / 4 + 3)
		var bits: UInt32 = 0, count = 0
		base64Values.withUnsafeBufferPointer { table in
			input.withUnsafeBufferPointer { bytes in
				for byte in bytes {
					// Padding ends a run; some senders join several padded runs together.
					if byte == UInt8(ascii: "=") { bits = 0; count = 0; continue }
					let value = table[Int(byte)]
					if value == 0xFF { continue }
					bits = bits << 6 | UInt32(value)
					count += 1
					switch count {
					case 2: out.append(UInt8(truncatingIfNeeded: bits >> 4))
					case 3: out.append(UInt8(truncatingIfNeeded: bits >> 2))
					case 4: out.append(UInt8(truncatingIfNeeded: bits)); bits = 0; count = 0
					default: break
					}
				}
			}
		}
		return out
	}

	static func hex(_ byte: UInt8) -> UInt8? {
		switch byte {
		case 0x30...0x39: byte - 0x30
		case 0x41...0x46: byte - 0x41 + 10
		case 0x61...0x66: byte - 0x61 + 10
		default: nil
		}
	}

	/// Quoted-printable. In a header (`header`) an underscore is a space.
	static func quotedPrintable(_ input: ArraySlice<UInt8>, header: Bool = false) -> [UInt8] {
		var out: [UInt8] = []
		out.reserveCapacity(input.count)
		var i = input.startIndex
		let end = input.endIndex
		while i < end {
			let byte = input[i]
			if byte == UInt8(ascii: "=") {
				if i + 2 < end, let high = hex(input[i + 1]), let low = hex(input[i + 2]) {
					out.append(high << 4 | low)
					i += 3
					continue
				}
				// A soft line break, possibly with stray spaces before the end of the line.
				var j = i + 1
				while j < end, input[j] == 0x20 || input[j] == 0x09 { j += 1 }
				if j >= end { break }
				if input[j] == 0x0D || input[j] == 0x0A {
					if input[j] == 0x0D, j + 1 < end, input[j + 1] == 0x0A { j += 1 }
					i = j + 1
					continue
				}
				out.append(byte)
			} else {
				out.append(header && byte == UInt8(ascii: "_") ? 0x20 : byte)
			}
			i += 1
		}
		return out
	}
}
