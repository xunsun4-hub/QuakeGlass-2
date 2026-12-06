import SwiftUI

/// 地点查找：先在内置地名库里找（离线，省、市、县、乡镇街道），
/// 同时联网查找更细的地点（社区、村、道路、具体场所）。
struct PlaceSearchView: View {
    let title: String
    /// 选定地点后的回调。
    let onPick: (PickedPlace) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @State private var localResults: [Place] = []
    @State private var online = OnlinePlaceSearch()
    @State private var isResolving = false
    @State private var failureText: String?
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            resultList
            Divider()
            footer
        }
        .frame(width: 540, height: 580)
        .task(id: query) {
            await runSearch()
        }
        .onAppear {
            fieldFocused = true
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title)
                    .font(.title3.weight(.semibold))
                Spacer()
                Button("取消") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }
            TextField("输入地名，例如：杂多县、中关村街道、花莲、湾仔区、首尔", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($fieldFocused)
            Text("多个关键字用空格分开，例如“玉树 杂多”。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(16)
    }

    private var resultList: some View {
        List {
            if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Section {
                    Text("内置地名库收录了全国的省、市、县、乡镇和街道（含香港特别行政区、澳门特别行政区和台湾省），以及海外各国首都和重要城市，不联网也能查。社区、村、道路和具体场所需要联网查找。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } else {
                Section("内置地名库（离线）") {
                    if localResults.isEmpty {
                        Text("地名库里没有匹配的地名")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(localResults) { place in
                        Button {
                            pick(place)
                        } label: {
                            PlaceRow(
                                title: place.path,
                                detail: place.hasOwnCoordinate ? place.kindLabel : "\(place.kindLabel) · 选定时联网定位",
                                systemImage: place.kind == .overseas ? "globe.asia.australia" : "mappin.and.ellipse"
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }

                Section("联网查找（可到社区、村、道路和具体场所）") {
                    if online.isSearching && online.suggestions.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在查找…").foregroundStyle(.secondary)
                        }
                    }
                    if let status = online.statusText {
                        Text(status)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(online.suggestions) { suggestion in
                        Button {
                            pick(suggestion)
                        } label: {
                            PlaceRow(title: suggestion.title, detail: suggestion.subtitle, systemImage: "magnifyingglass")
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .listStyle(.inset)
        .disabled(isResolving)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if isResolving {
                ProgressView().controlSize(.small)
                Text("正在确定位置…")
                    .foregroundStyle(.secondary)
            } else if let failureText {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(failureText)
                    .foregroundStyle(.secondary)
            } else {
                Text("联网查找使用 Apple 地图的地点数据。")
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .font(.caption)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func runSearch() async {
        let text = query
        failureText = nil
        online.update(query: text)
        // 稍等一下再查内置地名库，避免每敲一个字都全量查找。
        try? await Task.sleep(for: .milliseconds(180))
        if Task.isCancelled { return }
        let results = await PlaceDirectory.shared.search(text)
        if Task.isCancelled { return }
        localResults = results
    }

    private func pick(_ place: Place) {
        isResolving = true
        failureText = nil
        Task {
            let picked = await OnlinePlaceSearch.resolve(place)
            isResolving = false
            if let picked {
                onPick(picked)
                dismiss()
            } else {
                failureText = "没能确定“\(place.name)”的位置，请联网后重试"
            }
        }
    }

    private func pick(_ suggestion: OnlinePlaceSearch.Suggestion) {
        isResolving = true
        failureText = nil
        Task {
            let picked = await online.resolve(suggestion)
            isResolving = false
            if let picked {
                onPick(picked)
                dismiss()
            } else {
                failureText = "没能确定“\(suggestion.title)”的位置，请稍后重试"
            }
        }
    }
}

/// 搜索结果的一行。
private struct PlaceRow: View {
    let title: String
    let detail: String
    let systemImage: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .lineLimit(2)
                if !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }
}
