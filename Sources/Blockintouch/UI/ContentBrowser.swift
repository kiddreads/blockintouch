// Browsing a content source: one search box, the source switch, sort and category, and the results.
// Used for an installation's mods and packs and, without one, for modpacks.

import SwiftUI

struct ContentBrowser: View {
    let kind: ContentKind
    let sources: [ContentSource]
    let sorts: (ContentSource) -> [ContentSort]
    let categories: (ContentSource, ContentKind) async -> [ContentCategory]
    let search: (ContentSource, ContentKind, String, ContentSort, String?, Int) async throws -> (hits: [ContentHit], total: Int)
    let state: (ContentHit) -> HitState
    let install: (ContentHit) -> Void

    @Environment(\.look) private var look
    @State private var chosenSource: ContentSource = .modrinth
    @State private var chosenSort: ContentSort = .relevance
    @State private var category: ContentCategory?
    @State private var available: [ContentCategory] = []
    @State private var query = ""
    @State private var searched = ""
    @State private var hits: [ContentHit] = []
    @State private var total = 0
    @State private var loading = false
    @State private var searchError: String?
    @State private var hasKey = CurseForgeKey.read() != nil

    private var source: ContentSource { sources.contains(chosenSource) ? chosenSource : sources.first ?? .modrinth }
    private var sort: ContentSort { sorts(source).contains(chosenSort) ? chosenSort : .relevance }
    private var needsKey: Bool { source == .curseforge && !hasKey }

    private var searchKey: String {
        [kind.rawValue, source.rawValue, sort.rawValue, category?.id ?? "", searched, String(hasKey)].joined(separator: "|")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: look.s(14)) {
            if sources.count > 1 {
                HStack(spacing: look.s(8)) {
                    ForEach(sources, id: \.self) { item in
                        ChunkyChoice(title: item.title, selected: source == item) {
                            guard source != item else { return }
                            chosenSource = item
                            category = nil
                        }
                    }
                }
            }
            if needsKey {
                CurseForgeKeyPanel { hasKey = true }
            } else {
                ChunkyField(placeholder: "Search " + kind.title.lowercased(), text: $query) {
                    searched = query.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                filters
                results
                if source == .curseforge {
                    Button("Remove my CurseForge key") {
                        CurseForgeKey.delete()
                        hasKey = false
                    }
                    .buttonStyle(.chunky(.secondary))
                }
            }
        }
        .task(id: source.rawValue + kind.rawValue + String(hasKey)) {
            available = []
            guard !needsKey else { return }
            available = await categories(source, kind)
        }
        .task(id: searchKey) { await run(more: false) }
    }

    private var filters: some View {
        LauncherFlow(spacing: look.s(8)) {
            Menu {
                ForEach(sorts(source)) { item in
                    Button { chosenSort = item } label: { menuLabel(item.title, chosen: sort == item) }
                }
            } label: {
                Label("Sort: " + sort.title, systemImage: "arrow.up.arrow.down")
            }
            .menuStyle(.button)
            .buttonStyle(.chunky(.secondary))
            if !available.isEmpty {
                Menu {
                    Button { category = nil } label: { menuLabel("All categories", chosen: category == nil) }
                    ForEach(available) { item in
                        Button { category = item } label: { menuLabel(item.name, chosen: category == item) }
                    }
                } label: {
                    Label(category?.name ?? "All categories", systemImage: "line.3.horizontal.decrease")
                }
                .menuStyle(.button)
                .buttonStyle(.chunky(.secondary))
            }
        }
    }

    @ViewBuilder private func menuLabel(_ title: String, chosen: Bool) -> some View {
        if chosen { Label(title, systemImage: "checkmark") } else { Text(title) }
    }

    @ViewBuilder private var results: some View {
        if let searchError, hits.isEmpty {
            LauncherGuidanceCard(title: "Couldn’t search", message: searchError, symbol: "wifi.exclamationmark",
                                 buttonTitle: "Try again") { Task { await run(more: false) } }
        } else if hits.isEmpty && loading {
            ProgressView().controlSize(.large).frame(maxWidth: .infinity, minHeight: look.s(120))
        } else if hits.isEmpty {
            LauncherPanel(title: "") {
                LauncherEmpty(title: "Nothing found", message: "Try other words or another category.", symbol: "magnifyingglass")
            }
        } else {
            LazyVGrid(columns: look.columns(360), spacing: look.s(14)) {
                ForEach(hits) { hit in card(hit) }
            }
            if let searchError { LauncherNote(searchError) }
            if hits.count < total {
                Button(loading ? "Loading…" : "Show more") { Task { await run(more: true) } }
                    .buttonStyle(.chunky(.secondary, fill: true))
                    .disabled(loading)
            }
        }
    }

    private func run(more: Bool) async {
        guard !needsKey else { return }
        if !more {
            hits = []
            total = 0
        }
        loading = true
        searchError = nil
        // "Show more" outlives a change of words or source: its answer is then for another list.
        let asked = searchKey
        do {
            let page = try await search(source, kind, searched, sort, category?.id, hits.count)
            guard !Task.isCancelled, asked == searchKey else { return }
            hits += page.hits.filter { new in !hits.contains { $0.id == new.id } }
            // a page with nothing new ends the list
            total = page.hits.isEmpty ? hits.count : page.total
        } catch {
            guard !Task.isCancelled, asked == searchKey, !(error is CancellationError) else { return }
            searchError = error.localizedDescription
        }
        loading = false
    }

    private func card(_ hit: ContentHit) -> some View {
        let state = state(hit)
        var by = [hit.author]
        if hit.downloads > 0 { by.append(hit.downloads.formatted(.number.notation(.compactName)) + " downloads") }
        return LauncherPanel(title: "") {
            HStack(spacing: look.s(14)) {
                ContentIcon(url: hit.iconURL, symbol: kind.symbol)
                VStack(alignment: .leading, spacing: 4) {
                    Text(hit.title).font(look.font(20, .heavy)).lineLimit(2)
                    Text(by.filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(look.font(15)).foregroundStyle(look.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            Text(hit.summary).font(look.font(15)).foregroundStyle(look.muted).lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { install(hit) } label: {
                Label(state == .installed ? "Installed" : state == .busy ? "Installing…" : "Install",
                      systemImage: state == .installed ? "checkmark.circle.fill" : "arrow.down.circle.fill")
            }
            .buttonStyle(.chunky(state == .installed ? .secondary : .primary, fill: true))
            .disabled(state != .available)
        }
    }
}

struct ContentIcon: View {
    var url: URL? = nil
    let symbol: String
    @Environment(\.look) private var look

    var body: some View {
        Group {
            if let url {
                AsyncImage(url: url) { image in
                    image.resizable().interpolation(.medium).scaledToFit()
                } placeholder: {
                    fallback
                }
            } else {
                fallback
            }
        }
        .frame(width: look.s(64), height: look.s(64))
        .background(look.surface, in: RoundedRectangle(cornerRadius: look.radius(16)))
        .clipShape(RoundedRectangle(cornerRadius: look.radius(16)))
        .accessibilityHidden(true)
    }

    private var fallback: some View {
        Image(systemName: symbol).font(look.font(28, .bold)).foregroundStyle(look.mint)
    }
}

/// CurseForge answers only with a personal key: the player makes one and enters it here.
private struct CurseForgeKeyPanel: View {
    let saved: () -> Void
    @Environment(\.look) private var look
    @Environment(\.openURL) private var openURL
    @State private var key = ""
    @State private var problem: String?

    var body: some View {
        LauncherPanel(title: "YOUR CURSEFORGE KEY") {
            LauncherNote("CurseForge lets apps in only with your own API key. Make one on console.curseforge.com (sign in, then API Keys) and paste it here. It stays in this device’s Keychain.")
            SecureField("CurseForge API key", text: $key)
                .textFieldStyle(.plain)
                .font(look.font(20, .semibold))
                .textContentType(.password)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.done)
                .onSubmit(save)
                .padding(.horizontal, look.s(16))
                .frame(minHeight: look.s(60))
                .background(look.surface, in: RoundedRectangle(cornerRadius: look.radius(16)))
                .accessibilityLabel("CurseForge API key")
            if let problem { LauncherNote(problem) }
            LauncherFlow(spacing: look.s(8)) {
                Button("Save key", action: save).buttonStyle(.chunky(.primary)).disabled(key.isEmpty)
                Button("Get a key") { openURL(CurseForgeKey.console) }.buttonStyle(.chunky(.secondary))
            }
        }
    }

    private func save() {
        do {
            try CurseForgeKey.save(key)
            key = ""
            saved()
        } catch {
            problem = error.localizedDescription
        }
    }
}
