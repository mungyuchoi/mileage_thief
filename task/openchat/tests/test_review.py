import argparse
import csv
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest

CLI = Path(__file__).resolve().parents[1] / "review.py"
ROOM = "테스트방"
A = ("2026-01-01 00:00:00", "가명1", "지난 대화")
B = ("2026-01-01 00:00:01", "가명2", "https://www.koreanair.com/contents/promotion/sample?utm_source=test")
C = ("2026-01-01 00:00:11", "가명2", "대상 노선을 확인하세요")
D = ("2026-01-01 00:02:00", "가명3", "공항 라운지 운영시간을 확인하세요")
E = ("2025-12-31 00:00:00", "가명0", "옛날 좌석 예약 꿀팁을 소개합니다")

class ReviewTest(unittest.TestCase):
    def setUp(self):
        t = TemporaryDirectory()
        self.addCleanup(t.cleanup)
        self.root = Path(t.name)
        self.db = self.root / "state.sqlite3"

    def export(self, rows, room=ROOM):
        path = self.root / f"KakaoTalk_Chat_{room}_2026-01-02-08-00-00.csv"
        with path.open("w", encoding="utf-8-sig", newline="") as f:
            writer = csv.writer(f)
            writer.writerow(("Date", "User", "Message"))
            writer.writerows(rows)
        return str(path)

    def cli(self, *args, succeeds=True):
        p = subprocess.run([sys.executable, str(CLI), "--db", str(self.db), *map(str, args)], capture_output=True, text=True)
        if succeeds:
            self.assertEqual(p.returncode, 0, p.stderr)
            return json.loads(p.stdout)
        self.assertNotEqual(p.returncode, 0)
        return p.stderr

    def test_overlap_partial_overlap_late_context_and_expanded_history(self):
        self.cli("baseline", self.export([A]))
        self.assertEqual(self.cli("ingest", self.export([A,B]))["candidatesAdded"],1)
        self.assertEqual(self.cli("ingest", self.export([B,C,D,D]))["candidatesAdded"],2)
        self.assertEqual(self.cli("ingest", self.export([E,A,B,C,D,D]))["candidatesAdded"],0)
        self.assertEqual(len(self.cli("list")),3)
        self.assertEqual(self.cli("show",1)["context"], C[2])
        self.assertEqual(self.cli("show",1)["source_url"], B[2].split("?")[0])
        self.assertEqual(self.db.stat().st_mode & 0o777, 0o600)
        self.assertNotIn(B[2].encode(),self.db.read_bytes())
        self.assertNotIn(B[1].encode(),self.db.read_bytes())

    def test_wrong_room_and_malformed_snapshot_cannot_partially_import(self):
        self.cli("baseline", self.export([A]))
        self.cli("baseline", self.export([A,B]), succeeds=False)
        self.cli("ingest", self.export([A,B],"옆방"), succeeds=False)
        self.cli("ingest", self.export([A,B,("잘못된 날짜", "봇", "내용")]), succeeds=False)
        self.assertEqual(self.cli("list"),[])
        self.assertEqual(self.cli("ingest", self.export([A,B]))["candidatesAdded"],1)

    def test_exports_only_editor_approved_text_and_can_reject(self):
        self.cli("baseline", self.export([A]))
        self.cli("ingest", self.export([A,D]))
        self.cli("draft",1,succeeds=False)
        self.cli("approve",1,"--title","확인","--body","문의 sample@example.com",succeeds=False)
        self.cli("approve",1,"--title","라운지 운영 시간","--body","탑승 전에 운영 시간을 확인하세요.","--source-url","https://www.example.com/airport")
        expected={"title":"라운지 운영 시간","body":"탑승 전에 운영 시간을 확인하세요.","sourceUrl":"https://www.example.com/airport"}
        self.assertEqual(self.cli("draft",1),expected)
        self.assertEqual(self.cli("list"),[])
        self.cli("reject",1)
        self.cli("draft",1,succeeds=False)

    def test_document_query_tracking_and_sensitive_values(self):
        self.cli("baseline", self.export([A]))
        self.cli("ingest", self.export([A,D]))
        approve = ["approve", 1, "--title", "문서 확인", "--body", "예약번호를 미리 확인하세요. password 입력 안내도 확인하세요."]
        source = "https://www.example.com/view?utm_source=share&articleNo=123&gclid=abc"
        self.cli(*approve, "--source-url", source)
        self.assertEqual(self.cli("draft", 1)["sourceUrl"], "https://www.example.com/view?articleNo=123")
        for url in ("https://open.kakao.com/o/abc", "https://example.com/invite/abc",
                    "https://example.com/?token=secret", "https://user:secret@example.com/"):
            self.cli(*approve, "--source-url", url, succeeds=False)
        self.cli("approve", 1, "--title", "가" * 121, "--body", "내용", succeeds=False)
        for body in ("예약번호 ABC123", "password: test1"):
            self.cli("approve", 1, "--title", "확인", "--body", body, succeeds=False)

    def test_pending_approval_is_atomic_across_reviewers(self):
        sys.path.insert(0, str(CLI.parent))
        import review
        self.cli("baseline", self.export([A]))
        self.cli("ingest", self.export([A,D]))
        def approve(title):
            args = argparse.Namespace(db=self.db, command="approve", id=1, title=title,
                                      body="내용", source_url=None, pending_only=True)
            try:
                review.run(args)
                return title
            except ValueError:
                return None
        with ThreadPoolExecutor(2) as workers:
            accepted = list(filter(None, workers.map(approve, ("검토 하나", "검토 둘"))))
        self.assertEqual(len(accepted), 1)
        self.assertEqual(self.cli("draft", 1)["title"], accepted[0])
        self.cli("reject", 1)
        self.assertEqual(self.cli("show", 1)["status"], "rejected")

if __name__ == "__main__":
    unittest.main()
