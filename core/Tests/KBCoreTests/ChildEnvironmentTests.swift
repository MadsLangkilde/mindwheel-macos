import Foundation
import Testing
@testable import KBCore

@Suite struct ChildEnvironmentTests {
    @Test func javaStaysOutOfTheDockAndGradleDaemonsStopWhenIdle() {
        let env = ChildEnvironment.prepared(["PATH": "/usr/bin"], dock: true)
        #expect(env["PATH"] == "/usr/bin")
        #expect(env["JAVA_TOOL_OPTIONS"] == "-Dapple.awt.UIElement=true")
        #expect(env["GRADLE_OPTS"] == "-Dorg.gradle.daemon.idletimeout=600000")
    }

    @Test func keepsTheUsersOptionsAndAddsAfterThem() {
        let env = ChildEnvironment.prepared(["JAVA_TOOL_OPTIONS": "-Xss4m", "GRADLE_OPTS": "-Xmx64m \"-Xdock:name=Gradle\""], dock: true)
        #expect(env["JAVA_TOOL_OPTIONS"] == "-Xss4m -Dapple.awt.UIElement=true")
        #expect(env["GRADLE_OPTS"] == "-Xmx64m \"-Xdock:name=Gradle\" -Dorg.gradle.daemon.idletimeout=600000")
    }

    @Test func whatTheUserSetThemselvesWins() {
        let mine = ["JAVA_TOOL_OPTIONS": "-Dapple.awt.UIElement=false", "GRADLE_OPTS": "-Dorg.gradle.daemon.idletimeout=60000"]
        #expect(ChildEnvironment.prepared(mine, dock: true) == mine)
    }

    @Test func blankOptionsAreReplacedAndPreparingTwiceChangesNothing() {
        let once = ChildEnvironment.prepared(["JAVA_TOOL_OPTIONS": "  ", "GRADLE_OPTS": ""], dock: true)
        #expect(once["JAVA_TOOL_OPTIONS"] == "-Dapple.awt.UIElement=true")
        #expect(ChildEnvironment.prepared(once, dock: true) == once)
    }

    @Test func withoutADockJavaIsLeftAlone() {
        let env = ChildEnvironment.prepared(["JAVA_TOOL_OPTIONS": "-Xss4m"], dock: false)
        #expect(env["JAVA_TOOL_OPTIONS"] == "-Xss4m")
        #expect(env["GRADLE_OPTS"] == "-Dorg.gradle.daemon.idletimeout=600000")
    }
}
