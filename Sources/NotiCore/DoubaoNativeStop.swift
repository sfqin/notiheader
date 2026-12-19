import Foundation
import CryptoKit

/// A narrow, official desktop Stop bridge, activated by installing a private plugin.
public enum DoubaoNativeStop {
    public static let agentID = "doubao"
    public static let event = "doubaoOfficialStopV1"
    public static let message = "豆包工作已结束，请查看结果"

    public static func make(session: String?, turn: String?, timestamp: Date = Date()) -> HookEnvelope? {
        guard let session, session.range(of: #"^[0-9]{8,32}$"#, options: .regularExpression) != nil,
              let turn, turn.range(of: #"^[a-zA-Z0-9_.:-]{1,128}$"#, options: .regularExpression) != nil else { return nil }
        var context = LaunchContext()
        context.officialDoubaoStop = true
        return HookEnvelope(agent: agentID, event: event, kind: .completed, message: message,
                            sessionID: session, payload: .object(["turn_id": .string(turn)]),
                            context: context, timestamp: timestamp)
    }

    /// No raw session or turn ID is persisted in the receipt key.
    public static func key(for envelope: HookEnvelope, now: Date) -> String? {
        let age = now.timeIntervalSince(envelope.timestamp)
        guard envelope.agent == agentID, envelope.event == event, age >= -5, age <= 90,
              let sid = envelope.sessionID,
              let turn = envelope.payload?.string(at: "turn_id"), make(session:sid,turn:turn) != nil else { return nil }
        return SHA256.hash(data: Data((sid + "|" + turn).utf8)).map { String(format:"%02x",$0) }.joined()
    }

    /// Eligibility only. The IPC receiver must verify official desktop provenance
    /// before delivering a Stop. No legacy events (including starts) are allowed
    /// to create alerts or a working indicator, even with no supported bridge.
    public static func acceptsForAlert(_ envelope: HookEnvelope, officialAvailable: Bool, doubaoMuted: Bool) -> Bool {
        if envelope.event == event {
            return envelope.agent == agentID && officialAvailable && !doubaoMuted
        }
        return envelope.agent != agentID
    }
}
