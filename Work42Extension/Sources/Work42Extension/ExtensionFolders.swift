// ExtensionFolders.swift — `services.folders` over the extension wire (SDK 3.7.0, WOR-903).
//
// Wire, the diskRead shapes: `folders.stat` takes an `ExtensionPayload.Path`, `folders.list` an `ExtensionPayload.DiskList`,
// `folders.read` an `ExtensionPayload.DiskRead`, `folders.create` a `FolderCreateRequest` (with a request id: it never runs
// twice), `folders.watch` a host stream of `ExtensionPayload.Path`. The rule reads the path (`folderAccess`), so these shapes
// are fixed by `ExtensionCallPolicy.swift`. Scaffold (WP0): the proxy answers with the protocol's 'host lacks' defaults and the
// host refuses every call with `notImplementedYet`, after the gate. WP-D fills in the proxy methods and `dispatchFolders`.

import Foundation
import Work42PluginKit

extension ExtensionNativeProxy: WidgetFolderService {}

extension ExtensionHostServer {
    /// Answers the `folders.*` calls. The gate has already checked (and the host resolved) the folder's target.
    func dispatchFolders(_ name: ExtensionCallName, _ call: ExtensionCall, recheck: Recheck?) async throws -> ExtensionReply {
        throw Self.notImplementedYet(name)
    }
}
