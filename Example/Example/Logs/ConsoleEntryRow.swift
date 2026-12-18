//
//  ConsoleEntryRow.swift
//  Example
//
//  Created by Alan Charles on 5/14/26.
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import SwiftUI
import UIKit

/// Single row in the Logs tab's console timeline. Renders kind icon,
/// timestamp, kind label, and summary, with tap-to-expand revealing
/// the full summary (when it's truncated) and the optional detail block.
struct ConsoleEntryRow: View {
    let entry: ConsoleEntry
    @Binding var isExpanded: Bool
    @State private var isSummaryTruncated = false
    @State private var collapsedHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    private static let collapsedLineLimit = 2

    var body: some View {
        let canExpand = entry.detail != nil || isSummaryTruncated

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: entry.kind.iconName)
                    .foregroundColor(entry.kind.tintColor)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(timeString)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundColor(.secondary)
                        Text(entry.kind.label)
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(entry.kind.tintColor)
                    }
                    Text(entry.summary)
                        .font(.callout)
                        .lineLimit(isExpanded ? nil : Self.collapsedLineLimit)
                        .background(truncationDetector)
                }
                Spacer(minLength: 0)
                if canExpand {
                    Image(systemName: "chevron.right")
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .foregroundColor(.secondary)
                        .font(.caption)
                }
            }

            if isExpanded, let detail = entry.detail {
                Text(detail)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundColor(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(Color(.systemGray6))
                    .cornerRadius(6)
            }
        }
        .contentShape(Rectangle())
        .contextMenu {
            if let relayJSON = entry.relayJSON {
                Button {
                    UIPasteboard.general.string = relayJSON
                } label: {
                    Label("Copy backend relay JSON", systemImage: "doc.on.doc")
                }
            }
        }
        .onTapGesture {
            guard canExpand else { return }
            withAnimation {
                isExpanded.toggle()
            }
        }
    }

    // MARK: - Truncation

    /// Lays out hidden copies of the summary, one at the collapsed line limit and
    /// one at full height, in the summary's width. The row can expand when they differ.
    private var truncationDetector: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                measuredSummary(lineLimit: Self.collapsedLineLimit, width: proxy.size.width)
                    .background(heightReader(SummaryCollapsedHeightKey.self))
                measuredSummary(lineLimit: nil, width: proxy.size.width)
                    .background(heightReader(SummaryFullHeightKey.self))
            }
            .hidden()
        }
        .onPreferenceChange(SummaryCollapsedHeightKey.self) { collapsed in
            collapsedHeight = collapsed
            isSummaryTruncated = fullHeight > collapsedHeight + 1
        }
        .onPreferenceChange(SummaryFullHeightKey.self) { full in
            fullHeight = full
            isSummaryTruncated = fullHeight > collapsedHeight + 1
        }
    }

    private func measuredSummary(lineLimit: Int?, width: CGFloat) -> some View {
        Text(entry.summary)
            .font(.callout)
            .lineLimit(lineLimit)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: width, alignment: .leading)
    }

    private func heightReader<Key: PreferenceKey>(_ key: Key.Type) -> some View
    where Key.Value == CGFloat {
        GeometryReader { proxy in
            Color.clear.preference(key: key, value: proxy.size.height)
        }
    }

    // MARK: - Formatting

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private var timeString: String {
        Self.timeFormatter.string(from: entry.timestamp)
    }
}

private struct SummaryCollapsedHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct SummaryFullHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
