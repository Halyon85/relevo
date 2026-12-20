import Darwin
import Foundation

/// Cuando las ramas de un proyecto git cambiaron en los dos discos: ¿son commits propios de cada lado, o uno de los
/// dos solo está atrasado? Lo usa `Planificador` (lo arma `Sincronizador.completar`).
///
/// Un lado puede ganar solo si todo lo que movió el otro ya está adentro del suyo: cada rama del que pierde apunta al
/// mismo commit o a uno anterior. Así se lleva un `.git` entero sin perder commits. Ante cualquier duda (git no
/// contesta, una referencia rara, un commit que falta) la respuesta es que no gana nadie y el `.git` no se toca.
struct HistoriaGit {
    /// La carpeta del par en cada disco (ruta completa).
    let raizHub: String
    let raizPortatil: String
    let contieneCommit: ((_ repo: String, _ commit: String, _ en: String?) -> Bool)?

    private enum Destino: Equatable { case nada, commit(String), raro }

    /// Los lados que pueden ganar. `movidas`: las ramas que cambió cada lado, en rutas desde el `.git` (HEAD,
    /// refs/heads/main, packed-refs).
    func puedenGanar(repo: String, movidas: [Lado: [String]]) -> Set<Lado> {
        guard contieneCommit != nil else { return [] }
        let carpetas: [Lado: String] = [.hub: carpeta(raizHub, repo), .portatil: carpeta(raizPortatil, repo)]
        let empaquetadas = carpetas.mapValues { Self.empaquetadas($0 + "/.git/packed-refs") }
        func destino(_ ref: String, _ lado: Lado) -> Destino {
            Self.destino(ref, git: carpetas[lado]! + "/.git", empaquetadas: empaquetadas[lado]!)
        }
        return Set(Lado.allCases.filter { ganador in
            let pierde = ganador.otro
            // Lo que se juega el que pierde: las ramas que movió. packed-refs trae muchas en un archivo: todas las suyas
            // que no tengan además un archivo suelto (ese manda sobre packed-refs).
            var refs = Set<String>()
            for r in movidas[pierde] ?? [] {
                if r == "packed-refs" {
                    refs.formUnion(empaquetadas[pierde]!.keys.filter(Planificador.esRamaPropia))
                } else { refs.insert(r) }
            }
            return refs.allSatisfy { ref in
                let suyo = destino(ref, pierde), mio = destino(ref, ganador)
                if suyo == .nada { return true }
                guard case .commit(let viejo) = suyo else { return false }
                switch mio {
                case .commit(let nuevo): return viejo == nuevo || contieneCommit!(carpetas[ganador]!, viejo, nuevo)
                case .nada: return contieneCommit!(carpetas[ganador]!, viejo, nil)   // la borró: ¿están sus commits?
                case .raro: return false
                }
            }
        })
    }

    private func carpeta(_ raiz: String, _ repo: String) -> String { repo.isEmpty ? raiz : raiz + "/" + repo }

    /// A qué commit apunta una referencia: su archivo suelto o, si no está, packed-refs. HEAD y otras pueden apuntar a
    /// otra referencia ("ref: refs/heads/main"): se sigue.
    private static func destino(_ ref: String, git: String, empaquetadas: [String: String]) -> Destino {
        var ref = ref
        for _ in 0..<5 {
            // Los nombres vienen de los discos: nada de salir del .git, ni por ".." ni por un enlace.
            let archivo = git + "/" + ref
            guard Rutas.relativaSegura(ref), Rutas.sinEnlaces((archivo as NSString).deletingLastPathComponent, desde: git) else { return .raro }
            var st = stat()
            let falta = lstat(archivo, &st) != 0
            if falta && errno != ENOENT && errno != ENOTDIR { return .raro }
            if falta || (st.st_mode & S_IFMT) == S_IFDIR {
                guard let c = empaquetadas[ref] else { return .nada }
                return esCommit(c) ? .commit(c) : .raro
            }
            guard (st.st_mode & S_IFMT) == S_IFREG, let datos = FileManager.default.contents(atPath: archivo) else { return .raro }
            let texto = String(decoding: datos.prefix(4096), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if texto.hasPrefix("ref:") {
                ref = texto.dropFirst(4).trimmingCharacters(in: .whitespaces)
                guard ref.hasPrefix("refs/") else { return .raro }
                continue
            }
            return esCommit(texto) ? .commit(texto) : .raro
        }
        return .raro
    }

    /// Solo el número de un commit (SHA-1 o SHA-256): lo que se lee del disco llega a git como argumento.
    static func esCommit(_ s: String) -> Bool {
        (s.utf8.count == 40 || s.utf8.count == 64) && s.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
    }

    private static func empaquetadas(_ archivo: String) -> [String: String] {
        guard let datos = FileManager.default.contents(atPath: archivo) else { return [:] }
        var salida: [String: String] = [:]
        for linea in String(decoding: datos, as: UTF8.self).split(separator: "\n") where !linea.hasPrefix("#") && !linea.hasPrefix("^") {
            let partes = linea.split(separator: " ", maxSplits: 1)
            if partes.count == 2 { salida[String(partes[1])] = String(partes[0]) }
        }
        return salida
    }
}
