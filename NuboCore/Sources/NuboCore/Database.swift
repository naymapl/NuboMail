import Foundation
import SQLite3

/// What can be bound to a statement.
protocol SQLValue {}
extension String: SQLValue {}
extension Int: SQLValue {}
extension Int64: SQLValue {}
extension UInt32: SQLValue {}
extension Bool: SQLValue {}

private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// One row of a running query.
struct Row {
	fileprivate let statement: OpaquePointer

	func text(_ column: Int32) -> String { optionalText(column) ?? "" }
	func optionalText(_ column: Int32) -> String? {
		guard let bytes = sqlite3_column_text(statement, column) else { return nil }
		let length = Int(sqlite3_column_bytes(statement, column))
		return String(decoding: UnsafeBufferPointer(start: bytes, count: length), as: UTF8.self)
	}
	func int(_ column: Int32) -> Int64 { sqlite3_column_int64(statement, column) }
	func count(_ column: Int32) -> UInt32 { UInt32(clamping: int(column)) }
	func bool(_ column: Int32) -> Bool { int(column) != 0 }
}

/// A thin SQLite connection. Not safe to share between threads: `Store` holds a lock around each.
final class Database {
	private var handle: OpaquePointer?
	private var cache: [String: OpaquePointer] = [:]

	init(path: String) throws {
		let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX
		guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK else {
			let error = failure()
			sqlite3_close_v2(handle)
			throw error
		}
		sqlite3_busy_timeout(handle, 5000)
		try script("PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL; PRAGMA foreign_keys = ON;")
	}

	deinit {
		for statement in cache.values { sqlite3_finalize(statement) }
		sqlite3_close_v2(handle)
	}

	private func failure() -> CoreError {
		.Storage(message: handle.flatMap { sqlite3_errmsg($0) }.map { String(cString: $0) } ?? "SQLite")
	}

	func script(_ sql: String) throws {
		guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw failure() }
	}

	private func prepare(_ sql: String, _ values: [SQLValue?]) throws -> OpaquePointer {
		let statement: OpaquePointer
		if let cached = cache[sql] {
			statement = cached
		} else {
			var fresh: OpaquePointer?
			guard sqlite3_prepare_v3(handle, sql, -1, UInt32(SQLITE_PREPARE_PERSISTENT), &fresh, nil) == SQLITE_OK, let fresh else { throw failure() }
			cache[sql] = fresh
			statement = fresh
		}
		for (offset, value) in values.enumerated() {
			let index = Int32(offset + 1)
			let status = switch value {
			case let text as String:
				sqlite3_bind_text(statement, index, text, Int32(text.utf8.count), transient)
			case let number as Int64: sqlite3_bind_int64(statement, index, number)
			case let number as Int: sqlite3_bind_int64(statement, index, Int64(number))
			case let number as UInt32: sqlite3_bind_int64(statement, index, Int64(number))
			case let flag as Bool: sqlite3_bind_int64(statement, index, flag ? 1 : 0)
			default: sqlite3_bind_null(statement, index)
			}
			guard status == SQLITE_OK else { sqlite3_reset(statement); throw failure() }
		}
		return statement
	}

	func query<T>(_ sql: String, _ values: [SQLValue?] = [], _ read: (Row) -> T) throws -> [T] {
		let statement = try prepare(sql, values)
		defer { sqlite3_reset(statement); sqlite3_clear_bindings(statement) }
		var rows: [T] = []
		while true {
			switch sqlite3_step(statement) {
			case SQLITE_ROW: rows.append(read(Row(statement: statement)))
			case SQLITE_DONE: return rows
			default: throw failure()
			}
		}
	}

	func first<T>(_ sql: String, _ values: [SQLValue?] = [], _ read: (Row) -> T) throws -> T? {
		let statement = try prepare(sql, values)
		defer { sqlite3_reset(statement); sqlite3_clear_bindings(statement) }
		switch sqlite3_step(statement) {
		case SQLITE_ROW: return read(Row(statement: statement))
		case SQLITE_DONE: return nil
		default: throw failure()
		}
	}

	func exists(_ sql: String, _ values: [SQLValue?]) throws -> Bool { try first(sql, values) { _ in true } ?? false }

	/// Runs a statement and returns how many rows it changed.
	@discardableResult
	func run(_ sql: String, _ values: [SQLValue?] = []) throws -> Int {
		_ = try query(sql, values) { _ in }
		return Int(sqlite3_changes(handle))
	}

	func transaction<T>(_ work: () throws -> T) throws -> T {
		try script("BEGIN IMMEDIATE")
		do {
			let result = try work()
			try script("COMMIT")
			return result
		} catch {
			try? script("ROLLBACK")
			throw error
		}
	}
}
