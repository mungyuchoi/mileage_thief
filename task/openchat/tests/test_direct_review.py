import argparse
import pathlib
import sqlite3
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
import direct_review as direct
import review
import review_ui


def text(value):
    return {"kind":"text","text":value}


def photo(status="", ocr=""):
    return {"kind":"photo","text":"사진","photoStatus":status,"ocr":ocr,"time":"오전 9:41"}


class DirectTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.path = pathlib.Path(self.temp.name)/"state.sqlite3"

    def scan(self, rows, command="ingest", **coverage):
        return direct.run(command,self.path,{"room":direct.ROOM,"rows":rows,"coverage":coverage},
                          now="2026-12-08T21:55:00+09:00")

    def store(self, sql):
        db=sqlite3.connect(self.path)
        try:
            return db.execute(sql).fetchall()
        finally:
            db.close()

    def test_overlap_and_identical_photos(self):
        a,b,c=text("공항 라운지 이용 확인하세요"),text("공항 라운지 안내"),text("항공정책")
        self.assertEqual(self.scan([a,photo("ok","안내"),b])["newRows"],3)
        self.assertEqual(self.scan([photo(),b,photo(),c],"plan")["photoIndexes"],[2])
        self.assertEqual(self.scan([photo(),b,photo("failed"),c])["newRows"],2)
        self.assertEqual(self.scan([photo(),b,photo(),c],"plan")["photoIndexes"],[2])
        self.assertEqual(self.scan([photo(),b,photo("no_text"),c])["photosRetryableTotal"],0)
        self.assertEqual(self.scan([a,photo(),b],"plan")["photoIndexes"],[])
        self.assertEqual(self.scan([a,photo(),b])["newRows"],0)
        self.assertEqual(len(self.store("SELECT id FROM direct_events WHERE photo_state IN ('ok','no_text')")),2)

    def test_adjacent_duplicate_photos_context_and_approval(self):
        preceding=text("공항 라운지 이용 조건을 정리했습니다")
        rows=[preceding,photo("deferred"),photo("failed")]
        stats=self.scan(rows)
        self.assertEqual(stats["photosRetryableTotal"],2)
        self.assertEqual(self.scan([photo(),photo(),text("다음 안내")],"plan")["photoIndexes"],[0,1])
        call=review_ui.make_callback(self.path)
        first=next(r for r in call({"action":"list","status":"pending"})["items"] if r["kind"]=="사진 주변 대화")
        cid=first["id"]
        self.assertIn("대화 표시 오전 9:41",call({"action":"show","id":cid})["date"])
        call({"action":"approve","id":cid,"title":"운영자가 편집한 팁","body":"항공 출발 전 확인하세요.","source":""})
        before=self.store("SELECT * FROM candidates WHERE status='approved'")
        self.scan([preceding,photo("ok","공항 라운지 이용 조건을 확인하세요."),photo("ok","항공 좌석 예약 시 확인하세요.")])
        self.assertEqual(self.store("SELECT * FROM candidates WHERE status='approved'"),before)
        self.assertEqual(self.scan(rows,"plan")["photoIndexes"],[])
        self.assertEqual(call({"action":"list","status":"pending"})["retryPhotos"],0)

    def test_empty_reset_private_history_and_manual_replay(self):
        review.checked_file(self.path, create=True)
        db=sqlite3.connect(self.path)
        db.executescript(review.SCHEMA)
        db.execute("INSERT INTO settings VALUES ('baseline','2026-01-01')")
        db.execute("INSERT INTO candidates(signature,occurrence,shared_at,kind,domains,excerpt,context,source_url,status,draft) VALUES (X'01',1,'2026-01-01','tip','','기존','','','approved','{}')")
        db.commit();db.close()
        self.assertEqual(self.scan([],confirmedEmpty=True)["confirmedEmpty"],1)
        a=text("항공 발권 시 공식 예약 조건을 확인하세요.")
        self.assertEqual(self.scan([a])["candidatesAdded"],1)
        with self.assertRaises(ValueError):
            self.scan([])
        self.assertEqual(self.scan([a])["candidatesAdded"],0)
        self.assertEqual(self.scan([],confirmedEmpty=True)["confirmedEmpty"],1)
        self.assertEqual(self.scan([a])["candidatesAdded"],1)
        self.assertEqual(self.store("SELECT value FROM settings WHERE name='baseline'"),[("2026-01-01",)])
        self.assertEqual(len(self.store("SELECT id FROM candidates WHERE status='approved'")),1)
        with self.assertRaises(ValueError):
            direct.run("ingest",self.path,{"room":"다른 방","rows":[a]})

    def test_photo_with_non_keyword_context_and_long_ocr_is_reviewable(self):
        note=text("여기 밑에 작은 글씨도 보세요")
        self.scan([{**photo("deferred"), "photoReason":"permission_required"},note])
        call=review_ui.make_callback(self.path)
        report=call({"action":"list","status":"pending"})
        self.assertEqual(report["retryPhotos"],1)
        cid=report["items"][0]["id"]
        card=call({"action":"show","id":cid})
        self.assertIn("권한 필요",card["context"])
        self.assertIn("작은 글씨",card["context"])
        ocr="확인할 정보 "*30 + "운임 8만원 · 12월 15일 출발 · test@example.com"
        self.scan([photo("ok",ocr),note])
        result=call({"action":"show","id":cid})
        self.assertIn("운임 8만원 · 12월 15일", result["context"])
        self.assertNotIn("test@example",result["context"])
        self.assertEqual(result["body"],"")
        self.assertEqual(call({"action":"list","status":"pending"})["retryPhotos"],0)
        self.scan([photo(),note])
        self.assertEqual(call({"action":"show","id":cid})["context"],result["context"])

    def test_unreadable_photo_and_missing_sent_time(self):
        self.assertEqual(self.scan([photo("failed")])["candidatesAdded"],1)
        self.assertEqual(review_ui.make_callback(self.path)({"action":"list","status":"pending"})["retryPhotos"],1)
        r=text("항공 마일리지 정책을 확인하세요. test@example.com")
        self.scan([photo("no_text"),r])
        call=review_ui.make_callback(self.path)
        cid=next(x["id"] for x in call({"action":"list","status":"pending"})["items"] if x["kind"]=="꿀팁")
        row=call({"action":"show","id":cid})
        self.assertIn("대화 표시 정보 없음",row["date"])
        self.assertNotIn("example.com",row["context"])

    def test_visual_hint_is_private_review_material_and_survives_replay(self):
        table = review_ui.make_callback(self.path)
        note = text("어제 보던 곳이 여기에 있어요")
        self.scan([photo("deferred"), note])
        rows = [{**photo("visual_hint"), "visual":"비행기 · 지도 test@example.com"}, note]
        self.assertEqual(self.scan(rows)["photosRetryableTotal"], 0)
        self.assertEqual(self.scan([photo(), note], "plan")["photoIndexes"], [])
        pending = table({"action":"list","status":"pending"})
        self.assertEqual(pending["retryPhotos"], 0)
        cid = pending["items"][0]["id"]
        card = table({"action":"show", "id":cid})
        self.assertIn("사진 분류 단서(기기 추정) · 비행기 · 지도 [개인정보]", card["context"])
        self.assertIn("어제 보던 곳", card["context"])
        self.assertEqual((card["status"], card["title"], card["body"], card["source"]), ("pending", "", "", ""))
        self.scan([photo(), note])
        self.assertEqual(table({"action":"show","id":cid})["context"], card["context"])
        self.scan([photo(), note, {**photo("no_text"), "anchor":"other-photo"}])
        other = next(item for item in table({"action":"list","status":"pending"})["items"] if item["id"] != cid)
        no_text = table({"action":"show","id":other["id"]})
        self.assertIn("읽을 수 있는 글자와 분류 단서 없음", no_text["context"])
        self.assertNotIn("기기 추정", no_text["context"])


if __name__=="__main__":
    unittest.main()
