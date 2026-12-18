import AppKit

/// The short sound played when messages go to Trash. It uses the sounds macOS itself ships with
/// (Finder's and the Dock's trash sounds), played from the system folder, so none are bundled here.
enum DeleteSound {
	static let key = "deleteSound"
	static let defaultValue = "finder"

	/// The choices shown in Settings: off, or one of the system trash sounds.
	static let options: [(label: String, value: String)] = [
		(L("Off", "Wyłączony"), "off"),
		(L("Finder Trash", "Kosz Findera"), "finder"),
		(L("Dock Trash", "Kosz w Docku"), "dock"),
	]

	private static let folder = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds"
	private static let files = ["finder": "finder/move to trash.aif", "dock": "dock/drag to trash.aif"]

	static var current: String { UserDefaults.standard.string(forKey: key) ?? defaultValue }

	/// Plays the chosen sound, unless it is off here or interface sound effects are off in System Settings.
	static func play(_ choice: String? = nil) {
		let choice = choice ?? current
		guard let file = files[choice] else { return }
		let uiSounds = UserDefaults(suiteName: UserDefaults.globalDomain)?.object(forKey: "com.apple.sound.uiaudio.enabled") as? Int ?? 1
		guard uiSounds != 0 else { return }
		DispatchQueue.main.async {
			NSSound(contentsOf: URL(fileURLWithPath: "\(folder)/\(file)"), byReference: true)?.play()
		}
	}
}
