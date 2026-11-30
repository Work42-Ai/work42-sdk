// ExtensionScreenCapture.swift — `services.screenCapture` over the extension wire (SDK 3.7.0, WOR-903).
//
// `screenCapture.windows` and `screenCapture.capture` are gated (`screen-recording`). A capture whose target is `.picker`
// travels as `screenCapture.pick` instead, which is open: the person picks the window in macOS's picker, and that pick is the
// consent. Captures run only from a widget shown on screen; a background agent's call is refused here (a scope rule).

import Foundation
import Work42PluginKit

extension ExtensionPayload {
    nonisolated public struct ScreenWindows: Codable, Sendable {
        public var windows: [ScreenWindow]
        public init(windows: [ScreenWindow]) { self.windows = windows }
    }
}

extension ExtensionNativeProxy: WidgetScreenCaptureService {
    public func windows() async throws -> [ScreenWindow] {
        try await captureCall(.screenCaptureWindows, ExtensionEmpty(), as: ExtensionPayload.ScreenWindows.self,
                              what: "screenCapture.windows()").windows
    }

    public func capture(_ request: ScreenCaptureRequest) async throws -> CapturedImage {
        let name: ExtensionCallName = request.target.kind == ScreenCaptureTarget.picker.kind ? .screenCapturePick : .screenCaptureCapture
        return try await captureCall(name, request, as: CapturedImage.self, what: "screenCapture.capture(_:)")
    }
}

extension ExtensionHostServer {
    /// Answers the `screenCapture.*` calls. The gate has already checked them.
    func dispatchScreenCapture(_ name: ExtensionCallName, _ call: ExtensionCall, recheck: Recheck?) async throws -> ExtensionReply {
        func args<T: Decodable>(_ type: T.Type) throws -> T { try ExtensionJSON.decode(type, from: call.payload) }
        try Self.requireShownWidget(call)
        let screen = try captureCapabilities(call, what: name.rawValue).screenCapture
        switch name {
        case .screenCaptureWindows:
            return try .success(ExtensionPayload.ScreenWindows(windows: try await screen.windows()))
        case .screenCaptureCapture:
            // The open call is the picker; a picker target on the gated call would still need the permission, so it is
            // refused rather than quietly treated as either.
            let request = try args(ScreenCaptureRequest.self)
            guard request.target.kind != ScreenCaptureTarget.picker.kind else {
                throw WidgetServiceError(message: "screenCapture.capture cannot take the picker target",
                                         suggestion: "send it as screenCapture.pick (the SDK's proxy does)")
            }
            return try .success(try await screen.capture(request))
        case .screenCapturePick:
            // Whatever target was sent, this open call only ever shows the picker.
            var request = try args(ScreenCaptureRequest.self)
            request.target = .picker
            return try .success(try await screen.capture(request))
        default:
            throw Self.notImplementedYet(name)
        }
    }
}
