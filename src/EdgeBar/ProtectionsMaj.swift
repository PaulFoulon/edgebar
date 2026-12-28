// Protections around a Corsair update written to a real Edge: what must be true before it starts, and in which order the
// app is held back and released. Without AppKit nor IOKit: the actions themselves are a MilieuMaj (MilieuApp.swift), so that
// the rules are tested without the app.
import Foundation

/// State of the Mac and of the app, just before an update.
struct ConditionsMaj: Equatable {
    /// Mains power (always true on a Mac without a battery).
    var secteur = true
    /// The MacBook is closed: it could fall asleep when the Edge's picture goes off, which nothing in the app can prevent.
    var capotFerme = false
    /// EdgeBar is already reading or writing a chip of the Edge.
    var edgeOccupe = false
    /// Another running program that also talks to the Edge.
    var autreProgramme: String?

    /// Why the update cannot start. nil: it can.
    var empechement: String? {
        if edgeOccupe { return "EdgeBar is already reading or writing the Edge: wait for it to finish." }
        return empechementExterieur
    }
    /// The same, once EdgeBar itself is held back by the update.
    var empechementExterieur: String? {
        if let autreProgramme { return "Quit \(autreProgramme) first: it also talks to the Edge." }
        if capotFerme { return "Open the MacBook first: closed, it could fall asleep in the middle." }
        return secteur ? nil : "Plug the Mac into mains power first."
    }
}

protocol MilieuMaj: AnyObject {
    /// The USB access is unlocked.
    var disponible: Bool { get }
    func conditions() -> ConditionsMaj
    /// Main thread: no other frame from the app to the Edge, no quitting, touch paused, Mac kept awake. And back.
    func proteger()
    func relacher()
    /// Waits for the requests sent just before `proteger` to be over.
    func laisserFinir()
    func ouvrir() throws -> LiaisonMaj
    /// An update has started and is not finished: remembered even if the app or the Mac stops, with what it writes. nil: finished.
    func marquerInterrompue(_ r: MajCorsair.Reprise?)
}

/// One update of a real Edge: `commencer` on the main thread, `executer` on a thread of its own, `finir` on the main thread.
final class SeanceMaj {
    private let milieu: MilieuMaj
    private let fw: ProgrammeCorsair.Firmwares
    private var protege = false
    var journal: (String) -> Void = { _ in }
    var progression: (MajCorsair.Etape, Double?) -> Void = { _, _ in }
    var rebrancher: () -> Void = {}
    /// Only the microcontroller (MajCorsair.mcuSeul).
    var mcuSeul = false
    /// Keeps a copy of the current firmware before anything is written. If it throws, the
    /// update does not start.
    var sauvegarder: (() throws -> Void)?

    init(milieu: MilieuMaj, firmwares: ProgrammeCorsair.Firmwares) { self.milieu = milieu; fw = firmwares }

    /// Checks everything, then holds the app back. If it throws, nothing has changed.
    func commencer(accord: Bool) throws {
        guard milieu.disponible else { throw MajCorsair.Erreur("Installing Corsair's firmware is not available yet.") }
        guard accord else { throw MajCorsair.Erreur("The update needs your agreement.") }
        guard !protege else { throw MajCorsair.Erreur("The update is already running.") }
        if let e = milieu.conditions().empechement { throw MajCorsair.Erreur(e) }
        protege = true
        milieu.proteger()
    }

    /// Blocking. The link is opened, used and released here, on the calling thread.
    func executer() throws {
        guard protege else { throw MajCorsair.Erreur("The app is not ready for the update. Nothing was written.") }
        milieu.laisserFinir()
        do { try sauvegarder?() } catch { throw MajCorsair.Erreur("\(error). Nothing was written.") }
        // checked again: the charger may have been unplugged meanwhile
        if let e = milieu.conditions().empechementExterieur { throw MajCorsair.Erreur(e + " Nothing was written.") }
        let maj = MajCorsair(liaison: try milieu.ouvrir(), firmwares: fw)
        maj.journal = journal
        maj.mcuSeul = mcuSeul
        maj.rebrancher = rebrancher
        var marque = false
        maj.progression = { [milieu, progression, mcuSeul] e, p in
            // the first step is announced before the first frame that changes anything
            if !marque, e != .controle { marque = true; milieu.marquerInterrompue(mcuSeul ? .mcuSeul : .deuxPuces) }
            progression(e, p)
        }
        try maj.executer()
        milieu.marquerInterrompue(nil)
    }

    /// Always called, whatever the result.
    func finir() {
        guard protege else { return }
        protege = false
        milieu.relacher()
    }
}
