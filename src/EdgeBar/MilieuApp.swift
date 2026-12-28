// The protections of a Corsair update (ProtectionsMaj.swift) in the real app and on the real Mac.
import AppKit
import IOKit.ps

final class MilieuApp: MilieuMaj {
    /// An update of a real Edge is running (main thread): no quitting, no other update window.
    private(set) static var enCours = false
    private static let cle = "majCorsairInterrompue"
    private static let cleMcuSeul = "majCorsairInterrompueMcuSeul"
    static var interrompue: Bool { UserDefaults.standard.bool(forKey: cle) }
    static var reprise: MajCorsair.Reprise? { !interrompue ? nil : UserDefaults.standard.bool(forKey: cleMcuSeul) ? .mcuSeul : .deuxPuces }

    private let edge: Model
    private var activite: NSObjectProtocol?

    init(edge: Model) { self.edge = edge }

    var disponible: Bool { TransportIOKit.activee }

    func conditions() -> ConditionsMaj {
        ConditionsMaj(secteur: Self.surSecteur, capotFerme: Self.capotFerme,
                      edgeOccupe: MisesAJour.puceOccupee || CorrectifFlouModel.shared.occupe || EdgeLogoReader.lectureEnCours,
                      autreProgramme: Self.autreProgramme)
    }

    /// The same conditions for the other writes (boot logo, firmware copy, sharp picture, touch panel), which check by themselves
    /// that the Edge is free. nil: the write can start. A repair only shows it: it must stay possible.
    static var empechementEcriture: String? {
        ConditionsMaj(secteur: surSecteur, capotFerme: capotFerme, autreProgramme: autreProgramme).empechementExterieur
    }

    static var surSecteur: Bool {
        guard let i = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let t = IOPSGetProvidingPowerSourceType(i)?.takeUnretainedValue() else { return false }
        return t as String == kIOPSACPowerValue
    }

    /// Always false on a Mac without a lid.
    static var capotFerme: Bool {
        let s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard s != 0 else { return false }
        defer { IOObjectRelease(s) }
        return IORegistryEntryCreateCFProperty(s, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool ?? false
    }

    /// Corsair's own programs, or a second EdgeBar.
    static var autreProgramme: String? {
        let moi = NSRunningApplication.current
        return NSWorkspace.shared.runningApplications.first { a in
            guard a.processIdentifier != moi.processIdentifier else { return false }
            let id = a.bundleIdentifier?.lowercased() ?? ""
            return id.hasPrefix("com.corsair") || a.localizedName?.lowercased().contains("icue") == true
                || (!id.isEmpty && id == moi.bundleIdentifier?.lowercased())
        }.map { $0.bundleIdentifier == moi.bundleIdentifier ? "the other copy of EdgeBar" : $0.localizedName ?? "Corsair's program" }
    }

    func proteger() {
        // back to the normal picture first: afterwards nothing more goes to the display chip
        if edge.testPattern != 0 { edge.showTestPattern(0) }
        CorrectifFlouModel.shared.arreterApercu()
        Self.enCours = true
        EdgeFlasher.ecritureEnCours = true   // checked by everything that talks to the Edge, and by the app's own updates
        edge.pauseTactile(true)
        let logo = BootLogoModel.shared
        logo.debutRedemarrage(duree: 1200)
        logo.ignorerBranchement(secondes: 1800)
        activite = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleDisplaySleepDisabled, .suddenTerminationDisabled, .automaticTerminationDisabled],
            reason: "Updating the XENEON EDGE firmware")
    }

    func relacher() {
        if let a = activite { ProcessInfo.processInfo.endActivity(a); activite = nil }
        EdgeFlasher.ecritureEnCours = false
        Self.enCours = false
        let logo = BootLogoModel.shared
        logo.ignorerBranchement(secondes: 60)
        // interrupted: the Edge may stay black, do not hide the way to repair it behind "Restarting the display…"
        if Self.interrompue { logo.debutRedemarrage(duree: 5) } else { logo.finRedemarragePossible() }
        edge.pauseTactile(false)
        edge.lireVersions()
        CorrectifFlouModel.shared.actualiser()
    }

    /// DDC commands are queued; a read of the versions already started lasts 4.3 s at most.
    func laisserFinir() {
        DDC.queue.sync {}
        Thread.sleep(forTimeInterval: 5)
    }

    func ouvrir() throws -> LiaisonMaj { LiaisonUSB(transport: try TransportIOKit()) }
    func marquerInterrompue(_ r: MajCorsair.Reprise?) {
        UserDefaults.standard.set(r == .mcuSeul, forKey: Self.cleMcuSeul)
        UserDefaults.standard.set(r != nil, forKey: Self.cle)
    }
}
