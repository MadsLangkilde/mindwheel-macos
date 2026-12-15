import Foundation

/// A turn that failed because Claude couldn't be reached (no network, DNS, the API down or overloaded): its error
/// gets a Try Again button, which carries the session on where it was.
public enum ConnectionDrop {
    static let patterns = [
        "can't reach the api", "cannot reach the api", "enotfound", "econnrefused", "econnreset", "etimedout", "eai_again",
        "enetunreach", "ehostunreach", "connection error", "network error", "fetch failed", "socket hang up",
        "request timed out", "overloaded", "service unavailable", "bad gateway", "gateway timeout",
    ]

    public static func matches(_ error: String?) -> Bool {
        guard let e = error?.lowercased(), !e.isEmpty else { return false }
        if patterns.contains(where: e.contains) { return true }
        return e.range(of: #"api error:?\s*(5\d\d|529)\b"#, options: .regularExpression) != nil
    }

    public static let carryOn = "The connection to the API dropped in the middle of your work, and it is back now. Check where you were (the files you were changing, `git status`, the last command you ran), then carry on where you left off."

    public static let display = "Carry on: the connection is back"
}
