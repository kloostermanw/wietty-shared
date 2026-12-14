import Foundation

extension ControlMethod {
    public static let terminalSetProfile = "terminal.set_profile"
}

/// What a terminal of the serving Mac answers a program that asks about it. Sent by
/// this Mac's own window, on the local socket only. The type validates nothing: the server does.
public struct TerminalProfileSettings: Codable, Equatable, Sendable {
    public struct CellPixels: Codable, Equatable, Sendable {
        public var width: Int
        public var height: Int

        public init(width: Int, height: Int) {
            self.width = width
            self.height = height
        }
    }

    public var primaryAttributes: [Int]
    public var secondaryAttributes: [Int]
    public var xtversion: String
    /// Base64.
    public var enquiry: String
    /// "light" or "dark".
    public var colorScheme: String
    /// "#rrggbb".
    public var foreground: String
    public var background: String
    public var cursor: String?
    public var palette: [String]
    public var cellPixels: CellPixels?
    public var graphemeClustering: Bool
    public var desktopNotifications: Bool

    public init(primaryAttributes: [Int], secondaryAttributes: [Int], xtversion: String, enquiry: String,
                colorScheme: String, foreground: String, background: String, cursor: String?,
                palette: [String], cellPixels: CellPixels?, graphemeClustering: Bool,
                desktopNotifications: Bool) {
        self.primaryAttributes = primaryAttributes
        self.secondaryAttributes = secondaryAttributes
        self.xtversion = xtversion
        self.enquiry = enquiry
        self.colorScheme = colorScheme
        self.foreground = foreground
        self.background = background
        self.cursor = cursor
        self.palette = palette
        self.cellPixels = cellPixels
        self.graphemeClustering = graphemeClustering
        self.desktopNotifications = desktopNotifications
    }
}
