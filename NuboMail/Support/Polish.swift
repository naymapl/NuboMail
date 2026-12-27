import Foundation

/// Picks the Polish plural form for a count: `one` for 1, `few` for 2–4 (but not 12–14), `many` otherwise.
func plural(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
	if n == 1 { return one }
	let lastDigit = n % 10, lastTwo = n % 100
	if (2...4).contains(lastDigit) && !(12...14).contains(lastTwo) { return few }
	return many
}
