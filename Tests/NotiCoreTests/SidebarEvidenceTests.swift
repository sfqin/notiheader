import Foundation
import Testing
@testable import NotiCore

struct SidebarEvidenceTests {
    let a = "00000001-0000-4000-8000-000000000002"
    let b = "00000001-0000-4000-8000-000000000001"
    @Test func descriptionAndSameLinkIDAreIndependent() {
        let loc = "http://127.0.0.1:59637/c/" + a
        let doc = "http://127.0.0.1:59637/c/" + b + "?project=test"
        #expect(SidebarEvidence.row(.antigravity, role:"AXLink", names:[loc, "QA A"], title:"QA A", rowURL:loc, document:doc, sessionID:a))
        #expect(!SidebarEvidence.row(.antigravity, role:"AXLink", names:["QA A"], title:"QA A", rowURL:doc, document:doc, sessionID:a))
        #expect(!SidebarEvidence.row(.antigravity, role:"AXLink", names:["QA A"], title:"QA A", rowURL:loc.replacingOccurrences(of:"59637",with:"81"), document:doc, sessionID:a))
        #expect(!SidebarEvidence.row(.antigravity, role:"AXButton", names:["QA A"], title:"QA A", rowURL:loc, document:doc, sessionID:a))
    }
    @Test func workbenchButtonOnlyAndActualRoute() {
        let doc = "https://qianwen.com/chat/workbench?taskid=" + b + "&projectid=test"
        #expect(SidebarEvidence.row(.qianwen, role:"AXButton", names:["QA A"], title:"QA A", rowURL:nil, document:doc, sessionID:a, project:"test"))
        #expect(!SidebarEvidence.row(.qianwen, role:"AXStaticText", names:["QA A"], title:"QA A", rowURL:nil, document:doc, sessionID:a, project:"test"))
        #expect(!SidebarEvidence.row(.qianwen, role:"AXButton", names:["QA A…"], title:"QA A", rowURL:nil, document:doc, sessionID:a, project:"test"))
        #expect(!SidebarEvidence.row(.qianwen, role:"AXButton", names:["QA A"], title:"QA A", rowURL:nil, document:"https://other.example/chat/workbench", sessionID:a, project:"test"))
        #expect(SidebarEvidence.currentID(.qianwen, document:doc) == b)
        #expect(SidebarEvidence.currentID(.qianwen, document:doc + "&taskid=" + a) == nil)
    }
    @Test func differentProjectAndAmbiguousScopeAreNeverActionable() {
        let p = "00000000000000000000000000000001"
        let base = "https://qianwen.com/chat/workbench?taskid=" + a
        #expect(SidebarEvidence.hasExpectedProject(.qianwen, document:base + "&projectid=" + p, expected:p))
        #expect(!SidebarEvidence.hasExpectedProject(.qianwen, document:base + "&projectid=other", expected:p))
        #expect(!SidebarEvidence.hasExpectedProject(.qianwen, document:base + "&projectid=" + p + "&projectid=other", expected:p))
        #expect(!SidebarEvidence.hasExpectedProject(.qianwen, document:base + "&projectid=" + p + "#other", expected:p))
        #expect(!SidebarEvidence.hasExpectedProject(.qianwen, document:base, expected:p))
        #expect(!SidebarEvidence.hasExpectedProject(.qianwen, document:base, expected:nil))
    }
    @Test func sameTitleInOtherLocalRecordFailsClosed() {
        #expect(SidebarEvidence.qwenIndexTitle([(a,"QA A"),(b,"QA B")],sessionID:a) == "QA A")
        #expect(SidebarEvidence.qwenIndexTitle([(a,"QA A"),(b,"QA  A")],sessionID:a) == nil)
        #expect(SidebarEvidence.qwenIndexTitle([(a,"QA A"),(a,"QA B")],sessionID:a) == nil)
        #expect(SidebarEvidence.qwenIndexTitle([(a,"QA…")],sessionID:a) == nil)
        let d = "https://qianwen.com/chat/workbench?taskid=" + b + "&projectid=two"
        #expect(!SidebarEvidence.row(.qianwen,role:"AXButton",names:["QA A"],title:"QA A",rowURL:nil,document:d,sessionID:a,project:"one"))
    }
    @Test func qianwenObservedWWWWorkbenchExactHostWithOriginalProjectAndTaskGuards() {
        let p = "00000000000000000000000000000001"
        let q = "?taskid=" + b + "&projectid=" + p
        let url = "https://www.qianwen.com/chat/workbench" + q
        #expect(SidebarEvidence.acceptsDocument(.qianwen, document:url))
        #expect(SidebarEvidence.currentID(.qianwen, document:url) == b)
        #expect(SidebarEvidence.row(.qianwen,role:"AXButton",names:["QA A"],title:"QA A",rowURL:nil,document:url,sessionID:a,project:p))
        #expect(!SidebarEvidence.row(.qianwen,role:"AXButton",names:["QA A"],title:"QA A",rowURL:nil,document:url,sessionID:a,project:"other"))
        #expect(!SidebarEvidence.hasExpectedProject(.qianwen, document:url+"&projectid=other",expected:p))
        #expect(SidebarEvidence.currentID(.qianwen,document:url+"&taskid="+a) == nil)
        for base in ["http://www.qianwen.com", "https://www.qianwen.com.example", "https://extra.qianwen.com", "https://www.qianwen.com:443", "https://person@www.qianwen.com", "www.qianwen.com"] {
            #expect(!SidebarEvidence.acceptsDocument(.qianwen,document:base+"/chat/workbench"+q))
        }
        #expect(!SidebarEvidence.acceptsDocument(.qianwen,document:"https://www.qianwen.com/chat/workbench/"+q))
        #expect(!SidebarEvidence.acceptsDocument(.qianwen,document:"https://www.qianwen.com/other"+q))
    }
    @Test func linksAreEvidenceOnlyAndNeverAmbiguous() {
        let p = "127.0.0.1:59637/c/" + a
        #expect(SidebarEvidence.currentID(.antigravity, document:p) == a)
        for bad in ["http://127.0.0.1.evil:59637/c/" + a, "file:///c/" + a, "http://u@127.0.0.1:59637/c/" + a, "http://127.0.0.1:59637/c/" + a + "/more"] {
            #expect(SidebarEvidence.currentID(.antigravity, document:bad) == nil)
        }
        #expect(SidebarEvidence.currentID(.doubao, document:"chrome://doubaowork-chat/chat/123") == "123")
        #expect(SidebarEvidence.currentID(.doubao, document:"chrome://settings/chat/123") == nil)
    }
}
