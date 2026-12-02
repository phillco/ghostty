import Foundation

/// Finds an Xcode project's own app icon (`AppIcon.appiconset`) for
/// projects with no `project-icons.toml` entry or same-named app, so iOS
/// projects get their icon too.
extension VerticalTabs.ProjectIcons {
    enum AppIconSets {
        /// Folders never searched: VCS, build products, dependencies.
        static let skipped: Set<String> = [
            ".git", ".build", "DerivedData", "build", "Pods", "node_modules", ".swiftpm", "Carthage",
        ]
        /// Targets ranked behind the app itself.
        static let secondaryTargets = ["watch", "widget", "extension", "tests", "debug", "clip", "intents"]
        static let maxDepth = 4
        /// A search reads at most this many folders, so a huge tree stays cheap.
        static let maxFolders = 4_000

        /// Whether `dir` is a project's own root (a checkout, or an Xcode or
        /// SwiftPM project), so a plain folder of projects doesn't take one
        /// of its children's icons.
        static func isProjectRoot(_ dir: String, fileManager: FileManager = .default) -> Bool {
            guard let names = try? fileManager.contentsOfDirectory(atPath: dir) else { return false }
            return names.contains { name in
                name == ".git" || name == "Package.swift" || name.hasSuffix(".xcodeproj") || name.hasSuffix(".xcworkspace")
            }
        }

        /// The best icon image under project folder `root`, or nil; only for
        /// a project root (`isProjectRoot`).
        static func icon(inProject root: String, fileManager: FileManager = .default) -> String? {
            guard isProjectRoot(root, fileManager: fileManager) else { return nil }
            let sets = appIconSets(under: root, fileManager: fileManager)
            let ranked = rank(sets, root: root)
            for set in ranked {
                if let image = bestImage(inSet: set, fileManager: fileManager) { return image }
            }
            return nil
        }

        /// Every `*.appiconset` within `maxDepth` folders of `root`.
        static func appIconSets(under root: String, fileManager: FileManager = .default) -> [String] {
            var found: [String] = []
            var queue: [(path: String, depth: Int)] = [(root, 0)]
            var visited = 0
            while !queue.isEmpty, visited < maxFolders {
                let (dir, depth) = queue.removeFirst()
                visited += 1
                guard let names = try? fileManager.contentsOfDirectory(atPath: dir) else { continue }
                for name in names.sorted() where !skipped.contains(name) {
                    let path = (dir as NSString).appendingPathComponent(name)
                    if name.hasSuffix(".appiconset") {
                        found.append(path)
                        continue
                    }
                    guard depth < maxDepth, !name.hasPrefix(".") else { continue }
                    var isDir: ObjCBool = false
                    guard fileManager.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue,
                          !name.hasSuffix(".app"), !name.hasSuffix(".xcodeproj") else { continue }
                    queue.append((path, depth + 1))
                }
            }
            return found
        }

        /// Main targets first (`GrooveCast` before `GrooveCastWatch`), then
        /// the exact `AppIcon` set, then targets named like the project, then shallower.
        static func rank(_ sets: [String], root: String) -> [String] {
            let rootName = normalizedName((root as NSString).lastPathComponent)
            func key(_ set: String) -> [Int] {
                let relative = set.hasPrefix(root + "/") ? String(set.dropFirst(root.count + 1)) : set
                let parts = relative.split(separator: "/").map(String.init)
                let folders = parts.dropLast().filter { !$0.hasSuffix(".xcassets") }
                let secondary = folders.contains { folder in
                    let lower = folder.lowercased()
                    return secondaryTargets.contains { lower.contains($0) }
                }
                let exact = (set as NSString).lastPathComponent == "AppIcon.appiconset"
                let target = normalizedName(folders.last ?? "")
                let named = !target.isEmpty && !rootName.isEmpty
                    && (rootName.hasPrefix(target) || target.hasPrefix(rootName))
                return [secondary ? 1 : 0, exact ? 0 : 1, named ? 0 : 1, parts.count]
            }
            return sets.sorted { a, b in
                let (ka, kb) = (key(a), key(b))
                return ka == kb ? a < b : ka.lexicographicallyPrecedes(kb)
            }
        }

        private static func normalizedName(_ name: String) -> String {
            String(name.lowercased().filter { $0.isLetter || $0.isNumber })
        }

        /// The set's largest light, untinted image that exists, preferring
        /// iOS/universal, then Mac. Without a usable `Contents.json`, the
        /// largest PNG in the folder.
        static func bestImage(inSet set: String, fileManager: FileManager = .default) -> String? {
            let exists = { (name: String) in fileManager.fileExists(atPath: (set as NSString).appendingPathComponent(name)) }
            if let data = fileManager.contents(atPath: (set as NSString).appendingPathComponent("Contents.json")),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let images = json["images"] as? [[String: Any]] {
                var best: (rank: (Int, Double), name: String)?
                for image in images {
                    guard let name = image["filename"] as? String, exists(name) else { continue }
                    // Dark and tinted variants carry an appearance.
                    if let appearances = image["appearances"] as? [[String: Any]], !appearances.isEmpty { continue }
                    let idiom = (image["idiom"] as? String ?? "").lowercased()
                    let platform = (image["platform"] as? String ?? "").lowercased()
                    let preference = idiom == "universal" || idiom == "iphone" || idiom == "ios" || platform == "ios"
                        ? 2 : idiom == "mac" ? 1 : 0
                    let rank = (preference, pixels(image))
                    if best == nil || rank > best!.rank { best = (rank, name) }
                }
                if let best { return (set as NSString).appendingPathComponent(best.name) }
            }
            // No usable manifest: the largest PNG.
            let pngs = ((try? fileManager.contentsOfDirectory(atPath: set)) ?? [])
                .filter { $0.lowercased().hasSuffix(".png") }
                .map { (set as NSString).appendingPathComponent($0) }
            return pngs.max { size(of: $0, fileManager) < size(of: $1, fileManager) }
        }

        /// `size` × `scale` (`"60x60"`, `"3x"`); unknown sizes rank last.
        static func pixels(_ image: [String: Any]) -> Double {
            let size = (image["size"] as? String)?.split(separator: "x").first.flatMap { Double($0) } ?? 0
            let scale = (image["scale"] as? String).flatMap { Double($0.dropLast()) } ?? 1
            return size * scale
        }

        private static func size(of path: String, _ fileManager: FileManager) -> Int {
            (try? fileManager.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
        }
    }
}
