import SwiftUI
import UIKit

/// 11 Clio IV Ph2 kontrol ünitesi için salt-okunur UDS 22F1xx Kimlik, Yazılım ve EDC17C84 Enjektör IMA ekranı
struct ECUIdentityView: View {
    @ObservedObject var store: TelemetryStore
    @State private var expandedECUs: Set<ECUModule> = [.ecm]
    @State private var showRawHex: Bool = false
    @State private var copiedBadgeText: String?

    private var respondedCount: Int {
        store.ecuIdentityRecords.filter { $0.status != .noResponse }.count
    }

    private var uniqueVINs: [String] {
        let vins = store.ecuIdentityRecords.compactMap { $0.vin }.filter { !$0.isEmpty }
        var seen = Set<String>()
        return vins.filter { seen.insert($0).inserted }
    }

    private var ecmRecord: ECUIdentityRecord? {
        store.ecuIdentityRecords.first(where: { $0.ecu == .ecm })
    }

    var body: some View {
        VStack(spacing: 12) {
            scanHeaderCard

            if !store.ecuIdentityRecords.isEmpty {
                vinAndSummaryCard

                if let ecm = ecmRecord, !ecm.injectorIMACodes.isEmpty {
                    injectorIMACard(codes: ecm.injectorIMACodes)
                }

                ecuListControlsRow

                ForEach(store.ecuIdentityRecords) { record in
                    ecuIdentityCard(record)
                }
            } else if !store.isScanningECUIdentities {
                emptyStateCard
            }
        }
    }

    // MARK: - Scan Header Card

    private var scanHeaderCard: some View {
        let isBusy = store.isScanningECUIdentities || store.isScanningDTCs || store.isScanningExpertise
        let canScan = store.connectionState.isConnected && !isBusy

        return RSCard {
            SectionHeaderRow(
                title: "ECU KİMLİK & YAZILIM BİLGİLERİ",
                icon: "cpu.fill",
                trailingText: store.ecuIdentityRecords.isEmpty ? nil : "\(respondedCount)/\(ECUModule.allCases.count) Beyin"
            )

            Text("Salt-okunur UDS 22F1xx + Renault DiagOnCAN 2180/2181 kimlik taraması (Parça No, VIN, HW/SW, Kalibrasyon, Üretici) ve EDC17C84 Enjektör IMA kodları. Yazma veya kodlama komutu gönderilmez.")
                .font(.caption2)
                .foregroundColor(RSTheme.textSecondary)

            Button {
                store.scanECUIdentities()
            } label: {
                HStack(spacing: 8) {
                    if store.isScanningECUIdentities {
                        ProgressView().tint(.black)
                    } else {
                        Image(systemName: "cpu")
                    }
                    Text(
                        store.isScanningECUIdentities
                            ? store.ecuIdentityProgressText
                            : "\(ECUModule.allCases.count) Beyin Kimliğini Tara (Salt Okunur)"
                    )
                    .font(.subheadline.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(canScan ? RSTheme.rsYellow : RSTheme.bgElevated)
                .foregroundColor(canScan ? .black : RSTheme.textMuted)
                .cornerRadius(12)
            }
            .disabled(!canScan)

            if let dt = store.lastECUIdentityScanDate {
                HStack {
                    Image(systemName: "clock")
                        .font(.caption2)
                        .foregroundColor(RSTheme.textMuted)
                    Text("Son tarama:")
                        .font(.caption2)
                        .foregroundColor(RSTheme.textMuted)
                    Text(dt, style: .time)
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(RSTheme.textSecondary)
                    Spacer()
                    if let copied = copiedBadgeText {
                        StatusPill(text: copied, color: RSTheme.okGreen)
                    }
                }
            }
        }
    }

    // MARK: - VIN Consistency & Overview Card

    private var vinAndSummaryCard: some View {
        let primaryVIN = uniqueVINs.first
        let vinConsistent = uniqueVINs.count == 1
        let vinCount = store.ecuIdentityRecords.filter { $0.vin != nil }.count

        return RSCard {
            SectionHeaderRow(
                title: "ARAÇ ŞASİ (VIN) TUTARLILIĞI",
                icon: "checkmark.seal.fill",
                accent: uniqueVINs.isEmpty ? RSTheme.textMuted : (vinConsistent ? RSTheme.okGreen : RSTheme.dangerRed)
            )

            if let vin = primaryVIN {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("OKUNAN ŞASİ NO (22F190 / 2181)")
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(RSTheme.textMuted)
                        Text(vin)
                            .font(.system(size: 16, weight: .heavy, design: .monospaced))
                            .foregroundColor(RSTheme.rsYellow)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    Spacer()
                    Button {
                        copyToClipboard(vin, label: "VIN kopyalandı")
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.caption.weight(.bold))
                            .foregroundColor(RSTheme.textPrimary)
                            .padding(8)
                            .background(RoundedRectangle(cornerRadius: 8).fill(RSTheme.bgElevated))
                    }
                }

                HStack(spacing: 8) {
                    StatusPill(
                        text: vinConsistent ? "VIN Tutarlı (\(vinCount) Beyin)" : "VIN Uyuşmazlığı (\(uniqueVINs.count) Farklı)",
                        color: vinConsistent ? RSTheme.okGreen : RSTheme.dangerRed
                    )
                    Spacer()
                    if let sw = ecmRecord?.softwareVersion {
                        StatusPill(text: "ECM: \(sw)", color: RSTheme.accentBlue)
                    }
                }
            } else {
                Text("Hiçbir beyinden 22F190 VIN yanıtı alınamadı.")
                    .font(.caption)
                    .foregroundColor(RSTheme.textMuted)
            }
        }
    }

    // MARK: - EDC17C84 Injector IMA Card

    private func injectorIMACard(codes: [InjectorIMACode]) -> some View {
        RSCard {
            SectionHeaderRow(
                title: "EDC17C84 ENJEKTÖR IMA KODLARI (7E0)",
                icon: "drop.triangle.fill",
                accent: RSTheme.rsYellow,
                trailingText: "\(codes.count)/4 Silindir"
            )

            Text("Bosch EDC17C84 fabrika kalibrasyon kodları (PyREN ID009–ID012). Enjektör değişiminde beyindeki kod ile gövde kodu eşleşmelidir.")
                .font(.caption2)
                .foregroundColor(RSTheme.textSecondary)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(codes) { item in
                    Button {
                        copyToClipboard(item.code, label: "Sil.\(item.cylinder) IMA kopyalandı")
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("SİLİNDİR \(item.cylinder)")
                                    .font(.caption2.weight(.bold))
                                    .foregroundColor(RSTheme.textSecondary)
                                Spacer()
                                Text(item.did)
                                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                    .foregroundColor(RSTheme.textMuted)
                            }
                            Text(item.code)
                                .font(.system(size: 18, weight: .heavy, design: .monospaced))
                                .foregroundColor(RSTheme.rsYellow)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            if showRawHex {
                                Text(item.rawHex)
                                    .font(.system(size: 9, design: .monospaced))
                                    .foregroundColor(RSTheme.textMuted)
                                    .lineLimit(1)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(RSTheme.bgElevated))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Expand / Hex Controls

    private var ecuListControlsRow: some View {
        HStack(spacing: 8) {
            Button {
                if expandedECUs.count == store.ecuIdentityRecords.count {
                    expandedECUs.removeAll()
                } else {
                    expandedECUs = Set(store.ecuIdentityRecords.map(\.ecu))
                }
            } label: {
                Label(
                    expandedECUs.count == store.ecuIdentityRecords.count ? "Tümünü Daralt" : "Tümünü Genişlet",
                    systemImage: expandedECUs.count == store.ecuIdentityRecords.count ? "rectangle.compress.vertical" : "rectangle.expand.vertical"
                )
                .font(.caption2.weight(.semibold))
                .foregroundColor(RSTheme.textSecondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Capsule().fill(RSTheme.bgCard))
                .overlay(Capsule().strokeBorder(RSTheme.borderSubtle, lineWidth: 1))
            }

            Spacer()

            Button {
                showRawHex.toggle()
            } label: {
                Label(showRawHex ? "Ham HEX: Açık" : "Ham HEX", systemImage: "number.square")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(showRawHex ? RSTheme.rsYellow : RSTheme.textSecondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(RSTheme.bgCard))
                    .overlay(
                        Capsule().strokeBorder(
                            showRawHex ? RSTheme.rsYellow.opacity(0.45) : RSTheme.borderSubtle,
                            lineWidth: 1
                        )
                    )
            }
        }
    }

    // MARK: - Per-ECU Identity Card

    private func ecuIdentityCard(_ record: ECUIdentityRecord) -> some View {
        let isExpanded = expandedECUs.contains(record.ecu)
        let statusColor: Color = {
            switch record.status {
            case .responded: return RSTheme.okGreen
            case .partial: return RSTheme.warnOrange
            case .noResponse: return RSTheme.textMuted
            }
        }()

        return RSCard {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    if isExpanded {
                        expandedECUs.remove(record.ecu)
                    } else {
                        expandedECUs.insert(record.ecu)
                    }
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: record.ecu.symbolName)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(record.ecu.accentColor)
                        .frame(width: 24)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(record.ecu.displayNameTR)
                                .font(.caption.weight(.bold))
                                .foregroundColor(.white)
                                .lineLimit(1)
                            Text("\(record.ecu.txHeader)/\(record.ecu.rxHeader)")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundColor(RSTheme.textMuted)
                        }

                        if !isExpanded, let preview = compactPreview(for: record) {
                            Text(preview)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(RSTheme.textSecondary)
                                .lineLimit(1)
                        } else {
                            Text(record.noteTR)
                                .font(.caption2)
                                .foregroundColor(RSTheme.textMuted)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 6)

                    StatusPill(text: record.status.labelTR, color: statusColor)

                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption2.weight(.bold))
                        .foregroundColor(RSTheme.textMuted)
                }
            }
            .buttonStyle(.plain)

            if isExpanded {
                if record.fields.isEmpty {
                    Text(record.noteTR)
                        .font(.caption2)
                        .foregroundColor(RSTheme.textMuted)
                        .padding(.top, 2)
                } else {
                    VStack(spacing: 6) {
                        ForEach(record.fields) { field in
                            HStack(alignment: .top, spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(field.did.labelTR)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundColor(RSTheme.textSecondary)
                                    Text(field.sourceCommand)
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundColor(RSTheme.textMuted)
                                }

                                Spacer(minLength: 8)

                                VStack(alignment: .trailing, spacing: 2) {
                                    Text(field.value)
                                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                                        .foregroundColor(field.did == .partNumber || field.did == .vin ? RSTheme.rsYellow : .white)
                                        .multilineTextAlignment(.trailing)
                                        .textSelection(.enabled)
                                    if showRawHex {
                                        Text(field.rawHex)
                                            .font(.system(size: 9, design: .monospaced))
                                            .foregroundColor(RSTheme.textMuted)
                                            .multilineTextAlignment(.trailing)
                                    }
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(RSTheme.bgElevated))
                        }
                    }
                    .padding(.top, 4)
                }
            }
        }
    }

    // MARK: - Empty State

    private var emptyStateCard: some View {
        RSCard {
            VStack(alignment: .leading, spacing: 8) {
                Label("Henüz kimlik taraması yapılmadı", systemImage: "info.circle")
                    .font(.caption.weight(.bold))
                    .foregroundColor(RSTheme.accentBlue)
                Text("OBD-II adaptörü veya Demo Modu bağlıyken yukarıdaki butona basarak tüm 11 Clio IV Ph2 beyninin OEM parça numarası, yazılım sürümü, VIN eşleşmesi ve EDC17C84 enjektör IMA kodlarını salt-okunur olarak okuyabilirsiniz.")
                    .font(.caption2)
                    .foregroundColor(RSTheme.textSecondary)
            }
        }
    }

    // MARK: - Helpers

    private func compactPreview(for record: ECUIdentityRecord) -> String? {
        let parts = [record.partNumber, record.softwareVersion, record.supplier].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func copyToClipboard(_ value: String, label: String) {
        UIPasteboard.general.string = value
        copiedBadgeText = label
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            if copiedBadgeText == label {
                copiedBadgeText = nil
            }
        }
    }
}
