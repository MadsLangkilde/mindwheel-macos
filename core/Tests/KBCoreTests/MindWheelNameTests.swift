import Foundation
import Testing
@testable import KBCore

struct MindWheelNameTests {
    @Test func suggestsTheOwnersFirstName() {
        #expect(MindWheelName.suggested(owner: "Anna Berg", machine: "Studio") == "Anna's MindWheel")
        #expect(MindWheelName.suggested(owner: "Mads Langkilde", machine: "Studio") == "Mads' MindWheel")
        #expect(MindWheelName.suggested(owner: "  ", machine: "Studio Mac") == "Studio Mac")
        #expect(MindWheelName.suggested(owner: "", machine: " ") == "MindWheel")
    }

    @Test func theOwnersNameWinsOverTheSuggestion() {
        #expect(MindWheelName.resolved(custom: "  Acme   build server ", owner: "Anna", machine: "m") == "Acme build server")
        #expect(MindWheelName.resolved(custom: " ", owner: "Anna", machine: "m") == "Anna's MindWheel")
        #expect(MindWheelName.resolved(custom: nil, owner: "Anna", machine: "m") == "Anna's MindWheel")
    }

    @Test func aLongNameIsCut() {
        let long = String(repeating: "a", count: 100)
        #expect(MindWheelName.cleaned(long)?.count == MindWheelName.maxLength)
    }

    @Test func olderMindWheelsWithoutATitleShowTheirComputer() {
        #expect(MindWheelName.shown(title: nil, name: "Anna's MacBook") == "Anna's MacBook")
        #expect(MindWheelName.shown(title: "", name: "Anna's MacBook") == "Anna's MacBook")
        #expect(MindWheelName.shown(title: "Team build", name: "Anna's MacBook") == "Team build")
    }

    @Test func linksKeepTheTitleTheyWereFoundWith() {
        let invite = MindWheelLink.parse(invite: "mindwheel://join?v=1&hosts=a&port=7878&fp=0123456789abcdef00&name=Mac&owner=Anna&title=Team%20build")
        #expect(invite?.title == "Team build")
        #expect(invite?.shownName == "Team build")
        let nearby = MindWheelLink.nearby(service: "Mac", txt: ["fp": "0123456789abcdef00", "owner": "Anna"])
        #expect(nearby?.title == nil)
        #expect(nearby?.shownName == "Mac")
        let merged = invite!.merged(with: nearby!)
        #expect(merged.title == "Team build")
        var renamed = nearby!
        renamed.title = "Renamed"
        #expect(invite!.merged(with: renamed).title == "Renamed")
        let old = try! JSONDecoder().decode(MindWheelLink.self, from: Data(#"{"id":"a","name":"Mac","owner":"","hosts":[],"port":7878,"fingerprint":"ab"}"#.utf8))
        #expect(old.title == nil)
    }
}
