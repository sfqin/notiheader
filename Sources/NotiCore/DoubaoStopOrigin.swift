import Foundation
import Security

/// Validate live kernel ancestry and signatures. Neither a JSON claim nor a
/// claimed executable name is enough to attest a desktop-originating event.
public enum DoubaoStopOrigin {
    private static let desktop = "/Applications/DoubaoWork.app/Contents/"
    private static let publisher = #"anchor apple generic and certificate leaf[subject.OU] = "96L78H6LMH""#
    private static func signed(_ pid: Int32, _ rule: String) -> Bool {
        var req: SecRequirement?, guest: SecCode?
        let attributes = [kSecGuestAttributePid as String:NSNumber(value:pid)] as CFDictionary
        guard pid > 1, SecRequirementCreateWithString(rule as CFString,[],&req) == errSecSuccess, let req,
              SecCodeCopyGuestWithAttributes(nil,attributes,[],&guest) == errSecSuccess, let guest else { return false }
        return SecCodeCheckValidity(guest,[],req) == errSecSuccess
    }

    /// The installed desktop must be the actual root of the callback ancestry.
    public static func hasDesktopAncestor(_ helperPID: Int32) -> Bool {
        ProcessTree.ancestry(from:helperPID,maxDepth:32).dropFirst().contains { process in
            guard let p = process.path else { return false }
            let path = URL(fileURLWithPath:p).resolvingSymlinksInPath().path
            return path.hasPrefix(desktop) && signed(process.pid,publisher)
        }
    }

    public static func verify(_ helperPID: Int32, fingerprint: String?) -> Bool {
        guard helperPID > 1, let fingerprint,
              fingerprint.range(of:#"^[0-9A-Fa-f]{40}$"#,options:.regularExpression) != nil,
              let p = ProcessTree.path(pid:helperPID),
              URL(fileURLWithPath:p).resolvingSymlinksInPath() == Paths.helperBinary.resolvingSymlinksInPath(),
              signed(helperPID,#"identifier "io.notiheader.app.nh" and certificate leaf = H""# + fingerprint + "\"") else { return false }
        return hasDesktopAncestor(helperPID)
    }
}
