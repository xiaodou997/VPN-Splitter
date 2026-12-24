// SPDX-License-Identifier: MIT
#if os(macOS)
import Foundation
import Combine

@MainActor
final class ApplicationInspectionModel: ObservableObject {
    enum State: Equatable {
        case idle, checking, checked(ApplicationRouteInspection), failed(String), expired
    }

    @Published private(set) var state = State.idle
    private var job: Task<Void, Never>?
    private let lifetime: Duration

    init(lifetime: Duration = .seconds(30)) { self.lifetime = lifetime }

    var report: ApplicationRouteInspection? {
        guard case .checked(let value) = state else { return nil }
        return value
    }

    func invalidate() {
        job?.cancel()
        job = nil
        state = .idle
    }

    func check(_ review: ApplicationReview,
               inspect: @escaping @Sendable (ApplicationReview) async throws -> ApplicationRouteInspection = {
                   try await NativeApplicationInspector.shared.inspect($0)
               }) {
        invalidate()
        guard review.direction == .include, review.complete else { return }
        state = .checking
        job = Task { [weak self, lifetime] in
            do {
                let result = try await inspect(review)
                try Task.checkCancellation()
                self?.state = .checked(result)
                try await Task.sleep(for: lifetime)
                try Task.checkCancellation()
                self?.state = .expired
            } catch {
                guard !Task.isCancelled else { return }
                let reason = (error as? ApplicationSplitFailure)?.message ?? "未能完整核对系统规则，请重新扫描应用。"
                self?.state = .failed(reason)
            }
        }
    }
}
#endif
