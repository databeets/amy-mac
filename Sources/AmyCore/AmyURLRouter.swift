import Foundation

/// Pre-filled capture context parsed from `amy://capture?...` or clipboard quick capture.
public struct CapturePrefill: Equatable, Sendable {
    public var link: String?
    public var preview: String?
    public var channel: String?
    public var ts: String?
    public var intent: String?

    public init(
        link: String? = nil,
        preview: String? = nil,
        channel: String? = nil,
        ts: String? = nil,
        intent: String? = nil
    ) {
        self.link = Self.clean(link)
        self.preview = Self.clean(preview)
        self.channel = Self.clean(channel)
        self.ts = Self.clean(ts)
        self.intent = Self.clean(intent)
    }

    private static func clean(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
            !trimmed.isEmpty
        else {
            return nil
        }
        return trimmed
    }
}

/// Notification payload parsed from `amy://notify?title=<t>&body=<b>&link=<optional>`.
public struct AmyNotificationPayload: Equatable, Sendable {
    public var title: String
    public var body: String
    public var link: String?

    public init(title: String, body: String = "", link: String? = nil) {
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedLink = link?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.link = (cleanedLink?.isEmpty == false) ? cleanedLink : nil
    }
}

/// Supported routes for the `amy://` custom URL scheme.
public enum AmyRoute: Equatable, Sendable {
    case capture(CapturePrefill)
    case parkedWalkthrough
    case notify(AmyNotificationPayload)
}

/// Parses incoming `amy://` URLs into typed `AmyRoute` actions.
public enum AmyURLRouter {
    public static func parse(_ url: URL) -> AmyRoute? {
        guard let scheme = url.scheme?.lowercased(), scheme == "amy" else {
            return nil
        }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            let host = components.host?.lowercased(),
            !host.isEmpty
        else {
            return nil
        }

        let path = components.path
        guard path.isEmpty || path == "/" else {
            return nil
        }

        let queryItems = components.queryItems ?? []

        switch host {
        case "capture":
            return .capture(
                CapturePrefill(
                    link: queryValue("link", in: queryItems),
                    preview: queryValue("preview", in: queryItems),
                    channel: queryValue("channel", in: queryItems),
                    ts: queryValue("ts", in: queryItems),
                    intent: queryValue("intent", in: queryItems)
                )
            )

        case "parked":
            return .parkedWalkthrough

        case "notify":
            guard let title = queryValue("title", in: queryItems) else {
                return nil
            }
            let body = queryValue("body", in: queryItems) ?? ""
            let link = queryValue("link", in: queryItems)
            return .notify(AmyNotificationPayload(title: title, body: body, link: link))

        default:
            return nil
        }
    }

    private static func queryValue(_ name: String, in items: [URLQueryItem]) -> String? {
        guard let raw = items.first(where: { $0.name == name })?.value else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
