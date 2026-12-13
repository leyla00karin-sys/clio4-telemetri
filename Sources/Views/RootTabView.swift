import SwiftUI

struct RootTabView: View {
    @ObservedObject var store: TelemetryStore

    var body: some View {
        VStack(spacing: 0) {
            topStatusBar

            if store.connectionState.isConnected && store.analysis.dpf.isRegenActive {
                dpfRegenBanner
            }

            TabView(selection: $store.selectedTab) {
                CockpitView(store: store, onOpenConnection: { store.isConnectionSheetPresented = true })
                    .tabItem {
                        Label(AppTab.cockpit.title, systemImage: AppTab.cockpit.icon)
                    }
                    .tag(AppTab.cockpit)

                AnalysisView(store: store)
                    .tabItem {
                        Label(AppTab.analysis.title, systemImage: AppTab.analysis.icon)
                    }
                    .tag(AppTab.analysis)

                VehicleView(store: store)
                    .tabItem {
                        Label(AppTab.vehicle.title, systemImage: AppTab.vehicle.icon)
                    }
                    .tag(AppTab.vehicle)

                ChartsAndTripsView(store: store)
                    .tabItem {
                        Label(AppTab.charts.title, systemImage: AppTab.charts.icon)
                    }
                    .tag(AppTab.charts)

                SensorsCatalogView(store: store)
                    .tabItem {
                        Label(AppTab.sensors.title, systemImage: AppTab.sensors.icon)
                    }
                    .tag(AppTab.sensors)
            }
            .accentColor(RSTheme.rsYellow)
        }
        .background(RSTheme.bgPrimary.ignoresSafeArea())
        .sheet(isPresented: $store.isConnectionSheetPresented, onDismiss: {
            store.presentPendingTripSummaryIfNeeded()
        }) {
            ConnectionSheetView(store: store)
        }
        .sheet(item: $store.completedTripForSummary) { trip in
            TripSummarySheet(trip: trip, store: store)
        }
    }

    private var topStatusBar: some View {
        HStack(spacing: 10) {
            Button {
                store.isConnectionSheetPresented = true
            } label: {
                HStack(spacing: 7) {
                    Circle()
                        .fill(statusDotColor)
                        .frame(width: 9, height: 9)
                    Text(store.connectionState.badgeText)
                        .font(.caption.weight(.bold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    if store.connectionState.isConnected && store.pollCycleMs > 0 {
                        Text("\(store.pollCycleMs)ms")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundColor(RSTheme.textMuted)
                    }
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.bold))
                        .foregroundColor(RSTheme.textSecondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Capsule().fill(RSTheme.bgCard))
                .overlay(Capsule().strokeBorder(RSTheme.borderSubtle, lineWidth: 1))
            }

            Spacer()

            if store.connectionState.isConnected {
                let isBandActive = store.miBandBridge.isLiveStreamEnabled
                Button {
                    store.toggleMiBandLiveStream()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "applewatch.radiowaves.left.and.right")
                            .font(.caption.weight(.bold))
                        Text("Band")
                            .font(.caption.weight(.bold))
                    }
                    .foregroundColor(isBandActive ? RSTheme.okGreen : RSTheme.textSecondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(RSTheme.bgCard))
                    .overlay(
                        Capsule().strokeBorder(
                            isBandActive ? RSTheme.okGreen.opacity(0.6) : RSTheme.borderSubtle,
                            lineWidth: 1
                        )
                    )
                }

                Button {
                    store.toggleRecording()
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(store.tripRecorder.isRecording ? RSTheme.dangerRed : RSTheme.textMuted)
                            .frame(width: 8, height: 8)
                        Text(store.tripRecorder.isRecording ? formattedElapsed : "Kaydet")
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundColor(store.tripRecorder.isRecording ? RSTheme.dangerRed : .white)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(RSTheme.bgCard))
                    .overlay(
                        Capsule().strokeBorder(
                            store.tripRecorder.isRecording ? RSTheme.dangerRed.opacity(0.6) : RSTheme.borderSubtle,
                            lineWidth: 1
                        )
                    )
                }
            }

            Button {
                store.isConnectionSheetPresented = true
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(RSTheme.rsYellow)
                    .padding(8)
                    .background(Circle().fill(RSTheme.bgCard))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(RSTheme.bgPrimary)
    }

    private var dpfRegenBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "flame.fill")
                .foregroundColor(RSTheme.warnOrange)
            VStack(alignment: .leading, spacing: 1) {
                Text("CANLI DPF REJENERASYONU AKTİF")
                    .font(.caption.weight(.heavy))
                    .foregroundColor(RSTheme.warnOrange)
                Text(String(
                    format: "Egzoz: %.0f °C · Kalan Kurum: %.1f g · Stop Etmeyin",
                    store.analysis.dpf.exhaustTempC ?? 0,
                    store.analysis.dpf.sootGrams ?? 0
                ))
                .font(.caption2.monospacedDigit())
                .foregroundColor(.white)
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(RSTheme.warnOrange.opacity(0.18))
        .overlay(
            Rectangle()
                .frame(height: 1)
                .foregroundColor(RSTheme.warnOrange.opacity(0.45)),
            alignment: .bottom
        )
    }

    private var statusDotColor: Color {
        switch store.connectionState {
        case .disconnected: return RSTheme.textMuted
        case .connecting: return RSTheme.rsYellow
        case .connectedBLE: return RSTheme.okGreen
        case .connectedDemo: return RSTheme.accentBlue
        case .error: return RSTheme.dangerRed
        }
    }

    private var formattedElapsed: String {
        let total = Int(store.tripRecorder.elapsedSeconds)
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
