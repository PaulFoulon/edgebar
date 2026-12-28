// Made-up USB devices around the simulated Edge: connections with a new identifier each time, time to come back, other
// reports in the middle, replies to the version questions. No IOKit.
import Foundation

final class FauxTransport: TransportHID {
    let edge: EdgeSimule
    var reception: ((UInt64, [UInt8]) -> Void)?
    /// A second Edge is connected.
    var intrus = false
    /// The frames that change the mode act, but are reported as failed.
    var echecApparent = false
    private(set) var envois = 0
    /// Frames sent less than a second after a connection.
    private(set) var tropTot = 0

    private var id: UInt64 = 1, connecte: TimeInterval = -10
    private var etat: (mode: MajCorsair.Mode, absent: Bool, ecrit: Bool)
    private var tours = 0

    init(_ e: EdgeSimule) { edge = e; etat = (e.mode, e.absent, false) }

    var heure: TimeInterval { edge.heure }

    /// A change of mode, a power cut or the end of a display chip write: gone, back 1.5 s later as another connection.
    private func suivre() {
        let ecrit = edge.mode == .normal && !edge.absent && edge.versions().affichage == nil
        if edge.mode != etat.mode || edge.absent != etat.absent || etat.ecrit && !ecrit { id += 1; connecte = heure + 1.5 }
        etat = (edge.mode, edge.absent, ecrit)
    }

    func rebrancher() { edge.rebrancher(); suivre(); id += 1; connecte = heure + 1.5 }

    func appareils() -> [Appareil] {
        suivre()
        let a = edge.absent || heure < connecte ? [] : [Appareil(id: id, mode: edge.mode)]
        return intrus ? a + [Appareil(id: 999, mode: .normal)] : a
    }

    func envoyer(_ r: [UInt8], a cible: UInt64) -> Bool {
        guard appareils().contains(where: { $0.id == cible }), cible == id else { return false }
        envois += 1
        if heure - connecte < 1 { tropTot += 1 }
        let v = edge.versions()
        if edge.mode == .normal, r[1] == 0x09 || r[1] == 0x0D, !etat.ecrit {
            reception?(id, MajCorsair.trame([1, 0x11, 0, 0, 0, 2, 0, 0]))   // rotation, sent by the Edge on its own
            if r[1] == 0x09, let t = v.affichage { texte(0x09, 0, t) }
            if r[1] == 0x0D, let t = v.mcu {
                texte(0x0D, 0, "SM32,01,SC,SQ,Coruscant LCD," + t)
                texte(0x0D, 1, "Nov 10 2025,10:07:10")
            }
            return true
        }
        let ok = edge.envoyer(r)
        let bascule = r[1] == 0x0B || r[1] == 0x0C && r[3] == 0xFF && r[4] == 0xFF
        suivre()
        return ok && !(echecApparent && bascule)
    }

    private func texte(_ cmd: UInt8, _ partie: UInt8, _ t: String) {
        reception?(id, MajCorsair.trame([1, cmd, 0, 0, partie, UInt8(t.utf8.count)] + Array(t.utf8)))
    }

    func pomper(_ duree: TimeInterval) {
        tours += 1
        if tours % 97 == 0, !edge.absent { reception?(id, MajCorsair.trame([1, 0x11, 0, 0, 0, 2, 0, 0])) }
        if let r = edge.recevoir(max(0.001, duree)) { reception?(id, r) }
        suivre()
    }
}
