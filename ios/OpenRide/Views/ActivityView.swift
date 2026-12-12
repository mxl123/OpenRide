import SwiftUI

struct ActivityView: View {
    @Environment(AppStore.self) private var store
    @State private var showClearConfirm = false
    @State private var search = ""

    private var days: [Date: [RideEvent]] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = query.isEmpty ? store.events : store.events.filter {
            $0.title.localizedStandardContains(query) || $0.detail.localizedStandardContains(query)
        }
        let calendar = Calendar.current
        return Dictionary(grouping: filtered) { calendar.startOfDay(for: $0.timestamp) }
    }

    private func dayTitle(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "今天" }
        if Calendar.current.isDateInYesterday(date) { return "昨天" }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.events.isEmpty {
                    ContentUnavailableView("暂无活动记录", systemImage: "clock.arrow.circlepath",
                                           description: Text("控车和蓝牙感应记录会保存在这台设备上。"))
                } else {
                    let groups = days
                    List {
                        ForEach(groups.keys.sorted(by: >), id: \.self) { day in
                            Section(dayTitle(day)) {
                                ForEach(groups[day] ?? []) { event in
                                    ActivityRow(event: event)
                                }
                            }
                        }
                    }
                    .overlay {
                        if groups.isEmpty { ContentUnavailableView.search(text: search) }
                    }
                    .searchable(text: $search, prompt: "搜索操作或车辆")
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("活动")
            .toolbar {
                if !store.events.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("清除全部活动", systemImage: "trash", role: .destructive) { showClearConfirm = true }
                    }
                }
            }
            .confirmationDialog("清除全部活动记录？", isPresented: $showClearConfirm, titleVisibility: .visible) {
                Button("清除全部记录", role: .destructive) { store.clearHistory() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("所有活动记录都会从本机删除，车辆钥匙和设置不会受到影响。")
            }
        }
    }
}

private struct ActivityRow: View {
    let event: RideEvent

    private var color: Color {
        if event.title.hasSuffix("失败") { return .red }
        if event.title.hasSuffix("成功") { return .rideGreen }
        return .rideBlue
    }

    var body: some View {
        let title = Text(event.title).font(.headline)
        let time = Text(event.timestamp, style: .time)
            .font(.footnote.monospacedDigit()).foregroundStyle(Color.rideDetail)
        HStack(alignment: .top, spacing: 12) {
            RideIcon(symbol: event.symbolName, color: color)
            VStack(alignment: .leading, spacing: 5) {
                ViewThatFits(in: .horizontal) {
                    HStack { title.fixedSize(); Spacer(); time.fixedSize() }
                    VStack(alignment: .leading) { title; time }
                }
                Text(event.detail).font(.subheadline).foregroundStyle(Color.rideDetail)
            }
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }
}
