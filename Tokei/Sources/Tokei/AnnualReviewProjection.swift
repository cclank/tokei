import Foundation

/// Build a single snapshot for the poster, the receipt and every export.
/// Device counters are authoritative. Model rows and dated events can be
/// partial, or can outlive the version of the ledger they were derived from.
enum AnnualReviewProjection {
    static func estimate(from usage: Usage, year: Int, merged: Bool = false) -> AnnualEstimate? {
        // The local preview and receipt reconcile the same per-tool daily amounts.
        // A merged preview takes each device's published counters exactly once.
        if !merged, let price = usage.annualPrice {
            guard price.year == year else { return nil }
            return AnnualEstimate(usd: price.cost, partial: (price.cost_cny ?? 0) > 0)
        }
        return AnnualEstimate(usd: DashboardView.usageTotalCost(usage, .year),
                              partial: DashboardView.usageTotalCNY(usage, .year) > 0)
    }

    static func previousEstimate(year: Int, local: [DailyCost], peers: [PeerDevice],
                                 retained: AnnualLedgerPrice? = nil) -> AnnualEstimate? {
        let dateFormat = Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day()
        let prefix = "\(year)-"
        let requested = RangeBoundary(start: "\(year)-01-01", end: "\(year + 1)-01-01")
        var usd = 0.0
        var partial = false
        func include(_ days: [DailyCost]) {
            for row in days where row.date.hasPrefix(prefix) {
                guard row.date.count == 10, let date = try? dateFormat.parse(row.date),
                      dateFormat.format(date) == row.date else { continue }
                usd += max(0, row.total)
                if (row.cost_cny ?? 0) > 0 { partial = true }
            }
        }
        if let retained, retained.year == year {
            usd = retained.cost
            partial = (retained.cost_cny ?? 0) > 0
        } else {
            include(local)
        }
        for peer in peers {
            if peer.rangeBounds[RangeKey.year.rawValue] == requested {
                usd += DashboardView.usageTotalCost(peer.usage, .year)
                if DashboardView.usageTotalCNY(peer.usage, .year) > 0 { partial = true }
            } else {
                include(peer.dashboard?.daily ?? [])
            }
        }
        return AnnualEstimate(usd: usd, partial: partial)
    }

    static func make(_ original: WrappedStoryPayload, year: Int, peers: [PeerDevice],
                     local: Usage?, combined: Usage?, now: Date = Date()) -> WrappedStoryData {
        var payload = original
        let requested = RangeBoundary(start: "\(year)-01-01", end: "\(year + 1)-01-01")
        let bounds = SyncManager.currentRangeBounds(now: now)
        let current = requested == bounds[.year]
        let through = min(original.story?.today ?? bounds[.today]?.start ?? "\(year)-12-31", "\(year)-12-31")
        var scope = WrappedStoryScope(cursorAccount: original.cursor_account_tokens ?? 0)
        let matched = peers.filter { $0.rangeBounds[RangeKey.year.rawValue] == requested }
        let relevant = current ? matched : peers
        let closed = WrappedStory.isClosed(year: year, on: now)
        var knownYears = Set(payload.wrapped_years ?? [])
        for peer in peers {
            for row in peer.dashboard?.daily ?? [] where row.tokens > 0 {
                if let candidate = Int(row.date.prefix(4)) { knownYears.insert(candidate) }
            }
        }
        payload.wrapped_years = knownYears.sorted(by: >)
        func finish() -> WrappedStoryData {
            WrappedStoryData(payload: payload, year: year, isClosed: closed, othersName: L("其他"), scope: scope)
        }

        // Preserve the local collector's richer fixed-year breakdown. When
        // its exact range snapshot exists, recover retained output/cache detail.
        if relevant.isEmpty {
            if current, let local, DashboardView.usageTotalTokens(local, .year) == payload.wrapped.total_tokens {
                let ledger = local.dashboardTools(.year)
                payload.models = modelRows(local, detail: original)
                let parts = components(ledger)
                if parts.components == payload.wrapped.total_tokens {
                    scope.split = (parts.input, parts.output, parts.read, parts.write)
                }
            }
            return finish()
        }

        var dated: [String: DailyCost] = [:]
        let dayFormat = Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day()
        func include(_ date: String, tokens: Int, cost: Double) -> Bool {
            guard date.hasPrefix("\(year)-"), date <= through, date.count == 10,
                  let parsed = try? dayFormat.parse(date), dayFormat.format(parsed) == date else { return false }
            var day = dated[date] ?? DailyCost(date: date, claude: 0, codex: 0, total: 0)
            day.tokens += max(0, tokens)
            day.total += max(0, cost)
            dated[date] = day
            return true
        }
        for row in original.daily ?? [] {
            _ = include(row.date, tokens: row.tokens ?? 0, cost: row.total ?? 0)
        }

        let useDashboard = current && combined != nil
        var summary = original.wrapped
        var tools = original.tool_tokens ?? [:]
        var models = original.models
        var parts = DashboardTokenBreakdown()
        if let combined, useDashboard {
            summary = DashboardView.wrappedData(from: combined, period: .year, models: [], fallback: nil)
            let ledger = combined.dashboardTools(.year)
            tools = ledger.mapValues(\.total)
            parts = components(ledger)
            // Never sum merged model lists. An overfull tool on one peer must
            // not cancel a gap in another peer's model history.
            if let local {
                models = modelRows(local, detail: original)
            }
        }
        var sources: [WrappedData] = []
        for peer in relevant {
            let exact = peer.rangeBounds[RangeKey.year.rawValue] == requested
            var dailyTokens = 0, dailyCost = 0.0, cny = 0.0
            for row in peer.dashboard?.daily ?? [] {
                if include(row.date, tokens: row.tokens, cost: row.total) {
                    dailyTokens += max(0, row.tokens)
                    dailyCost += max(0, row.total)
                    cny += max(0, row.cost_cny ?? 0)
                }
            }
            if exact {
                let ledger = peer.usage.dashboardTools(.year)
                if let data = peer.dashboard?.wrapped[WrappedPeriod.year.rawValue] { sources.append(data) }
                else if !ledger.isEmpty { scope.partialProjects = true }
                if !useDashboard {
                    summary.total_tokens += ledger.values.reduce(0) { $0 + $1.total }
                    summary.total_cost += DashboardView.usageTotalCost(peer.usage, .year)
                    let recordedCNY = DashboardView.usageTotalCNY(peer.usage, .year)
                    summary.cost_cny = (summary.cost_cny ?? 0) + (recordedCNY > 0 ? recordedCNY : cny)
                    for (key, part) in ledger { tools[key, default: 0] += part.total }
                }
                models += modelRows(peer.usage)
            } else if dailyTokens > 0 || dailyCost > 0 {
                // A historical year cannot borrow today's models or counters.
                summary.total_tokens += dailyTokens
                summary.total_cost += dailyCost
                summary.cost_cny = (summary.cost_cny ?? 0) + cny
                scope.partialProjects = true
            } else {
                continue
            }
            scope.devices += 1
        }
        let days = dated.values.sorted { $0.date < $1.date }
        summary = DashboardView.combinedWrapped(summary, local: original.wrapped, peers: sources, daily: days)
        summary.period = String(year)
        let projects = [original.wrapped] + sources
        let names = Set(projects.flatMap { $0.projects.map(\.name) })
        let minimum = max(names.count, projects.compactMap(\.project_count).max() ?? 0)
        scope.partialProjects = scope.partialProjects || projects.contains {
            $0.project_count == nil || ($0.project_count ?? 0) > $0.projects.count
        }
        summary.project_count = minimum
        summary.project_tokens = scope.partialProjects ? nil : projects.compactMap(\.project_tokens).reduce(0, +)
        scope.partialDays = days.reduce(0) { $0 + $1.tokens } != summary.total_tokens
        if useDashboard {
            scope.split = (parts.input, parts.output, parts.read, parts.write)
        }
        payload.wrapped = summary
        payload.daily = days.map { WrappedStoryDay(date: $0.date, tokens: $0.tokens, total: $0.total) }
        payload.models = models
        payload.tool_tokens = tools
        // The peer protocol has no monthly tool split or comparable prior-year
        // baseline. A local-only trend must not be described as multi-device.
        payload.tool_months = nil
        payload.story?.previous_year = nil
        return finish()
    }

    private static func components(_ ledger: [String: DashboardTokenBreakdown]) -> DashboardTokenBreakdown {
        ledger.values.reduce(into: DashboardTokenBreakdown()) { $0.add($1) }
    }

    private static func modelRows(_ usage: Usage, detail: WrappedStoryPayload? = nil) -> [WrappedStoryModelRow] {
        let ledger = usage.dashboardTools(.year)
        let rows = DashboardView.usageModels(from: usage, period: .year).map {
            WrappedStoryModelRow(name: $0.name, cost: $0.cost, cost_unverified: $0.cost_unverified,
                                 cost_cny: $0.cost_cny, tool: $0.tool,
                                 in: $0.in, out: $0.out, cr: $0.cr, cw: $0.cw, reason: $0.reason, tokens: $0.tokens)
        }
        let snapshot = Dictionary(grouping: rows, by: \.tool)
        let history = Dictionary(grouping: detail?.models ?? [], by: \.tool)
        func count(_ rows: [WrappedStoryModelRow]) -> Int {
            rows.reduce(0) { $0 + max(0, $1.tokens ?? 0) }
        }
        return ledger.keys.sorted().flatMap { key -> [WrappedStoryModelRow] in
            guard let total = ledger[key]?.total else { return [] }
            // The dashboard has compatibility labels for legacy aggregate-only
            // snapshots. Neither those labels nor a last-used model is a breakdown.
            let aggregateOnly: Bool
            switch key {
            case "codex": aggregateOnly = usage.codex.ranges.year.models.isEmpty
            case "codex_reserve": aggregateOnly = usage.codex.reserveRanges?.year.models.isEmpty != false
            case "grok": aggregateOnly = usage.grok.ranges.year.models.isEmpty
            case "qoder", "qoderwork": aggregateOnly = true
            case "qodercli": aggregateOnly = usage.qodercli.ranges.year.models.isEmpty
            case "qodercli_cn": aggregateOnly = usage.qodercliCN.ranges.year.models.isEmpty
            default: aggregateOnly = false
            }
            let group = aggregateOnly ? [] : snapshot[key] ?? []
            let verified = count(group) <= total ? group : []
            // Local annual logs and the retained snapshot overlap. Take one
            // consistent source for this tool, never the sum of the two.
            let localTotal = detail?.tool_tokens?[key] ?? (key == "qoder" ? detail?.tool_tokens?["qoder_ide"] : nil)
            if let logged = history[key], localTotal == total, logged.allSatisfy({ $0.tokens != nil }),
               count(logged) <= total, count(logged) >= count(verified) { return logged }
            return verified
        }
    }
}
