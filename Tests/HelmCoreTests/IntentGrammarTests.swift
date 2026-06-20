// Tests/HelmCoreTests/IntentGrammarTests.swift
import XCTest
@testable import HelmCore

final class IntentGrammarTests: XCTestCase {
    func p(_ s: String) -> VoiceIntent { IntentGrammar.parse(s) }

    func testNewSpace() {
        XCTAssertEqual(p("new space called Banking"), .app(.newSpace(name: "Banking")))
        XCTAssertEqual(p("create a space named Personal Stuff"), .app(.newSpace(name: "Personal Stuff")))
    }
    func testAddProject() {
        XCTAssertEqual(p("add project /Users/me/api"), .app(.addProject(path: "/Users/me/api")))
    }
    func testNavigation() {
        XCTAssertEqual(p("open dashboard"), .app(.openDashboard))
        XCTAssertEqual(p("go to the dashboard"), .app(.openDashboard))
        XCTAssertEqual(p("chat with oscar"), .app(.openOscar))
        XCTAssertEqual(p("open oscar"), .app(.openOscar))
        XCTAssertEqual(p("open project helm"), .app(.openProject(name: "helm")))
        XCTAssertEqual(p("open space banking"), .app(.openSpace(name: "banking")))
        XCTAssertEqual(p("new session"), .app(.startSession))
    }
    func testReadingControls() {
        XCTAssertEqual(p("stop reading"), .app(.stopReading))
        XCTAssertEqual(p("be quiet"), .app(.stopReading))
        XCTAssertEqual(p("read that again"), .app(.repeatLast))
    }
    func testAnswers() {
        XCTAssertEqual(p("yes"), .answer(.yes))
        XCTAssertEqual(p("approve"), .answer(.yes))
        XCTAssertEqual(p("no"), .answer(.no))
        XCTAssertEqual(p("option 2"), .answer(.option(2)))
        XCTAssertEqual(p("number three"), .answer(.option(3)))
        XCTAssertEqual(p("cancel"), .answer(.cancel))
    }
    func testExplicitPrompt() {
        XCTAssertEqual(p("tell claude to add a login form"), .prompt("add a login form"))
        XCTAssertEqual(p("ask claude what files changed"), .prompt("what files changed"))
    }
    func testWakePrefixStripped() {
        XCTAssertEqual(p("hey helm open dashboard"), .app(.openDashboard))
    }
    func testFreeTextIsPrompt() {
        XCTAssertEqual(p("refactor the parser into smaller functions"),
                       .prompt("refactor the parser into smaller functions"))
    }
    func testEmpty() {
        XCTAssertEqual(p("   "), .none)
    }
}
