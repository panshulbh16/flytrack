/// UIKit may snapshot the scene as soon as its notification completion runs.
public func finishNotificationOnMain<Result: Sendable>(
    _ handle: @escaping @MainActor @Sendable () async -> Result,
    completion: @escaping @MainActor @Sendable (Result) -> Void
) {
    Task { @MainActor in
        let result = await handle()
        completion(result)
    }
}
