import Foundation
import StreamingCore

enum NowPlayingScripts {
    static func appleMusic() -> SongMetadata? {
        run("""
        tell application "Music"
            if it is running then
                if player state is playing then
                    return (artist of current track as string) & tab & (name of current track as string) & tab & (album of current track as string)
                end if
            end if
        end tell
        """)
    }

    static func spotify() -> SongMetadata? {
        run("""
        tell application "Spotify"
            if it is running then
                if player state is playing then
                    return (artist of current track as string) & tab & (name of current track as string) & tab & (album of current track as string)
                end if
            end if
        end tell
        """)
    }

    private static func run(_ source: String) -> SongMetadata? {
        var error: NSDictionary?
        guard let script = NSAppleScript(source: source) else { return nil }
        let result = script.executeAndReturnError(&error)
        if error != nil { return nil }
        let text = result.stringValue ?? ""
        let parts = text.components(separatedBy: "\t")
        guard parts.count >= 2 else { return nil }
        return SongMetadata(artist: parts[0], title: parts[1], album: parts.count > 2 ? parts[2] : "")
    }
}
