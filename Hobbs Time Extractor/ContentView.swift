//
//  ContentView.swift
//  Time Extractor
//
//  Created by Jonathan Anderson on 5/13/25.
//

import SwiftUI
import UniformTypeIdentifiers
import Foundation

// MARK: - Font Scale Environment Key

struct FontScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1.0
}

extension EnvironmentValues {
    var fontScale: CGFloat {
        get { self[FontScaleKey.self] }
        set { self[FontScaleKey.self] = newValue }
    }
}

// MARK: - FlightRecord

/// FlightTime paired with its nearest departure/arrival airports and distances.
struct FlightRecord: Identifiable, Sendable {
    let flight: FlightTime
    let departure: AirportRecord?
    let arrival: AirportRecord?
    let departureDistanceKm: Double?
    let arrivalDistanceKm: Double?
    var id: String { flight.fileName }
}

// MARK: - ContentView

struct ContentView: View {
    @Environment(\.fontScale) private var fontScale
    @State private var showImporter = false
    @State private var records: [FlightRecord] = []
    @State private var airports: [AirportRecord] = []
    @State private var errorMessage: String?
    @State private var sortAscending = true

    private var sorted: [FlightRecord] {
        records.sorted {
            sortAscending
                ? $0.flight.onDutyEpoch < $1.flight.onDutyEpoch
                : $0.flight.onDutyEpoch > $1.flight.onDutyEpoch
        }
    }

    private var totalHours: Double {
        records.compactMap { Double($0.flight.dt) }.reduce(0, +)
    }

    var body: some View {
        NavigationStack {
            Group {
                if records.isEmpty {
                    emptyState
                } else {
                    flightList
                }
            }
            .navigationTitle("Hobbs Time")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { showImporter.toggle() } label: {
                        Label("Import CSVs", systemImage: "plus.circle.fill")
                            .labelStyle(.iconOnly)
                            .imageScale(.large)
                    }
                }
                #if DEBUG
                ToolbarItem(placement: .automatic) {
                    Button { loadSamples() } label: {
                        Label("Samples", systemImage: "tray.and.arrow.down")
                    }
                }
                #endif
                if !records.isEmpty {
                    ToolbarItem(placement: .automatic) {
                        Button {
                            withAnimation { sortAscending.toggle() }
                        } label: {
                            Label(sortAscending ? "Show newest first" : "Show oldest first",
                                  systemImage: sortAscending ? "arrow.up" : "arrow.down")
                                .labelStyle(.iconOnly)
                        }
                    }
                    ToolbarItem(placement: .automatic) {
                        Button(role: .destructive) {
                            withAnimation { records.removeAll() }
                        } label: {
                            Label("Clear flights", systemImage: "trash")
                                .labelStyle(.iconOnly)
                        }
                    }
                }
            }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [UTType.commaSeparatedText],
                allowsMultipleSelection: true
            ) { result in
                switch result {
                case .success(let urls):
                    errorMessage = nil
                    importURLs(urls)
                case .failure(let error):
                    errorMessage = error.localizedDescription
                }
            }
            .alert("Import Error", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK") { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
            .task {
                guard airports.isEmpty else { return }

                // Load best available (cached download or bundle)
                let loaded = AirportUpdater.load()
                airports = loaded
                backfillAirports(loaded)

                // Check for a newer binary in the background
                let updated = await AirportUpdater.checkForUpdate()
                if updated {
                    let fresh = AirportUpdater.load()
                    airports = fresh
                    backfillAirports(fresh)
                }
            }
        }
    }

    // MARK: - Helpers

    private func backfillAirports(_ snap: [AirportRecord]) {
        guard !snap.isEmpty, !records.isEmpty else { return }
        records = records.map {
            let dep = nearestAirport(latitudeDegrees:  $0.flight.firstCoordinate?.latitude  ?? 0,
                                     longitudeDegrees: $0.flight.firstCoordinate?.longitude ?? 0,
                                     airports: snap)
            let arr = nearestAirport(latitudeDegrees:  $0.flight.lastCoordinate?.latitude   ?? 0,
                                     longitudeDegrees: $0.flight.lastCoordinate?.longitude  ?? 0,
                                     airports: snap)
            return FlightRecord(flight: $0.flight,
                                departure: dep?.airport, arrival: arr?.airport,
                                departureDistanceKm: dep?.distanceKilometers,
                                arrivalDistanceKm:   arr?.distanceKilometers)
        }
    }

    // Parses URLs off the main thread, then appends results on main.
    private func importURLs(_ urls: [URL]) {
        let existing  = Set(records.map { $0.flight.fileName })
        let newURLs   = urls.filter { !existing.contains($0.lastPathComponent) }
        guard !newURLs.isEmpty else { return }
        let snap = airports   // capture the already-loaded array; no repeated disk reads
        Task.detached(priority: .userInitiated) {
            let new = await withTaskGroup(of: FlightRecord.self) { group in
                for url in newURLs {
                    group.addTask {
                        let ft  = GarminExtractor.extract(from: url)
                        let dep = nearestAirport(latitudeDegrees:  ft.firstCoordinate?.latitude  ?? 0,
                                                 longitudeDegrees: ft.firstCoordinate?.longitude ?? 0,
                                                 airports: snap)
                        let arr = nearestAirport(latitudeDegrees:  ft.lastCoordinate?.latitude   ?? 0,
                                                 longitudeDegrees: ft.lastCoordinate?.longitude  ?? 0,
                                                 airports: snap)
                        return FlightRecord(flight: ft,
                                            departure: dep?.airport, arrival: arr?.airport,
                                            departureDistanceKm: dep?.distanceKilometers,
                                            arrivalDistanceKm:   arr?.distanceKilometers)
                    }
                }
                var out: [FlightRecord] = []
                for await r in group { out.append(r) }
                return out
            }
            await MainActor.run { withAnimation { records.append(contentsOf: new) } }
        }
    }

    #if DEBUG
    private func loadSamples() {
        let urls = Bundle.main.urls(forResourcesWithExtension: "csv", subdirectory: "SampleData")
                ?? Bundle.main.urls(forResourcesWithExtension: "csv", subdirectory: nil)
                ?? []
        importURLs(urls)
    }
    #endif

// MARK: - Subviews

    private var emptyState: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 16) {
                    Image(systemName: "airplane.circle")
                        .font(.system(size: 72))
                        .foregroundStyle(.quaternary)
                    Text("No Flights")
                        .font(.title2.weight(.semibold))
                    Text("Import Garmin G1000 or G3X CSV logs. Columns are detected automatically.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button { showImporter.toggle() } label: {
                        Label("Import CSVs", systemImage: "plus.circle.fill")
                            .font(.body.weight(.semibold))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(24)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
        }
    }

    private var flightCountLabel: some View {
        Text("\(records.count) flight\(records.count == 1 ? "" : "s")")
            .foregroundStyle(.secondary)
    }

    private var totalHoursLabel: some View {
        Text(String(format: "%.1f h total", totalHours))
            .fontWeight(.semibold)
    }

    private var flightList: some View {
        List {
            Section {
                ForEach(sorted) { record in
                    FlightRow(record: record)
                        .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                }
                .onDelete { indexSet in
                    let items = sorted
                    let ids = Set(indexSet.map { items[$0].id })
                    withAnimation { records.removeAll { ids.contains($0.id) } }
                }
            }

            Section {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        flightCountLabel
                            .fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 16)
                        totalHoursLabel
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        flightCountLabel
                        totalHoursLabel
                    }
                }
                #if os(macOS)
                .font(.system(size: 13 * fontScale))
                #else
                .font(.subheadline)
                #endif
            }
        }
        .listStyle(.inset)
    }
}

// MARK: - FlightRow

struct FlightRow: View {
    let record: FlightRecord
    @State private var showDetails = false
    @Environment(\.fontScale) private var fontScale
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption2) private var summaryColumnWidth: CGFloat = 68
    @ScaledMetric(relativeTo: .caption) private var timeLabelWidth: CGFloat = 48

    private var flight: FlightTime { record.flight }
    private var isParsed: Bool { flight.onDutyEpoch > 0 }

    private func sf(size: CGFloat, weight: Font.Weight = .regular,
                    mono: Bool = false, fallback: Font) -> Font {
        #if os(macOS)
        let f = Font.system(size: size * fontScale, weight: weight)
        return mono ? f.monospacedDigit() : f
        #else
        return fallback
        #endif
    }

    private func hhmm(_ epoch: Int) -> String {
        guard epoch > 0 else { return "----" }
        let s = (epoch + 30) % 86400
        return String(format: "%02d%02d", s / 3600, (s % 3600) / 60)
    }

    private var displayName: String {
        var name = flight.fileName
        if name.lowercased().hasSuffix(".csv") { name = String(name.dropLast(4)) }
        return name
    }

    private var headerLayout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
    }

    private var detailLayout: AnyLayout {
        // Use the current view's size class, which changes as Duo opens or resizes.
        horizontalSizeClass == .regular && !dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(HStackLayout(alignment: .top, spacing: 24))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation { showDetails.toggle() }
            } label: {
                compactSummary
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(eventAccessibilitySummary)
            .accessibilityHint(showDetails ? "Hide flight details" : "Show flight details")

            if showDetails {
                Divider()
                Text(displayName)
                    .font(sf(size: 11, fallback: .caption2))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if isParsed {
                    detailLayout {
                        VStack(alignment: .leading, spacing: 4) {
                            routeLabel
                            Text(flight.date)
                                .font(sf(size: 10, fallback: .caption2))
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        timeDetails
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }

    private var compactSummary: some View {
        VStack(alignment: .leading, spacing: 3) {
            headerLayout {
                Text(displayName)
                    .font(sf(size: 12, weight: .medium, fallback: .caption.weight(.medium)))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 6) {
                    hobbsLabel
                    Image(systemName: showDetails ? "chevron.up" : "chevron.down")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .fixedSize()
            }
            if isParsed {
                compactMetadata
                eventSummary
                if flight.timeOffEpoch == 0 || flight.timeOnEpoch == 0 {
                    Text(flight.timeOffEpoch == 0 && flight.timeOnEpoch == 0
                         ? "No flight boundaries observed"
                         : flight.timeOffEpoch == 0 ? "First takeoff not observed" : "Final landing not observed")
                        .font(sf(size: 10, fallback: .caption2))
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("Could not read Garmin date, time, and UTC offset columns.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(.primary)
    }

    private var compactMetadata: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                compactRoute
                Text("\(flight.date) · UTC").foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 2) {
                compactRoute
                Text("\(flight.date) · UTC").foregroundStyle(.secondary)
            }
        }
        .font(sf(size: 10, fallback: .caption2))
    }

    @ViewBuilder
    private var compactRoute: some View {
        if let departure = record.departure, let arrival = record.arrival {
            Text("\(departure.identifier) → \(arrival.identifier)")
                .fontWeight(.semibold)
                .foregroundStyle(.tint)
        }
    }

    @ViewBuilder
    private var hobbsLabel: some View {
        if isParsed {
            HStack(alignment: .lastTextBaseline, spacing: 2) {
                Text(flight.dt)
                    .font(sf(size: 15, weight: .semibold, mono: true, fallback: .footnote.weight(.semibold).monospacedDigit()))
                    .foregroundStyle(.tint)
                Text("h Hobbs")
                    .font(sf(size: 10, fallback: .caption2))
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Hobbs \(flight.dt) hours")
        } else {
            Text("—")
                .font(.title3.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    private var eventSummary: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: summaryColumnWidth * fontScale), alignment: .leading)],
                  alignment: .leading, spacing: 2) {
            event("Out", flight.timeOutEpoch, description: "Engine start")
            event("Off", flight.timeOffEpoch, description: "Estimated first takeoff", estimated: true)
            event("On", flight.timeOnEpoch, description: "Estimated final landing", estimated: true)
            event("In", flight.timeInEpoch, description: "Engine stop")
            event("Beg", flight.onDutyEpoch, description: "Recording begins")
            event("End", flight.offDutyEpoch, description: "Recording ends")
        }
        .font(sf(size: 10, mono: true, fallback: .caption2.monospacedDigit()))
        .foregroundStyle(.secondary)
    }

    private func event(_ label: String, _ epoch: Int, description: String, estimated: Bool = false) -> some View {
        Text("\(label):\(estimated && epoch > 0 ? "≈" : "")\(hhmm(epoch))")
            .fixedSize()
            .accessibilityLabel(epoch > 0 ? "\(description), \(hhmm(epoch)) UTC" : "\(description), not observed")
    }

    private var eventAccessibilitySummary: String {
        guard isParsed else { return "Could not read Garmin date, time, and UTC offset columns" }
        // Lazy grid children aren't automatically included in a button's spoken label.
        let events = [
            ("Engine start", flight.timeOutEpoch),
            ("Estimated first takeoff", flight.timeOffEpoch),
            ("Estimated final landing", flight.timeOnEpoch),
            ("Engine stop", flight.timeInEpoch),
            ("Recording begins", flight.onDutyEpoch),
            ("Recording ends", flight.offDutyEpoch)
        ]
        return events.map { description, epoch in
            epoch > 0 ? "\(description), \(hhmm(epoch)) UTC" : "\(description), not observed"
        }.joined(separator: "; ")
    }

    private var timeDetails: some View {
        VStack(alignment: .leading, spacing: 4) {
            timeRow("Hobbs", flight.onDuty, flight.offDuty)
            if flight.timeOutEpoch > 0 || flight.timeInEpoch > 0 {
                timeRow("Engine", flight.timeOut, flight.timeIn)
                    .help("Detected using \(flight.engineSignal.label) > \(Int(flight.engineSignal.threshold)) \(flight.engineSignal.units)")
            } else {
                debugRow("Engine", engineDebug)
            }
            if flight.timeOffEpoch > 0 || flight.timeOnEpoch > 0 {
                timeRow("Flight", flight.timeOffEpoch > 0 ? "≈\(flight.timeOff)" : "—",
                        flight.timeOnEpoch > 0 ? "≈\(flight.timeOn)" : "—")
                    .help(flight.flightDetectionNote)
                if flight.timeOffEpoch == 0 || flight.timeOnEpoch == 0 {
                    Text(flight.timeOffEpoch == 0 ? "First takeoff not observed" : "Final landing not observed")
                        .font(sf(size: 10, fallback: .caption2))
                        .foregroundStyle(.secondary)
                }
            } else {
                debugRow("Flight", flightDebug)
            }
        }
    }

    private var engineDebug: String {
        let f = flight
        if f.dbgEngineCount == 0 { return "no \(f.engineSignal.label) data" }
        return String(format: "n=%d max=%.2f %@ (need >%.0f)",
                      f.dbgEngineCount, f.dbgEngineMax, f.engineSignal.units, f.engineSignal.threshold)
    }

    private var flightDebug: String {
        flight.flightDetectionNote.isEmpty ? "No sustained flight detected" : flight.flightDetectionNote
    }

    private func timeRow(_ label: String, _ start: String, _ end: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(label)
                    .frame(minWidth: timeLabelWidth * fontScale, alignment: .leading)
                    .foregroundStyle(.secondary)
                timeRange(start, end)
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 2) {
                Text(label).foregroundStyle(.secondary)
                timeRange(start, end)
            }
        }
        .font(sf(size: 11, fallback: .caption))
    }

    private func timeRange(_ start: String, _ end: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) {
                Text(start)
                Text("→").foregroundStyle(.secondary)
                Text(end)
                Text("UTC").foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(start) UTC")
                Text("→ \(end) UTC")
            }
        }
        .monospacedDigit()
    }

    private func debugRow(_ label: String, _ info: String) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 4))
        return layout {
            Text(label)
                .frame(minWidth: timeLabelWidth * fontScale, alignment: .leading)
                .foregroundStyle(.secondary)
            Text(info)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(sf(size: 11, mono: true, fallback: .caption.monospacedDigit()))
    }

    @ViewBuilder
    private var routeLabel: some View {
        if let dep = record.departure, let arr = record.arrival {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    airportLabel(dep.identifier, distance: record.departureDistanceKm)
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    airportLabel(arr.identifier, distance: record.arrivalDistanceKm)
                }
                .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 4) {
                    airportLabel(dep.identifier, distance: record.departureDistanceKm)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Image(systemName: "arrow.turn.down.right").foregroundStyle(.secondary)
                        airportLabel(arr.identifier, distance: record.arrivalDistanceKm)
                    }
                }
            }
            .font(sf(size: 11, weight: .semibold, fallback: .caption.weight(.semibold)))
            .foregroundStyle(.tint)
        }
    }

    private func airportLabel(_ identifier: String, distance: Double?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(identifier)
            if let distance {
                Text(String(format: "%.1fkm", distance)).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Previews

#Preview("Empty") {
    ContentView()
}

#Preview("Flights") {
    FlightListPreview()
}

private struct FlightListPreview: View {
    // Epochs derived from display strings: midnight UTC + seconds into day.
    // 2025-03-17 00:00 UTC = 1742169600
    // 2025-03-22 00:00 UTC = 1742601600
    @State private var records: [FlightRecord] = [
        FlightRecord(
            flight: FlightTime(
                fileName: "log_2025-03-17.csv",
                onDutyEpoch:  1742169600 + 14*3600 + 59*60,   // 14:59
                offDutyEpoch: 1742169600 + 16*3600 + 42*60,   // 16:42
                timeOutEpoch: 1742169600 + 15*3600 +  4*60,   // 15:04
                timeInEpoch:  1742169600 + 16*3600 + 38*60,   // 16:38
                timeOffEpoch: 1742169600 + 15*3600 +  9*60,   // 15:09
                timeOnEpoch:  1742169600 + 16*3600 + 35*60,   // 16:35
                onDuty: "14:59", offDuty: "16:42",
                timeOut: "15:04", timeIn: "16:38",
                timeOff: "15:09", timeOn: "16:35",
                date: "2025-03-17",
                dt: "1.7",
                firstCoordinate: nil, lastCoordinate: nil,
                dbgMaxTas: 145, engineSignal: .fuelFlow, dbgEngineCount: 45, dbgEngineMax: 18.3
            ),
            departure: nil, arrival: nil,
            departureDistanceKm: 1.2, arrivalDistanceKm: 0.8
        ),
        FlightRecord(
            flight: FlightTime(
                fileName: "log_2025-03-22.csv",
                onDutyEpoch:  1742601600 + 13*3600 + 10*60,   // 13:10
                offDutyEpoch: 1742601600 + 16*3600 + 22*60,   // 16:22  (→ dt 3.2 h)
                timeOutEpoch: 0, timeInEpoch: 0,
                timeOffEpoch: 0, timeOnEpoch: 0,
                onDuty: "13:10", offDuty: "16:22",
                timeOut: "—", timeIn: "—",
                timeOff: "—", timeOn: "—",
                date: "2025-03-22",
                dt: "3.2",
                firstCoordinate: nil, lastCoordinate: nil,
                dbgMaxTas: 34, engineSignal: .fuelFlow, dbgEngineCount: 12, dbgEngineMax: 0.18
            ),
            departure: nil, arrival: nil,
            departureDistanceKm: nil, arrivalDistanceKm: nil
        ),
        FlightRecord(
            flight: FlightTime(
                fileName: "corrupted_file.csv",
                onDutyEpoch: 0, offDutyEpoch: 0,
                timeOutEpoch: 0, timeInEpoch: 0,
                timeOffEpoch: 0, timeOnEpoch: 0,
                onDuty: "—", offDuty: "—",
                timeOut: "—", timeIn: "—",
                timeOff: "—", timeOn: "—",
                date: "—", dt: "",
                firstCoordinate: nil, lastCoordinate: nil,
                dbgMaxTas: 0, engineSignal: .fuelFlow, dbgEngineCount: 0, dbgEngineMax: 0
            ),
            departure: nil, arrival: nil,
            departureDistanceKm: nil, arrivalDistanceKm: nil
        ),
    ]

    private var totalHours: Double { records.compactMap { Double($0.flight.dt) }.reduce(0, +) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(records) { FlightRow(record: $0) }
                        .onDelete { records.remove(atOffsets: $0) }
                }
                Section {
                    HStack {
                        Text("\(records.count) flights").foregroundStyle(.secondary)
                        Spacer()
                        Text(String(format: "%.1f h total", totalHours)).fontWeight(.semibold)
                    }
                    .font(.subheadline)
                }
            }
            .listStyle(.inset)
            .navigationTitle("Hobbs Time")
        }
    }
}
