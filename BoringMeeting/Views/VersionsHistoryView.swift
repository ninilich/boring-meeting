import SwiftUI

struct VersionsHistoryView: View {
    let releases: [WhatsNewService.ReleaseNote]

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorContrast
    private var theme: Theme { Theme(scheme: colorScheme, increaseContrast: colorContrast == .increased) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Versions history")
                    .font(.title2)
                    .fontWeight(.semibold)
                    .padding(.bottom, 16)

                if releases.isEmpty {
                    Text("No release notes available yet.")
                        .foregroundStyle(theme.color(.caption))
                } else {
                    ForEach(Array(releases.enumerated()), id: \.element.id) { index, release in
                        if index > 0 {
                            Rectangle()
                                .fill(theme.color(BMRole.separator))
                                .frame(height: 1)
                                .padding(.vertical, 16)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Version \(release.version)")
                                .font(.headline)

                            Text(release.title)
                                .font(.subheadline)

                            if !release.highlights.isEmpty {
                                VStack(alignment: .leading, spacing: 6) {
                                    ForEach(release.highlights, id: \.self) { item in
                                        HStack(alignment: .top, spacing: 8) {
                                            Text("•")
                                            Text(item)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                    }
                                }
                                .font(.caption)
                                .foregroundStyle(theme.color(.caption))
                            }

                            if let details = release.details, !details.isEmpty {
                                Text(details)
                                    .font(.caption)
                                    .foregroundStyle(theme.color(.caption))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minWidth: 560, minHeight: 420)
    }
}
