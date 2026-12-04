import Foundation

/// The model check's results, sent to the backend once a check is finished.
extension NetworkManager {
    /// `POST /api/v1/model-check` with the check in COCO form and the app's scores (`ModelCheck.coco()`). Any 2xx
    /// counts as received, whatever its body.
    public func postModelCheck(_ check: ModelCheck) async throws {
        _ = try await send(method: "POST", path: "model-check", json: try check.coco())
    }
}
