import Foundation
import Testing
@testable import DuelFantasy

/// Air Force went 0-for-1 passing at NIU (Oct 10 2026): its receiving block
/// had labels but no totals and no rows. That must count as a complete box,
/// or every CFB Best Ball league's week stops updating.
@Suite struct FootballBoxCompletenessTests {
    private func team(_ abbr: String, receivingEmpty: Bool) -> [String: Any] {
        func group(_ name: String, _ labels: [String], _ totals: [String], _ rows: [[String]]) -> [String: Any] {
            ["name": name, "labels": labels, "totals": totals,
             "athletes": rows.map { ["athlete": ["id": "1"], "stats": $0] }]
        }
        return ["team": ["abbreviation": abbr], "statistics": [
            group("passing", ["C/ATT", "YDS"], receivingEmpty ? ["0/1", "0"] : ["10/20", "150"],
                  [receivingEmpty ? ["0/1", "0"] : ["10/20", "150"]]),
            group("rushing", ["CAR", "YDS"], ["30", "200"], [["30", "200"]]),
            receivingEmpty ? group("receiving", ["REC", "YDS"], [], [])
                           : group("receiving", ["REC", "YDS"], ["10", "150"], [["10", "150"]]),
        ]]
    }

    private func payload(_ teams: [[String: Any]]) -> [String: Any] {
        ["header": ["competitions": [["status": ["type": ["state": "post"]]]]],
         "boxscore": ["players": teams]]
    }

    @Test func zeroCompletionTeamIsStillComplete() {
        let box = payload([team("AFA", receivingEmpty: true), team("NIU", receivingEmpty: false)])
        #expect(footballFinalBoxScoreIsComplete(box, allowExtraAthleteRows: true))
    }

    @Test func missingRowsStillFail() {
        var niu = team("NIU", receivingEmpty: false)
        var groups = niu["statistics"] as! [[String: Any]]
        groups[2]["athletes"] = [] as [[String: Any]]   // totals say 10 REC, no rows
        niu["statistics"] = groups
        #expect(!footballFinalBoxScoreIsComplete(payload([team("AFA", receivingEmpty: true), niu]), allowExtraAthleteRows: true))
    }
}
