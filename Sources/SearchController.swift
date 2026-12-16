import Foundation

struct SearchResults: Sendable {
    let calculation: CalculatorResult?
    let matches: [(entry: AppEntry, highlight: MatchHighlight)]
}

@MainActor
final class SearchController {
    private struct Query: Sendable {
        let request: SearchRequest
        let apps: [AppEntry]
        let history: UsageHistory
        let rememberKeywords: Bool

        func evaluate() -> SearchResults {
            let calculation = Calculator.evaluate(request.term)
            let matches = ranked(apps, for: request, history: history,
                                 rememberKeywords: rememberKeywords, limit: 30)
            return SearchResults(calculation: calculation,
                                 matches: matches.map { ($0, $0.matchHighlight(for: request)) })
        }
    }

    private var task: Task<Void, Never>?
    private var pending: (query: Query, apply: @MainActor (SearchResults) -> Void)?

    func search(_ request: SearchRequest, in apps: [AppEntry], history: UsageHistory,
                rememberKeywords: Bool, apply: @escaping @MainActor (SearchResults) -> Void) {
        cancel()
        let query = Query(request: request, apps: apps, history: history, rememberKeywords: rememberKeywords)
        pending = (query, apply)
        task = Task.detached(priority: .userInitiated) { [weak self] in
            guard !Task.isCancelled else { return }
            let results = query.evaluate()
            await self?.complete(results)
        }
    }

    private func complete(_ results: SearchResults) {
        // Check on the main actor: a newer query may have arrived while waiting for it.
        guard !Task.isCancelled, let pending else { return }
        self.pending = nil
        task = nil
        pending.apply(results)
    }

    // A key action immediately after typing must use the latest query.
    func flush() {
        guard let pending else { return }
        cancel()
        pending.apply(pending.query.evaluate())
    }

    func cancel() {
        task?.cancel()
        task = nil
        pending = nil
    }
}
