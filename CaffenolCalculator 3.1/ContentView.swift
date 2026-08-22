import SwiftUI
import UserNotifications
import AppKit
import AVFoundation

// MARK: - Persistenter Beep-Player
// Vorher: pro Ton wurde eine neue AVAudioEngine erzeugt, gestartet und gestoppt.
// Beim 3x-Kippsignal passierte das dreimal in <300ms -> Race Condition auf dem
// Audio-Ausgabegerät, dadurch blieb der Ton während des Kippzyklus oft stumm.
// Jetzt: eine einzige Engine läuft dauerhaft, es wird nur der Buffer neu geplant.
// Es gibt nur noch EINE Sound-Datei ("alarm.mp3"), die je nach Anlass 1x oder 2x abgespielt wird.
final class BeepPlayer {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var buffer: AVAudioPCMBuffer?

    init() {
        engine.attach(player)

        var format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!

        if let url = Bundle.main.url(forResource: "alarm", withExtension: "mp3") {
            do {
                let file = try AVAudioFile(forReading: url)
                format = file.processingFormat

                if let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)) {
                    try file.read(into: buf)
                    buffer = buf
                }
            } catch {
                print("Fehler beim Laden von alarm.mp3: \(error)")
            }
        } else {
            print("Datei alarm.mp3 nicht im Bundle gefunden")
        }

        engine.connect(player, to: engine.mainMixerNode, format: format)

        do {
            try engine.start()
        } catch {
            print("Audio-Engine konnte nicht gestartet werden: \(error)")
        }
    }

    /// Einzelner Alarmton
    func beep() {
        guard let buffer = buffer else {
            print("Kein Alarm-Buffer geladen")
            return
        }
        if !engine.isRunning {
            try? engine.start()
        }
        player.stop()
        player.scheduleBuffer(buffer, at: nil)
        player.play()
    }

    /// Mehrere Alarmtöne kurz hintereinander (z.B. 2x am Schluss)
    func beep(times: Int, interval: TimeInterval = 0.5) {
        for i in 0..<times {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * interval) { [weak self] in
                self?.beep()
            }
        }
    }
}

struct ContentView: View {
    @State private var ausgewaehltesRezept = "Caffenol-C-L (Standentwicklung, ab ISO 400)"
    @State private var mlEingabe = ""

    // PUSH/PULL (aktuell nur für Caffenol-C-H relevant)
    // Faktoren sind Näherungswerte auf Basis der Faustregel "pro Stufe ca. 40 %
    // längere/kürzere Zeit, kompoundierend" und wurden für C-H (mit Jodsalz als
    // Restrainer, dadurch etwas fehlerverzeihender) leicht ans obere Ende
    // angepasst. Immer als Ausgangspunkt verstehen, nicht als Garantie -
    // Testfilm empfohlen, besonders bei +2/+3 Stufen.
    @State private var pushPullStufen: Int = 0 // -3 ... +3

    // TIMER
    @State private var istLaeuft = false
    @State private var restSekunden: Int = 0
    @State private var gesamtSekunden: Int = 0
    @State private var startDate: Date? = nil

    // EVENTS (Kippen)
    @State private var kippEventListe: [KippEvent] = []
    @State private var indexEvent: Int = 0

    @State private var timer: Timer?

    // Ein einziger, dauerhaft laufender Player statt pro Ton eine neue Engine
    private let beepPlayer = BeepPlayer()

    struct KippEvent: Identifiable, Equatable {
        let id = UUID()
        let atSeconds: Int
    }

    let rezepte = [
        "Caffenol-C-L (Standentwicklung, ab ISO 400)",
        "Caffenol-C-M (Normalentwicklung, mittlere ISO z.B. 100)",
        "Caffenol-C-H (Schnellentwickler, hohe ISO, ab 400)"
    ]

    var istCH: Bool {
        ausgewaehltesRezept.contains("Caffenol-C-H")
    }

    var basisWert: Double {
        let formatiert = mlEingabe.replacingOccurrences(of: ",", with: ".")
        return Double(formatiert) ?? 0.0
    }

    /// Zeitfaktor pro Push/Pull-Stufe (nur für C-H genutzt).
    /// +2 Stufen entspricht ca. +90% Zeit (z.B. ISO 100 Film bei ISO 400 belichtet).
    func zeitFaktor(fuerStufe stufe: Int) -> Double {
        switch stufe {
        case -3: return 0.40
        case -2: return 0.55
        case -1: return 0.75
        case 0:  return 1.00
        case 1:  return 1.40
        case 2:  return 1.90
        case 3:  return 2.50
        default: return 1.00
        }
    }

    func stufenBeschreibung(_ stufe: Int) -> String {
        if stufe == 0 {
            return "Normal (0 Stufen)"
        } else if stufe > 0 {
            return "Push +\(stufe) Stufe(n)"
        } else {
            return "Pull \(stufe) Stufe(n)"
        }
    }

    var zutaten: (soda: Double, vitC: Double, salz: Double, kaffee: Double, info: String) {
        switch ausgewaehltesRezept {
        case let x where x.contains("Caffenol-C-L"):
            return (
                soda: basisWert * (16 / 1000),
                vitC: basisWert * (10 / 1000),
                salz: basisWert * (15 / 1000),
                kaffee: basisWert * (40 / 1000),
                info: "Zeit: 70 Minuten bei ca. 20 °C\nKipprhythmus: 60 Sek. initial, danach alle 20 Min. 3x kippen\nEmpfohlen ab ISO 400 (Standentwicklung)"
            )
        case let x where x.contains("Caffenol-C-M"):
            return (
                soda: basisWert * (40 / 1000),
                vitC: basisWert * (16 / 1000),
                salz: 0.0,
                kaffee: basisWert * (40 / 1000),
                info: "Zeit: ca. 12 bis 15 Minuten bei 20 °C\nKipprhythmus: Erste Minute durchgehend, dann jede Minute 3x kippen\nEmpfohlen für mittlere ISO-Filme (z.B. ISO 100/400)"
            )
        default:
            // Caffenol-C-H
            let minuten = entwicklungsZeitSekunden / 60
            let sekunden = entwicklungsZeitSekunden % 60
            let zeitText = sekunden > 0 ? "\(minuten) Min. \(sekunden) Sek." : "\(minuten) Minuten"
            let stufenText = stufenBeschreibung(pushPullStufen)

            var info = "Zeit: ca. \(zeitText) bei 20 °C (\(stufenText))\n"
            info += "Kipprhythmus: Erste Minute durchgehend, dann jede Minute 3x kippen\n"
            info += "Empfohlen für hochempfindliche Filme oder Push-Entwicklung"
            if pushPullStufen != 0 {
                info += "\nHinweis: Chemie-Mengen bleiben bei Push/Pull unverändert, nur die Zeit wird angepasst. Faktoren sind Näherungswerte - bei starkem Push (+2/+3) mit Testfilm prüfen."
            }

            return (
                soda: basisWert * (54 / 1000),
                vitC: basisWert * (16 / 1000),
                salz: basisWert * (15 / 1000),
                kaffee: basisWert * (40 / 1000),
                info: info
            )
        }
    }

    var entwicklungsZeitSekunden: Int {
        switch ausgewaehltesRezept {
        case let x where x.contains("Caffenol-C-L"):
            return 70 * 60
        case let x where x.contains("Caffenol-C-M"):
            return 13 * 60
        default:
            // Caffenol-C-H: Basiszeit 12 Min., skaliert um Push/Pull-Stufen
            let basisSekunden = 12 * 60
            return Int((Double(basisSekunden) * zeitFaktor(fuerStufe: pushPullStufen)).rounded())
        }
    }

    func kippEvents(total: Int) -> [KippEvent] {
        switch ausgewaehltesRezept {
        case let x where x.contains("Caffenol-C-L"):
            var events: [KippEvent] = []
            events.append(KippEvent(atSeconds: 60))

            let rest: [Int] = [20 * 60, 40 * 60, 60 * 60]
            for t in rest where t <= total {
                events.append(KippEvent(atSeconds: t))
            }
            return events.sorted(by: { $0.atSeconds < $1.atSeconds })

        case let x where x.contains("Caffenol-C-M"):
            return stride(from: 60, through: total, by: 60).map { t in
                KippEvent(atSeconds: t)
            }

        default:
            return stride(from: 60, through: total, by: 60).map { t in
                KippEvent(atSeconds: t)
            }
        }
    }

    func formatZeit(_ sek: Int) -> String {
        let m = sek / 60
        let s = sek % 60
        return String(format: "%02d:%02d", m, s)
    }

    // MARK: - Notifications + Ton

    func requestNotificationPermissionIfNeeded() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func notifyKippen() {
        let content = UNMutableNotificationContent()
        content.title = "Caffenol Timer"
        content.body = "Jetzt kippen (gemäß Rezept)!"
        content.sound = nil

        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)

        beepPlayer.beep()
    }

    func notifyFertig() {
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()

        let content = UNMutableNotificationContent()
        content.title = "Caffenol Timer"
        content.body = "Entwicklung fertig."
        content.sound = nil

        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)

        beepPlayer.beep(times: 2)
    }

    // MARK: - Timer Logic

    func setRezeptZeitVorgabe() {
        gesamtSekunden = max(0, entwicklungsZeitSekunden)
        restSekunden = gesamtSekunden
        kippEventListe = kippEvents(total: gesamtSekunden)
        indexEvent = 0
        startDate = nil
    }

    func currentElapsedSeconds() -> Int {
        if istLaeuft, let sd = startDate {
            return max(0, Int(Date().timeIntervalSince(sd)))
        }
        return max(0, gesamtSekunden - restSekunden)
    }

    func syncKippIndex() {
        let elapsed = currentElapsedSeconds()
        indexEvent = 0
        while indexEvent < kippEventListe.count,
              elapsed >= kippEventListe[indexEvent].atSeconds {
            indexEvent += 1
        }
    }

    func extendRest(by delta: Int) {
        guard delta > 0 else { return }

        let elapsedNow = currentElapsedSeconds()
        gesamtSekunden = max(0, gesamtSekunden + delta)
        restSekunden = max(0, gesamtSekunden - elapsedNow)

        kippEventListe = kippEvents(total: gesamtSekunden)
        syncKippIndex()
    }

    func verkürzeRest(by delta: Int) {
        guard delta > 0 else { return }

        let elapsedNow = currentElapsedSeconds()
        let newGesamt = max(elapsedNow, gesamtSekunden - delta)

        gesamtSekunden = newGesamt
        restSekunden = max(0, gesamtSekunden - elapsedNow)

        kippEventListe = kippEvents(total: gesamtSekunden)
        syncKippIndex()

        if restSekunden <= 0, istLaeuft {
            stoppe(fertig: true)
        }
    }

    func starte() {
        requestNotificationPermissionIfNeeded()

        istLaeuft = true
        indexEvent = 0

        restSekunden = gesamtSekunden
        kippEventListe = kippEvents(total: gesamtSekunden)

        timer?.invalidate()
        let tickIntervall: TimeInterval = 0.5
        startDate = Date()

        timer = Timer.scheduledTimer(withTimeInterval: tickIntervall, repeats: true) { _ in
            guard istLaeuft else { return }
            guard let sd = startDate else { return }

            let elapsed = Int(Date().timeIntervalSince(sd))
            let verbleibend = gesamtSekunden - elapsed
            restSekunden = max(0, verbleibend)

            while indexEvent < kippEventListe.count,
                  elapsed >= kippEventListe[indexEvent].atSeconds {
                notifyKippen()
                indexEvent += 1
            }

            if verbleibend <= 0 {
                stoppe(fertig: true)
            }
        }
    }

    func stoppe(fertig: Bool) {
        istLaeuft = false
        timer?.invalidate()
        timer = nil
        startDate = nil

        if fertig {
            notifyFertig()
        } else {
            UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
        }
    }

    // MARK: - UI
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {

            Text("Caffenol-Rezept wählen:")
                .font(.subheadline)
                .bold()

            Picker("", selection: $ausgewaehltesRezept) {
                ForEach(rezepte, id: \.self) { rezept in
                    Text(rezept).tag(rezept)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()

            if istCH {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Push/Pull (nur Caffenol-C-H):")
                        .font(.subheadline)
                        .bold()

                    Stepper(value: $pushPullStufen, in: -3...3) {
                        Text(stufenBeschreibung(pushPullStufen))
                    }
                    .onChange(of: pushPullStufen) { _ in
                        stoppe(fertig: false)
                        setRezeptZeitVorgabe()
                    }
                }
            }

            Divider()

            HStack {
                Text("Entwicklungsflüssigkeit:")
                    .bold()
                TextField("z.B. 500", text: $mlEingabe)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 120)
                Text("ml")
            }

            Divider()

            Text("Benötigte Zutaten:")
                .font(.subheadline)
                .bold()

            VStack(alignment: .leading, spacing: 6) {
                Text("**Waschsoda:** \(zutaten.soda, format: .number.precision(.fractionLength(2))) g")
                Text("**Vitamin C:** \(zutaten.vitC, format: .number.precision(.fractionLength(2))) g")

                if zutaten.salz > 0 {
                    Text("**Salz (od. KBr):** \(zutaten.salz, format: .number.precision(.fractionLength(2))) g")
                }

                Text("**Instant Kaffee:** \(zutaten.kaffee, format: .number.precision(.fractionLength(2))) g")
            }
            .font(.body)
            .padding(.leading, 4)

            Divider()

            VStack(alignment: .leading, spacing: 4) {
                Text("Anleitung & Hinweise:")
                    .font(.caption)
                    .bold()
                    .foregroundColor(.secondary)

                Text(zutaten.info)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                Text("Timer & Kipp-Alarme")
                    .font(.subheadline)
                    .bold()

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Restzeit:")
                            .font(.system(size: 44, weight: .bold, design: .rounded))
                        Text(formatZeit(restSekunden))
                            .font(.system(size: 44, weight: .bold, design: .rounded))
                            .monospacedDigit()
                    }

                    HStack(spacing: 12) {
                        Button("-") {
                            if istLaeuft {
                                verkürzeRest(by: 60)
                            } else {
                                gesamtSekunden = max(0, gesamtSekunden - 60)
                                restSekunden = gesamtSekunden
                                kippEventListe = kippEvents(total: gesamtSekunden)
                                indexEvent = 0
                            }
                        }
                        .buttonStyle(.bordered)

                        Button("+") {
                            if istLaeuft {
                                extendRest(by: 60)
                            } else {
                                gesamtSekunden += 60
                                restSekunden = gesamtSekunden
                                kippEventListe = kippEvents(total: gesamtSekunden)
                                indexEvent = 0
                            }
                        }
                        .buttonStyle(.bordered)
                    }
                }

                HStack(spacing: 12) {
                    Button(istLaeuft ? "Stop" : "Start") {
                        if istLaeuft {
                            stoppe(fertig: false)
                        } else {
                            starte()
                        }
                    }
                    .buttonStyle(.borderedProminent)

                    Button("Neu berechnen") {
                        stoppe(fertig: false)
                        setRezeptZeitVorgabe()
                    }
                    .buttonStyle(.bordered)
                }

                if kippEventListe.isEmpty {
                    Text("Keine Kipp-Events für dieses Rezept berechnet.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else if indexEvent < kippEventListe.count {
                    let next = kippEventListe[indexEvent]
                    Text("Nächster Kippzeitpunkt: \(formatZeit(max(0, next.atSeconds)))")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    Text("Keine weiteren Kipp-Events.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Text("Caffenol Calculator von Uwe Schürmann")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Divider()

            HStack {
                Spacer()
                Button("Beenden") {
                    NSApplication.shared.terminate(nil)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
            }
        }
        .padding()
        .frame(width: 450)
        .onAppear {
            setRezeptZeitVorgabe()
        }
        .onChange(of: ausgewaehltesRezept) { _ in
            pushPullStufen = 0
            stoppe(fertig: false)
            setRezeptZeitVorgabe()
        }
    }
}
