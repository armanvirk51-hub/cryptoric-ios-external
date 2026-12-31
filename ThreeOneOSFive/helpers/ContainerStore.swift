import Foundation
import Darwin
import UIKit

// MARK: - Models

struct InstalledApp: Identifiable, Hashable {
    let bundleID: String
    let name: String
    let containerPath: String
    let version: String
    let icon: UIImage?

    var id: String { bundleID }
    var displayName: String {
        AppDisplayNamePolicy.resolve(bundleID: bundleID, candidates: [name])
    }

    static func == (lhs: InstalledApp, rhs: InstalledApp) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

struct FileEntry: Identifiable, Hashable {
    let name: String
    let path: String
    let isDirectory: Bool
    let size: Int64

    var id: String { path }
    var sizeText: String {
        if isDirectory { return "—" }
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }
}

// MARK: - Store

enum ContainerStore {
    static let appDataRoot = "/var/mobile/Containers/Data/Application"
    static let systemDataRoot = "/var/mobile/Containers/Data/System"
    private static var shouldUseBadQuery: Bool {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26
    }
    private static let applicationBundleRoots: [(path: String, nested: Bool)] = [
        ("/var/containers/Bundle/Application", true),
        ("/Applications", false),
        ("/System/Applications", false)
    ]
    static let researchAppIdentifiers = [
        "com.apple.mobilesafari", "com.apple.mobilenotes", "com.apple.Maps",
        "com.apple.facetime", "com.apple.iBooks", "com.apple.podcasts",
        "com.apple.PosterBoard", "com.apple.mobilemail", "com.apple.weather",
        "com.apple.camera", "com.apple.Health", "com.apple.Fitness",
        "com.apple.tips", "com.apple.Passbook", "com.apple.reminders",
        "com.apple.stocks", "com.apple.news", "com.apple.Home", "com.apple.tv",
        "com.apple.shortcuts", "com.apple.freeform", "com.apple.calculator",
        "com.apple.MobileSMS", "com.apple.InCallService", "com.apple.Preferences",
        "com.apple.springboard", "com.apple.Photos", "com.apple.AppStore",
        "com.apple.Music", "com.apple.Bridge", "com.apple.Clock",
        "com.apple.VoiceMemos", "com.apple.Translate", "com.apple.measure",
        "com.apple.compass", "com.apple.Magnifier", "com.apple.DocumentsApp"
    ]

    static var lastResolveDiagnostic: String = ""

    static func resolveAppContainerPath(bundleID: String) -> String? {
        guard (try? PatchPathValidator.canonicalBundleIdentifier(bundleID)) == bundleID else {
            lastResolveDiagnostic = "invalid bundleID \(bundleID)"
            return nil
        }
        var lookupError: NSString?
        if let path = MCMActivateContainerPath(2, bundleID, false, &lookupError),
           isApplicationContainerPath(path) {
            log("patch: MHA-C2 resolved \(bundleID)")
            lastResolveDiagnostic = "ok"
            return path
        }
        let detail = lookupError.map(String.init) ?? "unavailable"
        let hostID = Bundle.main.bundleIdentifier ?? "unknown"
        lastResolveDiagnostic = "host=\(hostID) mcm=\(detail)"
        log("patch: MHA-C2 could not resolve \(bundleID), host=\(hostID), detail=\(detail)")

        // Instant fallback for Free Fire variations — covers all known bundle IDs across
        // App Store regions, TestFlight, and alternate publisher accounts:
        let fallbackCandidates: [String]
        if bundleID == "com.dts.freefireth" || bundleID == "com.dts.freefire" || bundleID == "com.garena.game.ff" {
            fallbackCandidates = [
                "com.dts.freefireth", "com.dts.freefire", "com.garena.game.ff"
            ]
        } else if bundleID.contains("freefireind")
            || bundleID.contains("freefirein") || bundleID == "com.garena.game.ffi" {
            fallbackCandidates = [
                "com.dts.freefireind", "com.garena.game.ffi",
                "com.dts.freefirein", "com.dts.freefiremax.in", "com.garena.game.ffin"
            ]
        } else if bundleID.contains("freefiremax") || bundleID == "com.garena.game.ffm" {
            fallbackCandidates = [
                "com.dts.freefiremax", "com.garena.game.ffm",
                "com.dts.freefirethmax", "com.dts.freefiremaxin"
            ]
        } else {
            fallbackCandidates = []
        }

        for altID in fallbackCandidates where altID != bundleID {
            var altError: NSString?
            if let path = MCMActivateContainerPath(2, altID, false, &altError),
               isApplicationContainerPath(path) {
                log("patch: MHA-C2 resolved fallback candidate \(altID) for \(bundleID)")
                return path
            }
        }

        // Fast discovery from installed apps list via LaunchServices / MobileInstallation
        let installed = installedAppInfo() as? [String: [String: Any]] ?? [:]
        for (installedID, info) in installed {
            let lower = installedID.lowercased()
            let name = (info["name"] as? String ?? "").lowercased()
            let matches: Bool
            if bundleID == "com.dts.freefireth" || bundleID == "com.dts.freefire" || bundleID == "com.garena.game.ff" {
                matches = (lower.contains("freefireth") || lower == "com.dts.freefire" || lower == "com.garena.game.ff"
                           || (name.contains("free fire") && !name.contains("max") && !name.contains("india")))
                    && !lower.contains("max") && !lower.contains("ind")
            } else if bundleID.contains("max") {
                matches = lower.contains("freefiremax") || lower.contains("ffm") || name.contains("free fire max")
            } else {
                matches = (lower.contains("freefireind") || lower.contains("freefirein") || lower.contains("ffi")
                           || name.contains("free fire india"))
                    && !lower.contains("max") && !name.contains("max")
            }
            if matches {
                if let directContainer = info["container"] as? String,
                   !directContainer.isEmpty,
                   isApplicationContainerPath(directContainer) {
                    log("patch: resolved direct container via installed apps list: \(installedID) -> \(directContainer)")
                    return directContainer
                }
                var actError: NSString?
                if let path = MCMActivateContainerPath(2, installedID, false, &actError),
                   isApplicationContainerPath(path) {
                    log("patch: resolved via MCM for discovered app: \(installedID) -> \(path)")
                    return path
                }
            }
        }

        // Fallback for iOS builds where MCM refuses to hand out sandbox
        // tokens (e.g. iOS 18.1.x): scan the app-data root with the inode
        // walk and read each container's MCM metadata plist directly. The
        // raw reads only succeed when the sandbox escape is active.
        if let scanned = resolveAppContainerPathByMetadataScan(bundleID: bundleID) {
            log("patch: filesystem metadata scan resolved \(bundleID)")
            return scanned
        }

        // Final fallback: reuse the exact app-bundle + filesystem inference
        // pipeline that powers the Files tab on iOS 26+/27.2.
        let isNormalFF = (bundleID == "com.dts.freefireth" || bundleID == "com.dts.freefire" || bundleID == "com.garena.game.ff")
        let bundleMetadata = applicationBundleMetadataCatalog()
        for (metaID, meta) in bundleMetadata {
            let ml = metaID.lowercased()
            let mn = meta.displayName.lowercased()
            let isMatch: Bool
            if isNormalFF {
                isMatch = (ml.contains("freefire") && !ml.contains("max") && !ml.contains("ind"))
                    || (mn.contains("free fire") && !mn.contains("max") && !mn.contains("india"))
            } else if bundleID.contains("max") {
                isMatch = ml.contains("freefiremax") || ml.contains("ffm") || mn.contains("free fire max")
            } else {
                isMatch = ml == bundleID.lowercased()
            }
            if isMatch {
                var actError: NSString?
                if let path = MCMActivateContainerPath(2, metaID, false, &actError),
                   isApplicationContainerPath(path) {
                    log("patch: bundle-catalog MCM resolved \(metaID) -> \(path)")
                    return path
                }
            }
        }

        let filesystemApps = containersFromFilesystem()
        let lsIDs = Set(launchServicesStoreIdentifiers())
        let inferredApps = inferUnidentifiedApps(
            in: filesystemApps,
            knownApps: [],
            launchServicesIdentifiers: lsIDs
        )
        for app in inferredApps {
            let al = app.bundleID.lowercased()
            let an = app.name.lowercased()
            let isMatch: Bool
            if isNormalFF {
                isMatch = (al.contains("freefire") && !al.contains("max") && !al.contains("ind"))
                    || (an.contains("free fire") && !an.contains("max") && !an.contains("india"))
            } else if bundleID.contains("max") {
                isMatch = al.contains("freefiremax") || al.contains("ffm") || an.contains("free fire max")
            } else {
                isMatch = al == bundleID.lowercased()
            }
            if isMatch && !app.containerPath.isEmpty {
                log("patch: Files-tab inference resolved \(app.bundleID) -> \(app.containerPath)")
                return app.containerPath
            }
        }
        return nil
    }

    static func resolveAppContainerPathByMetadataScan(bundleID: String) -> String? {
        // Try all candidate bundle IDs for Free Fire variants
        let allCandidates: [String]
        let lower = bundleID.lowercased()
        if lower == "com.dts.freefireth" || lower == "com.dts.freefire" || lower == "com.garena.game.ff" {
            allCandidates = [bundleID, "com.dts.freefireth", "com.dts.freefire", "com.garena.game.ff"]
        } else if lower.contains("freefireind")
            || lower.contains("freefirein") || bundleID == "com.garena.game.ffi" {
            allCandidates = [bundleID, "com.dts.freefireind", "com.garena.game.ffi",
                             "com.dts.freefirein", "com.dts.freefiremax.in", "com.garena.game.ffin"]
        } else if lower.contains("freefiremax") || bundleID == "com.garena.game.ffm" {
            allCandidates = [bundleID, "com.dts.freefiremax", "com.garena.game.ffm",
                             "com.dts.freefirethmax", "com.dts.freefiremaxin"]
        } else {
            allCandidates = [bundleID]
        }
        let candidateSet = Set(allCandidates)

        // Try multiple container root paths — iOS 26+ may use alternate paths
        let containerRoots = [
            appDataRoot,                                    // /var/mobile/Containers/Data/Application
            "/var/containers/Data/Application",            // alternate iOS 26+ path
            "/private/var/mobile/Containers/Data/Application",
            "/private/var/containers/Data/Application"
        ]

        let isNormalFF = (lower == "com.dts.freefireth" || lower == "com.dts.freefire" || lower == "com.garena.game.ff")

        for root in containerRoots {
            // Try traversal grant first (iOS 26+/27+), then plain enumerate
            let grantedDirs = enumerateDirectoriesWithTraversalGrant(path: root)
            let dirs = grantedDirs.isEmpty ? enumerateDirectories(path: root) : grantedDirs
            guard !dirs.isEmpty else { continue }

            for dir in dirs {
                guard UUID(uuidString: (dir as NSString).lastPathComponent) != nil else { continue }
                let access = grantDirectoryOrContainerAccess(dir)
                defer {
                    if access.handle >= 0 { bad_query_release(access.handle) }
                }

                var matchedID: String? = nil
                if let metadata = readContainerMetadata(containerPath: dir) {
                    let metaLower = metadata.bundleID.lowercased()
                    let nameLower = metadata.displayName.lowercased()
                    if candidateSet.contains(metadata.bundleID) {
                        matchedID = metadata.bundleID
                    } else if isNormalFF
                                && ((metaLower.contains("freefire") && !metaLower.contains("max") && !metaLower.contains("ind"))
                                    || (nameLower.contains("free fire") && !nameLower.contains("max") && !nameLower.contains("india"))) {
                        matchedID = metadata.bundleID
                    }
                }

                if matchedID == nil {
                    // Fallback when MCM metadata plist is unavailable on iOS 26+/27+:
                    // inspect Saved Application State and Preferences just like Files tab.
                    let fm = FileManager.default
                    let libraryPath = (dir as NSString).appendingPathComponent("Library")
                    let savedStatePath = (libraryPath as NSString).appendingPathComponent("Saved Application State")
                    let preferencesPath = (libraryPath as NSString).appendingPathComponent("Preferences")
                    let savedStates = (try? fm.contentsOfDirectory(atPath: savedStatePath)) ?? []
                    let preferences = (try? fm.contentsOfDirectory(atPath: preferencesPath)) ?? []
                    let inferred = ContainerBundleCandidateResolver.candidates(
                        savedStateNames: savedStates,
                        preferenceFileNames: preferences
                    )
                    if let hit = inferred.first(where: { cand in
                        let cl = cand.lowercased()
                        if candidateSet.contains(cand) { return true }
                        return isNormalFF && cl.contains("freefire") && !cl.contains("max") && !cl.contains("ind")
                    }) {
                        matchedID = hit
                    } else if isNormalFF {
                        let contentCache = (dir as NSString).appendingPathComponent("Documents/contentcache")
                        let cacheSubdirs = (try? fm.contentsOfDirectory(atPath: contentCache)) ?? []
                        let hasFFCache = cacheSubdirs.contains {
                            let l = $0.lowercased()
                            return l == "optional" || l == "compulsory"
                        }
                        if hasFFCache {
                            let allNames = (savedStates + preferences).joined(separator: " ").lowercased()
                            if !allNames.contains("freefiremax") && !allNames.contains("freefireind") {
                                matchedID = bundleID
                            }
                        }
                    }
                }

                guard let resolvedID = matchedID else { continue }
                let canonical = ContainerDiscoveryMerger.canonicalPath(dir)
                guard isApplicationContainerPath(canonical) else {
                    // Accept if it looks like any containers/data/application path
                    let lc = canonical.lowercased()
                    if lc.contains("/containers/data/application/") || lc.contains("/data/application/") {
                        log("patch: metadata scan resolved (alt root) \(resolvedID) -> \(canonical)")
                        return canonical
                    }
                    continue
                }
                log("patch: metadata scan resolved \(resolvedID) -> \(canonical)")
                return canonical
            }
        }
        return nil
    }

    // MARK: Primary — MobileInstallation / LSApplicationWorkspace

    static func installedAppsFromAPI() -> [InstalledApp] {
        let raw = installedAppInfo() as? [String: [String: Any]] ?? [:]
        var apps: [InstalledApp] = []
        var missingContainer = 0
        for (bundleID, info) in raw {
            var containerPath = info["container"] as? String ?? ""
            if containerPath.isEmpty {
                var lookupError: NSString?
                if let resolved = MCMActivateContainerPath(2, bundleID, false, &lookupError),
                   isApplicationContainerPath(resolved) {
                    containerPath = resolved
                } else {
                    missingContainer += 1
                }
            }
            // Skip entries we cannot browse — empty path is dropped by mergers anyway.
            guard !containerPath.isEmpty else { continue }
            apps.append(InstalledApp(
                bundleID: bundleID,
                name: info["name"] as? String ?? "",
                containerPath: containerPath,
                version: info["version"] as? String ?? "",
                icon: info["icon"] as? UIImage
            ))
        }
        log("browser: LS/API apps=\(apps.count) raw=\(raw.count) missingContainer=\(missingContainer)")
        return apps
    }

    static func applicationBundleMetadataCatalog() -> [String: ApplicationBundleMetadata] {
        var catalog: [String: ApplicationBundleMetadata] = [:]
        for root in applicationBundleRoots {
            for metadata in applicationBundleMetadata(at: root.path, nested: root.nested) {
                catalog[metadata.bundleID] = metadata
            }
        }
        log("browser: app-bundle metadata resolved \(catalog.count) names")
        return catalog
    }

    static func applyingBundleMetadata(
        to apps: [InstalledApp],
        catalog: [String: ApplicationBundleMetadata]
    ) -> [InstalledApp] {
        apps.map { app in
            guard let metadata = catalog[app.bundleID] else { return app }
            return InstalledApp(
                bundleID: app.bundleID,
                name: AppDisplayNamePolicy.resolve(
                    bundleID: app.bundleID,
                    candidates: [metadata.displayName, app.name]
                ),
                containerPath: app.containerPath,
                version: app.version.isEmpty ? metadata.version : app.version,
                icon: app.icon
            )
        }
    }

    static func dynamicAppIdentifiers() -> [String] {
        var enumerationError: NSString?
        let identifiers = MCMEnumerateIdentifiersForClass(2, 1_024, &enumerationError)
        let enumerationDetail = enumerationError.map { String($0) } ?? "none"
        log("browser: MCM class-2 identifiers=\(identifiers.count) detail=\(enumerationDetail)")
        return identifiers
    }

    static func installedAppsFromMCM(
        identifiers: [String]? = nil,
        bundleMetadata: [String: ApplicationBundleMetadata] = [:]
    ) -> [InstalledApp] {
        let identifiers = identifiers ?? dynamicAppIdentifiers()

        var apps: [InstalledApp] = []
        for (index, bundleID) in identifiers.enumerated() {
            var lookupError: NSString?
            guard let containerPath = MCMActivateContainerPath(2, bundleID, false, &lookupError) else {
                let lookupDetail = lookupError.map { String($0) } ?? "no path"
                if index < 3 { log("mcm[\(index)]: \(bundleID) -> \(lookupDetail)") }
                continue
            }
            if index < 3 { log("mcm[\(index)]: \(bundleID) -> \(containerPath)") }

            let rawInfo = appInfoForBundleID(bundleID) as? [String: Any] ?? [:]
            let metadata = bundleMetadata[bundleID]
            apps.append(InstalledApp(
                bundleID: bundleID,
                name: AppDisplayNamePolicy.resolve(
                    bundleID: bundleID,
                    candidates: [metadata?.displayName, rawInfo["name"] as? String]
                ),
                containerPath: containerPath,
                version: rawInfo["version"] as? String ?? metadata?.version ?? "",
                icon: rawInfo["icon"] as? UIImage
            ))
        }
        log("browser: MCM resolved \(apps.count)/\(identifiers.count) app paths")
        return apps
    }

    // MARK: LaunchServices store discovery

    static func installedAppsFromMHACandidates(
        identifiers: [String],
        bundleMetadata: [String: ApplicationBundleMetadata] = [:],
        progress: (([InstalledApp]) -> Void)? = nil
    ) -> [InstalledApp] {
        guard !identifiers.isEmpty else {
            log("browser: MHA catalog returned no bundle candidates")
            return []
        }

        var apps: [InstalledApp] = []
        for (index, bundleID) in identifiers.enumerated() {
            var lookupError: NSString?
            guard let containerPath = MCMActivateContainerPath(
                2,
                bundleID,
                false,
                &lookupError
            ),
                  isApplicationContainerPath(containerPath) else {
                if index < 3 {
                    let detail = lookupError.map { String($0) } ?? "invalid app-data path"
                    log("mha-candidate[\(index)]: \(bundleID) -> \(detail)")
                }
                continue
            }

            let rawInfo = appInfoForBundleID(bundleID) as? [String: Any] ?? [:]
            let metadata = bundleMetadata[bundleID]
            apps.append(InstalledApp(
                bundleID: bundleID,
                name: AppDisplayNamePolicy.resolve(
                    bundleID: bundleID,
                    candidates: [metadata?.displayName, rawInfo["name"] as? String]
                ),
                containerPath: containerPath,
                version: rawInfo["version"] as? String ?? metadata?.version ?? "",
                icon: rawInfo["icon"] as? UIImage
            ))
            if apps.count <= 5 {
                log("browser: MHA-C2 resolved \(bundleID) -> \(containerPath)")
            }
            if apps.count.isMultiple(of: 8) {
                progress?(apps)
            }
        }

        progress?(apps)
        log("browser: MHA-C2 resolved \(apps.count)/\(identifiers.count) bundle candidates")
        return apps
    }

    private static func applicationBundleMetadata(
        at rootPath: String,
        nested: Bool
    ) -> [ApplicationBundleMetadata] {
        let handle = grantContainerAccess(rootPath)
        defer {
            if handle >= 0 { bad_query_release(handle) }
        }

        let fileManager = FileManager.default
        guard let rootEntries = try? fileManager.contentsOfDirectory(atPath: rootPath) else {
            log("browser: app-bundle metadata unavailable root=\(rootPath) grant=\(handle)")
            return []
        }

        let bundlePaths: [String]
        if nested {
            bundlePaths = rootEntries.prefix(2_048).flatMap { entry -> [String] in
                guard UUID(uuidString: entry) != nil else { return [] }
                let containerPath = (rootPath as NSString).appendingPathComponent(entry)
                let children = (try? fileManager.contentsOfDirectory(atPath: containerPath)) ?? []
                return children.prefix(16).compactMap { child in
                    guard child.hasSuffix(".app") else { return nil }
                    return (containerPath as NSString).appendingPathComponent(child)
                }
            }
        } else {
            bundlePaths = rootEntries.prefix(2_048).compactMap { entry in
                guard entry.hasSuffix(".app") else { return nil }
                return (rootPath as NSString).appendingPathComponent(entry)
            }
        }

        return bundlePaths.compactMap { bundlePath in
            let infoPath = (bundlePath as NSString).appendingPathComponent("Info.plist")
            let infoSize = (try? fileManager.attributesOfItem(atPath: infoPath)[.size] as? NSNumber)?
                .int64Value ?? 0
            guard infoSize > 0, infoSize <= 2 * 1_024 * 1_024 else { return nil }
            guard let plistData = try? Data(contentsOf: URL(fileURLWithPath: infoPath)) else {
                return nil
            }
            return ApplicationBundleMetadataReader.metadata(
                from: plistData,
                localizedInfo: Bundle(path: bundlePath)?.localizedInfoDictionary
            )
        }
    }

    static func launchServicesStoreIdentifiers() -> [String] {
        var cachePaths: [String] = []
        var seenCachePaths = Set<String>()

        func addCachePath(_ rawPath: String) {
            let path = ContainerDiscoveryMerger.canonicalPath(rawPath)
            guard !path.isEmpty, seenCachePaths.insert(path).inserted else { return }
            cachePaths.append(path)
        }

        var leasedCachePaths = Set<String>()
        var serviceLookupError: NSString?
        if let servicePath = MCMActivateContainerPath(
            10,
            "com.apple.lsd",
            false,
            &serviceLookupError
        ) {
            let cachePath = (servicePath as NSString).appendingPathComponent("Library/Caches")
            addCachePath(cachePath)
            leasedCachePaths.insert(ContainerDiscoveryMerger.canonicalPath(cachePath))
        } else if shouldUseBadQuery {
            let detail = serviceLookupError.map { String($0) } ?? "no path"
            log("browser: MCM com.apple.lsd activation unavailable detail=\(detail)")
        }

        let traversedSystemDirectories = enumerateDirectoriesWithTraversalGrant(path: systemDataRoot)
        let systemDirectories = traversedSystemDirectories.isEmpty
            ? enumerateDirectories(path: systemDataRoot)
            : traversedSystemDirectories
        for directory in systemDirectories {
            // Attempt the raw metadata read even without a traversal grant:
            // it succeeds when the sandbox escape is active, which is the
            // only path left when MCM/bad_query grants are denied.
            guard readContainerMetadata(containerPath: directory)?.bundleID == "com.apple.lsd" else {
                continue
            }
            addCachePath((directory as NSString).appendingPathComponent("Library/Caches"))
        }

        // Older and Simulator layouts keep the same store outside the MCM
        // service-container layout. They are harmless fallbacks on device.
        addCachePath("/var/db/lsd")
        addCachePath("/var/mobile/Library/Caches")

        var identifiers: [String] = []
        var seenIdentifiers = Set<String>()
        let maximumCandidateCount = 65_536

        for cachePath in cachePaths where identifiers.count < maximumCandidateCount {
            let hasLease = leasedCachePaths.contains(
                ContainerDiscoveryMerger.canonicalPath(cachePath)
            )
            let grant: (handle: Int64, granted: Bool)
            if hasLease || !shouldUseBadQuery {
                grant = (-1, true)
            } else {
                grant = grantDirectoryOrContainerAccess(cachePath)
                if !grant.granted {
                    log("browser: LaunchServices traversal grant failed \(cachePath)")
                    continue
                }
            }
            defer {
                if grant.handle >= 0 { bad_query_release(grant.handle) }
            }

            let names = (try? FileManager.default.contentsOfDirectory(atPath: cachePath)) ?? []
            for name in names where identifiers.count < maximumCandidateCount {
                guard name.hasPrefix("com.apple.LaunchServices-"),
                      name.hasSuffix("-v2.csstore") else {
                    continue
                }
                let storePath = (cachePath as NSString).appendingPathComponent(name)
                guard let size = (try? FileManager.default.attributesOfItem(atPath: storePath)[.size]) as? NSNumber,
                      size.uint64Value > 0,
                      size.uint64Value <= 64 * 1_024 * 1_024,
                      let data = try? Data(contentsOf: URL(fileURLWithPath: storePath), options: .mappedIfSafe) else {
                    continue
                }
                let remaining = maximumCandidateCount - identifiers.count
                let extracted = LaunchServicesCandidateExtractor.identifiers(from: data, limit: remaining)
                for identifier in extracted where seenIdentifiers.insert(identifier).inserted {
                    identifiers.append(identifier)
                }
                log("browser: LaunchServices store \(name) bytes=\(data.count) candidates=\(identifiers.count)")
            }
        }

        log("browser: LaunchServices store total candidates=\(identifiers.count)")
        return identifiers
    }

    static func isApplicationContainerPath(_ path: String) -> Bool {
        let canonicalPath = ContainerDiscoveryMerger.canonicalPath(path)
        let lc = canonicalPath.lowercased()
        // Accept any path that contains a containers/data/application segment
        // This covers iOS 15–18 (/var/mobile/Containers/Data/Application),
        // iOS 26+ (/var/containers/Data/Application), and /private/var/... variants.
        let isValidRoot = lc.contains("/containers/data/application/")
            || lc.contains("/data/application/")
        guard isValidRoot else {
            // Final fallback: check original canonical root
            let canonicalRoot = ContainerDiscoveryMerger.canonicalPath(appDataRoot)
            return canonicalPath.hasPrefix(canonicalRoot + "/")
                && UUID(uuidString: (canonicalPath as NSString).lastPathComponent) != nil
        }
        return UUID(uuidString: (canonicalPath as NSString).lastPathComponent) != nil
    }

    // MARK: Filesystem discovery

    static func enumerateDirectories(path: String, maxInode: Int64 = 2_000_000) -> [String] {
        let clean = path.hasSuffix("/") ? String(path.dropLast()) : path
        guard clean.hasPrefix("/") else { return [] }

        if let names = try? FileManager.default.contentsOfDirectory(atPath: clean), !names.isEmpty {
            return names.map { (clean as NSString).appendingPathComponent($0) }
        }

        var pathC = clean.utf8CString.map { Int8($0) }
        guard let result = bad_query_list(&pathC, maxInode) else {
            log("enumerate: NULL for \(clean)")
            return []
        }
        defer { free(result) }
        let list = String(cString: result).components(separatedBy: "\n").filter { !$0.isEmpty }
        if !list.isEmpty {
            log("enumerate: inode fallback for \(clean) -> \(list.count) entries")
        } else {
            log("enumerate: FileManager+inode unavailable for \(clean)")
        }
        return list
    }

    static func enumerateDirectoriesWithTraversalGrant(path: String) -> [String] {
        if !shouldUseBadQuery {
            if let names = try? FileManager.default.contentsOfDirectory(atPath: path), !names.isEmpty {
                return names.map { (path as NSString).appendingPathComponent($0) }
            }
            return enumerateDirectories(path: path)
        }

        let access = grantDirectoryOrContainerAccess(path)
        if access.granted {
            defer {
                if access.handle >= 0 { bad_query_release(access.handle) }
            }
            if let names = try? FileManager.default.contentsOfDirectory(atPath: path), !names.isEmpty {
                return names.map { (path as NSString).appendingPathComponent($0) }
            }
        } else {
            log("browser: root traversal grant failed \(path)")
        }

        return enumerateDirectories(path: path)
    }

    static func readContainerMetadata(containerPath: String) -> ContainerMetadata? {
        let metadataPath = metadataPath(for: containerPath)

        var data: Data?
        if let fd = fopen(metadataPath, "r") {
            var buffer = [UInt8](repeating: 0, count: 65536)
            var bytes: [UInt8] = []
            while true {
                let n = fread(&buffer, 1, buffer.count, fd)
                if n <= 0 { break }
                bytes.append(contentsOf: buffer[0..<n])
            }
            fclose(fd)
            if !bytes.isEmpty { data = Data(bytes) }
        }
        if data == nil { data = try? Data(contentsOf: URL(fileURLWithPath: metadataPath)) }

        guard let validData = data,
              let plist = try? PropertyListSerialization.propertyList(from: validData, options: [], format: nil) as? [String: Any] else {
            return nil
        }

        let bundleID = plist["MCMMetadataIdentifier"] as? String ?? ""
        var displayName = ""
        if let info = plist["MCMMetadataInfo"] as? [String: Any] {
            displayName = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String) ?? ""
        }
        return ContainerMetadata(bundleID: bundleID, displayName: displayName)
    }

    static func metadataPath(for containerPath: String) -> String {
        (containerPath as NSString).appendingPathComponent(
            ".com.apple.mobile_container_manager.metadata.plist"
        )
    }

    static func grantDirectoryOrContainerAccess(_ containerPath: String) -> (handle: Int64, granted: Bool) {
        guard shouldUseBadQuery else { return (-1, true) }
        let clean = containerPath.hasSuffix("/") ? String(containerPath.dropLast()) : containerPath
        var pathC = clean.utf8CString.map { Int8($0) }
        let handle = bad_query(&pathC, true, nil, false)
        if handle >= 0 {
            return (handle, true)
        }
        var vsError: NSString?
        if MCMGrantPathAccess(clean, &vsError) {
            log("grant: VoiceShortcuts/FileProvider granted \(clean)")
            return (-1, true)
        }
        if let vsError {
            log("grant: VoiceShortcuts/FileProvider failed \(clean): \(vsError)")
        }
        return (-1, false)
    }

    static func grantContainerAccess(_ containerPath: String) -> Int64 {
        let access = grantDirectoryOrContainerAccess(containerPath)
        return access.handle
    }

    static func containersFromFilesystem() -> [InstalledApp] {
        var dirs: [String] = []
        for root in [appDataRoot, "/var/containers/Data/Application"] {
            let granted = enumerateDirectoriesWithTraversalGrant(path: root)
            let found = granted.isEmpty ? enumerateDirectories(path: root) : granted
            if !found.isEmpty {
                dirs.append(contentsOf: found)
                log("browser: filesystem root=\(root) enumerated \(found.count) containers")
                break
            }
        }
        let apps = dirs.compactMap { dir -> InstalledApp? in
            let uuid = (dir as NSString).lastPathComponent
            guard UUID(uuidString: uuid) != nil else { return nil }
            let fallback = ContainerIdentityResolver.fallbackIdentity(containerPath: dir)
            return InstalledApp(
                bundleID: fallback.bundleID,
                name: fallback.displayName,
                containerPath: dir,
                version: "",
                icon: nil
            )
        }
        log("browser: filesystem accepted \(apps.count)/\(dirs.count) app containers")
        return apps
    }

    static func inferredApp(
        for fallback: InstalledApp,
        knownAppsByBundleID: [String: InstalledApp],
        launchServicesIdentifiers: Set<String>
    ) -> InstalledApp? {
        guard UUID(uuidString: fallback.bundleID) != nil else { return fallback }

        // Read the MCM metadata plist directly. With the sandbox escape
        // active the raw read succeeds even when every MCM/bad_query grant
        // is denied; without it the read simply fails and we fall through.
        if let metadata = readContainerMetadata(containerPath: fallback.containerPath) {
            let bundleID = metadata.bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
            if ContainerBundleCandidateResolver.isValidBundleIdentifier(bundleID),
               !bundleID.hasPrefix("systemgroup.") {
                let info = appInfoForBundleID(bundleID) as? [String: Any] ?? [:]
                let resolvedName = metadata.displayName.isEmpty
                    ? (info["name"] as? String ?? bundleID)
                    : metadata.displayName
                return InstalledApp(
                    bundleID: bundleID,
                    name: resolvedName,
                    containerPath: fallback.containerPath,
                    version: info["version"] as? String ?? "",
                    icon: info["icon"] as? UIImage
                )
            }
        }

        let handle = grantContainerAccess(fallback.containerPath)
        defer {
            if handle >= 0 { bad_query_release(handle) }
        }

        let libraryPath = (fallback.containerPath as NSString).appendingPathComponent("Library")
        let savedStatePath = (libraryPath as NSString).appendingPathComponent("Saved Application State")
        let preferencesPath = (libraryPath as NSString).appendingPathComponent("Preferences")
        let savedStates = (try? FileManager.default.contentsOfDirectory(atPath: savedStatePath)) ?? []
        let preferences = (try? FileManager.default.contentsOfDirectory(atPath: preferencesPath)) ?? []
        let strongCandidates = ContainerBundleCandidateResolver.candidates(
            savedStateNames: savedStates,
            preferenceFileNames: []
        )
        let candidates = ContainerBundleCandidateResolver.candidates(
            savedStateNames: savedStates,
            preferenceFileNames: preferences
        )

        func resolvedApp(from candidates: [String], source: String) -> InstalledApp? {
            for bundleID in candidates {
                if let known = knownAppsByBundleID[bundleID] {
                    return InstalledApp(
                        bundleID: bundleID,
                        name: known.name,
                        containerPath: fallback.containerPath,
                        version: known.version,
                        icon: known.icon
                    )
                }

                let info = appInfoForBundleID(bundleID) as? [String: Any] ?? [:]
                guard info["found"] as? Bool == true else { continue }
                return InstalledApp(
                    bundleID: bundleID,
                    name: info["name"] as? String ?? bundleID,
                    containerPath: fallback.containerPath,
                    version: info["version"] as? String ?? "",
                    icon: info["icon"] as? UIImage
                )
            }

            guard let bundleID = ContainerBundleCandidateResolver.confirmedCandidate(
                candidates: candidates,
                launchServicesIdentifiers: launchServicesIdentifiers
            ) else {
                return nil
            }
            let uuid = (fallback.containerPath as NSString).lastPathComponent
            log("browser: content+LaunchServices confirmed \(uuid) -> \(bundleID) source=\(source)")
            return InstalledApp(
                bundleID: bundleID,
                name: bundleID,
                containerPath: fallback.containerPath,
                version: "",
                icon: nil
            )
        }

        if let app = resolvedApp(from: candidates, source: "state/preferences") {
            return app
        }
        if let bundleID = strongCandidates.first {
            return InstalledApp(
                bundleID: bundleID,
                name: bundleID,
                containerPath: fallback.containerPath,
                version: "",
                icon: nil
            )
        }

        let artifactPaths = [
            (libraryPath as NSString).appendingPathComponent("SplashBoard/Snapshots"),
            (libraryPath as NSString).appendingPathComponent("Caches/Snapshots"),
            (libraryPath as NSString).appendingPathComponent("Cookies"),
            (libraryPath as NSString).appendingPathComponent("WebKit")
        ]
        let artifactNames = artifactPaths.flatMap {
            (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? []
        }
        let artifactCandidates = ContainerBundleCandidateResolver.candidates(
            savedStateNames: [],
            preferenceFileNames: [],
            artifactNames: artifactNames
        )
        if let app = resolvedApp(from: artifactCandidates, source: "artifacts") {
            return app
        }

        let uuid = (fallback.containerPath as NSString).lastPathComponent
        let preview = (candidates + artifactCandidates).prefix(6).joined(separator: ",")
        log("browser: unresolved \(uuid) metadata=unavailable savedStates=\(savedStates.count) preferences=\(preferences.count) artifacts=\(artifactNames.count) candidates=[\(preview)]")
        return nil
    }

    static func inferUnidentifiedApps(
        in apps: [InstalledApp],
        knownApps: [InstalledApp],
        launchServicesIdentifiers: Set<String> = []
    ) -> [InstalledApp] {
        let knownByBundleID = Dictionary(knownApps.map { ($0.bundleID, $0) }, uniquingKeysWith: { first, _ in first })
        var inferredCount = 0
        let result = apps.enumerated().map { index, app -> InstalledApp in
            guard UUID(uuidString: app.bundleID) != nil,
                  let inferred = autoreleasepool(invoking: {
                      inferredApp(
                        for: app,
                        knownAppsByBundleID: knownByBundleID,
                        launchServicesIdentifiers: launchServicesIdentifiers
                      )
                  }) else {
                return app
            }
            inferredCount += 1
            if inferredCount <= 5 {
                log("browser: inferred \((app.containerPath as NSString).lastPathComponent) -> \(inferred.bundleID)")
            }
            return inferred
        }
        let unresolvedCount = result.filter { UUID(uuidString: $0.bundleID) != nil }.count
        log("browser: inferred identities for \(inferredCount)/\(apps.count) merged containers; unresolved=\(unresolvedCount)")
        return result
    }

    // MARK: File browsing

    static func listFiles(at path: String) -> [FileEntry] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(atPath: path) else {
            log("listFiles: FAILED for \(path) errno=\(errno)")
            return []
        }
        var entries: [FileEntry] = []
        for item in items {
            if item.hasPrefix(".") { continue }
            let full = (path as NSString).appendingPathComponent(item)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: full, isDirectory: &isDir) else { continue }
            let size = isDir.boolValue ? 0 : ((try? fm.attributesOfItem(atPath: full)[.size] as? Int64) ?? 0)
            entries.append(FileEntry(name: item, path: full, isDirectory: isDir.boolValue, size: size))
        }
        return entries.sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    static func readTextFile(at path: String, limit: Int = 200_000) -> String {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            return "Unable to read file."
        }
        let truncated = data.prefix(limit)
        if let text = String(data: truncated, encoding: .utf8) {
            return data.count > limit ? text + "\n… [truncated]" : text
        }
        if let text = String(data: truncated, encoding: .utf16) {
            return data.count > limit ? text + "\n… [truncated]" : text
        }
        return "Binary data (\(data.count) bytes) — not text."
    }
}
