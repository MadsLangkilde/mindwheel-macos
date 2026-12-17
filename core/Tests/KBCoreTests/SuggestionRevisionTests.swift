import Foundation
import Testing
@testable import KBCore

@Suite struct SuggestionRevisionTests {
    @Test func theReplyIsReadAlsoInAFence() throws {
        let reply = "Here it is:\n```json\n{\"title\": \"Reviews post once\", \"summary\": \"One comment per review.\", \"body\": \"Post the review as one comment.\"}\n```"
        let r = try #require(SuggestionRevision.parse(reply))
        #expect(r == SuggestionRevision(title: "Reviews post once", summary: "One comment per review.", body: "Post the review as one comment.\n"))
        #expect(SuggestionRevision.parse("Sorry, I can't.") == nil)
        #expect(SuggestionRevision.parse(#"{"title": "", "body": "x"}"#) == nil)
    }

    @Test func theRevisionReplacesTitleSummaryAndBodyAndKeepsTheRest() throws {
        let text = "---\ntitle: Old\nsummary: Old summary\nproposed_section: facts\nproposed_by: session:abc\n---\nOld body.\n"
        let r = SuggestionRevision(title: "New", summary: "New summary", body: "New body.\n")
        let id = try #require(EntryID("alpha/inbox/old"))
        let out = r.applied(to: text, id: id, url: URL(fileURLWithPath: "/tmp/old.md"))
        let doc = EntryDocument(id: id, url: URL(fileURLWithPath: "/tmp/old.md"), text: out)
        #expect(doc.title == "New")
        #expect(doc.frontmatter.string("summary") == "New summary")
        #expect(doc.frontmatter.string("proposed_section") == "facts")
        #expect(doc.frontmatter.string("proposed_by") == "session:abc")
        #expect(doc.body.trimmingCharacters(in: .whitespacesAndNewlines) == "New body.")
    }

    @Test func thePromptCarriesTheNote() {
        let p = SuggestionRevision.prompt(section: "fact", title: "T", summary: "S", body: "B", note: "Only on Android")
        #expect(p.contains("My note: Only on Android") && p.contains("Title: T") && p.contains("A fact was proposed"))
    }
}
