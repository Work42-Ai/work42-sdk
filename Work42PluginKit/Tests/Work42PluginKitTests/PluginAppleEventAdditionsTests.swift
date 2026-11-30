import Foundation
import Testing

@testable import Work42PluginKit

@Suite("Apple Event additions and refused targets (SDK 3.7.0, WP-D)")
struct PluginAppleEventAdditionsTests {

    private func roundTrip(_ value: AppleEventValue) throws -> AppleEventValue {
        try JSONDecoder().decode(AppleEventValue.self, from: JSONEncoder().encode(value))
    }

    @Test("each new value survives Codable unchanged")
    func codableRoundTrip() throws {
        let message = AppleEventValue.object(AppleEventObjectSpecifier(desiredClass: "bcke", form: "indx", data: .int(1)))
        let values: [AppleEventValue] = [
            .insertionLocation(AppleEventInsertionLocation(object: .every("trcp", of: message), position: AppleEventInsertionLocation.end)),
            .examined,
            .comparison(AppleEventComparison(op: AppleEventComparison.equals, lhs: .property("meid", of: .examined), rhs: .string("<a@b>"))),
            .logical(AppleEventLogical(op: AppleEventLogical.not, terms: [
                .comparison(AppleEventComparison(op: AppleEventComparison.beginsWith, lhs: .property("subj", of: .examined), rhs: .string("Re:"))),
            ])),
            .list([.examined, .null]),
        ]
        for value in values { #expect(try roundTrip(value) == value) }
    }

    @Test("the helpers build the specifiers AppleScript would: property, every, whose")
    func helpers() {
        #expect(AppleEventValue.property("meid", of: .examined)
                == .object(AppleEventObjectSpecifier(desiredClass: "prop", container: .examined, form: "prop", data: .type("meid"))))
        #expect(AppleEventValue.every("trcp", of: .null)
                == .object(AppleEventObjectSpecifier(desiredClass: "trcp", container: .null, form: "indx", data: .enumerator("all "))))
        let test = AppleEventValue.comparison(AppleEventComparison(op: AppleEventComparison.equals, lhs: .examined, rhs: .int(1)))
        let whose = AppleEventObjectSpecifier.whose("mssg", in: .null, test)
        #expect(whose.form == "test" && whose.desiredClass == "mssg" && whose.data == test)
        // The operator codes are four characters, as the Apple Event Manager reads them.
        for code in [AppleEventComparison.equals, AppleEventComparison.greaterThan, AppleEventComparison.lessThan,
                     AppleEventComparison.greaterThanOrEqual, AppleEventComparison.lessThanOrEqual, AppleEventComparison.beginsWith,
                     AppleEventComparison.endsWith, AppleEventComparison.contains, AppleEventLogical.and, AppleEventLogical.or,
                     AppleEventLogical.not, AppleEventInsertionLocation.end, AppleEventInsertionLocation.beginning,
                     AppleEventInsertionLocation.before, AppleEventInsertionLocation.after] {
            #expect(code.number != nil, "\(code.rawValue)")
        }
    }

    @Test("every refused target is refused whatever its case, and Mail, Calendar and Music are not")
    func refusedTargets() {
        #expect(AppleEventLimits.refusedTargets.count == 14)
        for target in AppleEventLimits.refusedTargets {
            #expect(target == target.lowercased())
            for spelled in [target, target.uppercased()] {
                let request = AppleEventRequest(target: spelled, eventClass: "core", eventID: "getd")
                #expect(AppleEventLimits.refusal(for: request)?.contains(spelled) == true, "\(spelled)")
            }
        }
        for allowed in ["com.apple.mail", "com.apple.iCal", "com.apple.Music", "com.microsoft.Outlook"] {
            #expect(AppleEventLimits.refusal(for: AppleEventRequest(target: allowed, eventClass: "core", eventID: "getd")) == nil)
        }
    }

    @Test("Standard Additions, scripting-component and do-script events are refused to every target")
    func refusedEvents() {
        for (eventClass, eventID) in [("syso", "exec"), ("syso", "beep"), ("ascr", "psbr"), ("misc", "dosc"), ("core", "dosc")] {
            let request = AppleEventRequest(target: "com.apple.mail", eventClass: AppleEventCode(eventClass), eventID: AppleEventCode(eventID))
            #expect(AppleEventLimits.refusal(for: request) != nil, "\(eventClass)/\(eventID)")
        }
        for (eventClass, eventID) in [("core", "getd"), ("core", "crel"), ("misc", "slct"), ("aevt", "odoc")] {
            let request = AppleEventRequest(target: "com.apple.mail", eventClass: AppleEventCode(eventClass), eventID: AppleEventCode(eventID))
            #expect(AppleEventLimits.refusal(for: request) == nil, "\(eventClass)/\(eventID)")
        }
    }
}
