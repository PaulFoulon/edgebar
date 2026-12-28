// What to install from Corsair's updater, one box per chip (window: MajCorsairView.swift), and the order it is done in.
// Only decisions: no device access.
import Foundation

struct ChoixCorsair: Equatable {
    struct Ligne: Equatable {
        let puce: Puce
        /// Version in the chip. nil: not read.
        let installee: String?
        let nouvelle: String
        /// Why the box can be ticked with care, or why it cannot be ticked.
        var note: String?
        /// The box can be changed.
        var modifiable = true
    }

    let lignes: [Ligne]
    private(set) var coches: Set<Puce>
    /// The display chip needs the microcontroller to be updated with it.
    private let affichageAvecMicro: Bool

    init(versions v: FirmwareVersions, tactileSurChargeur: Bool = false, reprise: MajCorsair.Reprise? = nil) {
        var micro = Ligne(puce: .microcontroleur, installee: v.microcontroleur, nouvelle: MajCorsair.mcuNouveau)
        var affichage = Ligne(puce: .affichage, installee: v.affichage, nouvelle: MajCorsair.affichageNouveau)
        var coches: Set<Puce> = [], avecMicro = false
        if let reprise {
            coches = reprise == .mcuSeul ? [.microcontroleur] : [.microcontroleur, .affichage]
            micro.modifiable = false; affichage.modifiable = false
            micro.note = "Interrupted: run again to finish"
            affichage.note = reprise == .mcuSeul ? "Finish the microcontroller first" : micro.note
        } else {
            do {
                let p = try MajCorsair.plan(affichage: v.affichage, mcu: v.microcontroleur)
                if p.mcu { coches.insert(.microcontroleur); micro.note = "The previous version cannot be brought back" }
                else { micro.modifiable = false; micro.note = "Already installed" }
                if p.affichage {
                    coches.insert(.affichage)
                    affichage.note = "Erases a custom logo and the sharp picture fix" + (p.mcu ? " · needs the new microcontroller" : "")
                } else { affichage.modifiable = false; affichage.note = "Already installed" }
                avecMicro = p.mcu
            } catch {
                micro.modifiable = false; affichage.modifiable = false
                micro.note = "\(error)"; affichage.note = micro.note
            }
        }
        // never ticked beforehand: it replaces a firmware that may do more
        var tactile = Ligne(puce: .dalle, installee: tactileSurChargeur ? nil : v.dalle, nouvelle: ProgrammeCorsair.versionTactile)
        if tactileSurChargeur { tactile.note = "Its last installation was interrupted: this brings touch back" }
        else if v.dalle == nil { tactile.modifiable = false; tactile.note = "The version of this chip could not be read" }
        else if v.dalle == tactile.nouvelle { tactile.modifiable = false; tactile.note = "Already installed" }
        else if let d = v.dalle, FirmwareLibre.multipointALaDemande(d) || d.hasSuffix("-mt") { tactile.note = "Multi-touch stops working with it" }
        else { tactile.note = "Has no multi-touch" }
        lignes = [micro, affichage, tactile]
        self.coches = coches
        affichageAvecMicro = avecMicro
    }

    /// Ticks or unticks a box, and the one that cannot go without it.
    mutating func basculer(_ p: Puce) {
        guard lignes.first(where: { $0.puce == p })?.modifiable == true else { return }
        if coches.remove(p) != nil {
            if p == .microcontroleur, affichageAvecMicro { coches.remove(.affichage) }
        } else {
            coches.insert(p)
            if p == .affichage, affichageAvecMicro { coches.insert(.microcontroleur) }
        }
    }

    /// What goes through Corsair's own update (microcontroller, then display chip).
    var plan: MajCorsair.Plan { .init(mcu: coches.contains(.microcontroleur), affichage: coches.contains(.affichage)) }
    var tactile: Bool { coches.contains(.dalle) }
    var rien: Bool { coches.isEmpty }
    /// In the order they are written.
    var puces: [Puce] { lignes.map(\.puce).filter(coches.contains) }

    /// "Microcontroller, display chip"
    static func noms(_ p: [Puce]) -> String {
        p.enumerated().map { $0.offset == 0 ? $0.element.nom : $0.element.nom.lowercased() }.joined(separator: ", ")
    }

    /// Runs the parts one after the other (main thread). The first failure stops everything: what follows is never started.
    /// `fini`: number of parts done, and the failure.
    static func enchainer(_ parties: [(@escaping (String?) -> Void) -> Void], faites: Int = 0, fini: @escaping (Int, String?) -> Void) {
        guard faites < parties.count else { return fini(faites, nil) }
        let partie = parties[faites]
        partie { erreur in
            if let erreur { fini(faites, erreur) } else { enchainer(parties, faites: faites + 1, fini: fini) }
        }
    }
}
