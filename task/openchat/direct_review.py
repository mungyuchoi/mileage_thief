#!/usr/bin/env python3
"""Receive a verified KakaoTalk window snapshot on stdin. Never open KakaoTalk or publish."""
import argparse
import hashlib
import hmac
import json
import os
import secrets
import sqlite3
import sys
import unicodedata
from collections import Counter
from datetime import datetime
from difflib import SequenceMatcher
from pathlib import Path
from zoneinfo import ZoneInfo

import review

ROOM = "♣ 마일리지  캐치 ♣ 여행, 마일리지, 항공사, 소통, 카드, 라운지, 호텔, 상테크"
SCHEMA = """
CREATE TABLE IF NOT EXISTS direct_settings(name TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS direct_events(
  id INTEGER PRIMARY KEY, epoch INTEGER NOT NULL, fingerprint TEXT NOT NULL, stable INTEGER NOT NULL,
  observed_at TEXT NOT NULL, room_time TEXT NOT NULL, photo_state TEXT NOT NULL,
  candidate_id INTEGER UNIQUE REFERENCES candidates(id)
);
CREATE INDEX IF NOT EXISTS direct_event_lookup ON direct_events(epoch,fingerprint);
CREATE TABLE IF NOT EXISTS direct_windows(
  id INTEGER PRIMARY KEY, epoch INTEGER NOT NULL, digest TEXT NOT NULL, event_ids TEXT NOT NULL,
  UNIQUE(epoch,digest)
);
"""
FINISHED = {"ok", "no_text", "visual_hint"}
RETRY_LABELS = {
    "failed":"사진 판독 실패", "deferred":"사진 판독 보류", "retry":"다시 판독할 사진",
    "permission_required":"사진 읽기 권한 필요", "unavailable":"사진 미리보기 사용 불가",
    "room_background":"대화방이 뒤에 있어 사진 판독 보류", "offscreen":"화면 밖 사진 판독 보류",
    "user_intervened":"사용자가 화면을 사용하여 판독 보류",
}



def clean_payload(value):
    if not isinstance(value, dict) or unicodedata.normalize("NFC", str(value.get("room"))) != ROOM:
        raise ValueError("설정된 대화방과 일치하지 않습니다.")
    rows = value.get("rows")
    coverage = value.get("coverage", {})
    if not isinstance(rows, list) or len(rows) > 10000 or not isinstance(coverage, dict):
        raise ValueError("대화 화면 행을 확인하세요.")
    if not rows and (coverage.get("confirmedEmpty") is not True or coverage.get("partial") is True):
        raise ValueError("비어 있는 방을 확인하지 못했습니다.")
    result = []
    for raw in rows:
        if not isinstance(raw, dict) or raw.get("kind") not in {"text", "photo"}:
            raise ValueError("대화 화면 행 형식이 올바르지 않습니다.")
        row = {"kind": raw["kind"]}
        for key, limit in (("text",100000),("ocr",100000),("visual",650),("day",100),("time",100),
                           ("author",1024),("anchor",1024),("photoStatus",64),("photoReason",64)):
            v = raw.get(key, "")
            if not isinstance(v, str) or len(v) > limit:
                raise ValueError("대화 화면 필드 형식이 올바르지 않습니다.")
            row[key] = review.norm(v)
        result.append(row)
    return result, coverage


def row_fingerprint(key, row):
    # A real persistent AX message ID, if available, survives clipping and OCR.
    values = (["id", row["kind"], row["anchor"]] if row["anchor"] else
              ["row", row["kind"], row["author"], row["day"], row["time"], row["text"]])
    packed = json.dumps(values, ensure_ascii=False, separators=(",", ":")).encode()
    return hmac.new(key, packed, hashlib.sha256).hexdigest()


def assign_rows(db, epoch, signatures, digest, rows):
    exact = db.execute("SELECT event_ids FROM direct_windows WHERE epoch=? AND digest=?", (epoch,digest)).fetchone()
    if exact:
        ids = json.loads(exact[0])
        return ids, 0
    assigned = [None] * len(rows)
    unresolved = list(range(len(rows)))
    # Only store local event IDs in snapshots. Match shared subsequences across
    # rolling windows. Identical photos are distinct positions, even in one minute.
    windows = db.execute("SELECT event_ids FROM direct_windows WHERE epoch=? ORDER BY id DESC LIMIT 12", (epoch,))
    pairs = []
    for w in windows:
        ids = json.loads(w[0])
        if not ids:
            continue
        history = []
        for start in range(0,len(ids),400):
            chunk = ids[start:start+400]
            marks = ",".join("?" for _ in chunk)
            data = dict(db.execute("SELECT id,fingerprint FROM direct_events WHERE id IN ("+marks+")", chunk))
            history.extend(data[x] for x in chunk)
        matcher = SequenceMatcher(None, history, signatures, autojunk=(max(len(history),len(rows))>400))
        blocks = [b for b in matcher.get_matching_blocks() if b.size]
        pairs.append((sum(b.size for b in blocks), ids, blocks))
    used = set()
    for _, previous, blocks in sorted(pairs, key=lambda p:p[0], reverse=True):
        for block in blocks:
            for k in range(block.size):
                j = block.b + k
                event = previous[block.a+k]
                if assigned[j] is None and event not in used:
                    assigned[j] = event
                    used.add(event)
    unresolved = [i for i in unresolved if assigned[i] is None]
    ambiguous = 0
    for i in unresolved:
        if rows[i]["anchor"]:
            match = db.execute("SELECT id FROM direct_events WHERE epoch=? AND fingerprint=? AND stable=1 LIMIT 1",
                               (epoch,signatures[i])).fetchone()
            if match and match[0] not in used:
                assigned[i] = match[0]
                used.add(match[0])
    # No global content-only deduplication: a later identical photo can be real.
    # A historical replay with no overlap or ID cannot be positively identified.
    overlap = any(event is not None for event in assigned)
    if not overlap and pairs:
        ambiguous = sum(not row["anchor"] for row in rows)
    else:
        counts = Counter(signatures)
        ambiguous = sum(1 for i in unresolved if not rows[i]["anchor"] and counts[signatures[i]] > 1)
    return assigned, ambiguous


def photo_excerpt(text):
    # Keep dates, fares and conditions together while using the review queue's redactions.
    redacted = review.URL.sub(" [링크] ", text)
    redacted = review.MENTION.sub("[호칭]", review.CONTACT.sub("[개인정보]", redacted))
    if review.PRIVATE_TOKEN.search(redacted):
        return "[민감정보 가능성으로 발췌 생략]"
    return " ".join(redacted.split())[:650]


def material(row, rows, i, photo_state):
    photo = row["kind"] == "photo"
    msg = row["ocr"] if photo else row["text"]
    if photo and photo_state in ("visual_hint", "no_text"):
        msg = ""
    urls = review.URL.findall(msg)
    hosts = sorted(set(filter(None, map(review.public_host, urls))))
    useful = bool(hosts) or bool(review.TOPIC.search(msg) and review.TIP.search(msg) and len(msg)>=12)
    if not photo and not useful:
        return None
    neighbors = []
    indices = range(max(0,i-2), min(i+3,len(rows))) if photo else range(i+1,min(i+3,len(rows)))
    for j in indices:
        other = rows[j]
        if j == i or other["kind"] != "text" or not other["text"]:
            continue
        if row["day"] and other["day"] and row["day"] != other["day"]:
            continue
        if not photo and (not hosts or not row["author"] or row["author"] != other["author"]):
            break
        neighbors.append(review.snippet(other["text"]))
    if photo:
        kind = "사진 팁" if useful else ("사진 주변 대화" if neighbors else "사진 확인")
        if photo_state == "visual_hint":
            excerpt = "사진 분류 단서(기기 추정) · " + photo_excerpt(row["visual"])
        elif photo_state in FINISHED:
            excerpt = photo_excerpt(msg) if msg else "사진 판독 완료 · 읽을 수 있는 글자와 분류 단서 없음"
        else:
            excerpt = RETRY_LABELS[photo_state] + " · 방에 다시 보일 때 재시도"
            if msg:
                excerpt += " · " + photo_excerpt(msg)
        caption = row["text"]
        if caption and not review.MEDIA.fullmatch(caption):
            neighbors.insert(0, "사진 설명 " + review.snippet(caption))
    else:
        kind = "링크" if hosts else "꿀팁"
        excerpt = review.snippet(msg)
    return kind, ", ".join(hosts), excerpt, " / ".join(neighbors), review.recognized_source(urls)


def run(command, path, payload, now=None):
    rows, coverage = clean_payload(payload)
    if command not in ("plan","ingest"):
        raise ValueError("지원하지 않는 명령입니다.")
    os.umask(0o077)
    review.checked_file(path, create=True)
    db = sqlite3.connect(str(path),timeout=30)
    db.row_factory = sqlite3.Row
    try:
        db.executescript(review.SCHEMA + SCHEMA)
        db.execute("BEGIN IMMEDIATE")
        db.execute("INSERT OR IGNORE INTO direct_settings VALUES ('key',?)", (secrets.token_hex(32),))
        db.execute("INSERT OR IGNORE INTO direct_settings VALUES ('epoch','1')")
        settings = dict(db.execute("SELECT name,value FROM direct_settings"))
        epoch = int(settings["epoch"])
        key = bytes.fromhex(settings["key"])
        signatures = [row_fingerprint(key,row) for row in rows]
        digest = hashlib.sha256("".join(signatures).encode()).hexdigest()
        ids, ambiguous = assign_rows(db,epoch,signatures,digest,rows)
        active = {}
        for start in range(0,len(ids),400):
            chunk = [n for n in ids[start:start+400] if n is not None]
            if chunk:
                marks = ",".join("?" for _ in chunk)
                active.update((r["id"],r) for r in db.execute("SELECT * FROM direct_events WHERE id IN ("+marks+")",chunk))
        photos = [i for i,r in enumerate(rows) if r["kind"]=="photo" and
                  (ids[i] is None or active[ids[i]]["photo_state"] not in FINISHED)]
        if command == "plan":
            db.commit()
            return {"photoIndexes":photos}
        now = now or datetime.now(ZoneInfo("Asia/Seoul")).isoformat(timespec="seconds")
        counts = dict(rows=len(rows), newRows=0, candidatesAdded=0, candidatesUpdated=0,
                      photos=sum(r["kind"]=="photo" for r in rows), photosRetryable=0,
                      photosRetryableTotal=0, partial=int(coverage.get("partial") is True),
                      ambiguousRows=ambiguous, confirmedEmpty=int(not rows))
        if not rows:
            if db.execute("SELECT 1 FROM direct_events WHERE epoch=? LIMIT 1", (epoch,)).fetchone():
                epoch += 1
                db.execute("UPDATE direct_settings SET value=? WHERE name='epoch'", (str(epoch),))
        for i,row in enumerate(rows):
            event = active.get(ids[i])
            photo = row["kind"] == "photo"
            mode = row["photoStatus"]
            state = "text"
            if photo:
                if event and event["photo_state"] in FINISHED:
                    state = event["photo_state"]
                elif mode in RETRY_LABELS:
                    reason = row["photoReason"]
                    state = reason if reason in RETRY_LABELS else mode
                elif mode == "visual_hint":
                    state = "visual_hint" if row["visual"] else "no_text"
                elif row["ocr"]:
                    state = "ok"
                elif mode in FINISHED:
                    state = "no_text"
                else:
                    state = "deferred"
                counts["photosRetryable"] += int(state not in FINISHED)
            clock = " ".join(filter(None,(row["day"],row["time"])))
            if event is None:
                event_id = db.execute("""INSERT INTO direct_events(epoch,fingerprint,stable,observed_at,room_time,photo_state)
                                      VALUES (?,?,?,?,?,?)""",(epoch,signatures[i],int(bool(row["anchor"])),now,clock,state)).lastrowid
                ids[i] = event_id
                counts["newRows"] += 1
            else:
                event_id = event["id"]
                db.execute("UPDATE direct_events SET photo_state=? WHERE id=?", (state,event_id))
            content = material(row,rows,i,state)
            if not content:
                continue
            candidate = event["candidate_id"] if event else None
            if candidate is None:
                signed = hmac.digest(key,b"direct-candidate:"+str(event_id).encode(),"sha256")
                candidate = db.execute("""INSERT INTO candidates(signature,occurrence,shared_at,kind,domains,excerpt,context,source_url)
                                       VALUES (?,1,?,?,?,?,?,?)""", (signed,now,*content)).lastrowid
                db.execute("UPDATE direct_events SET candidate_id=? WHERE id=?", (candidate,event_id))
                counts["candidatesAdded"] += 1
            else:
                # Once the photo was read, subsequent scans can enrich its surrounding chat.
                if photo and event["photo_state"] in FINISHED:
                    changed = db.execute("""UPDATE candidates SET context=? WHERE id=? AND status='pending'
                        AND length(context)<length(?)""", (content[3],candidate,content[3]))
                    counts["candidatesUpdated"] += changed.rowcount
                    continue
                updated = db.execute("""UPDATE candidates SET kind=?,domains=?,excerpt=?,context=CASE WHEN length(?)>=length(context)
                  THEN ? ELSE context END,source_url=CASE WHEN ?<>'' THEN ? ELSE source_url END
                  WHERE id=? AND status='pending' AND (kind<>? OR domains<>? OR excerpt<>? OR length(?)>length(context) OR (?<>'' AND source_url<>?))""",
                  (content[0],content[1],content[2],content[3],content[3],content[4],content[4],candidate,
                   content[0],content[1],content[2],content[3],content[4],content[4]))
                counts["candidatesUpdated"] += updated.rowcount
        if rows:
            db.execute("INSERT OR IGNORE INTO direct_windows(epoch,digest,event_ids) VALUES (?,?,?)",
                       (epoch,digest,json.dumps(ids,separators=(",",":"))))
        counts["photosRetryableTotal"] = db.execute("""SELECT COUNT(*) FROM direct_events WHERE epoch=?
            AND photo_state NOT IN ('text','ok','no_text','visual_hint')""",(epoch,)).fetchone()[0]
        db.commit()
        return counts
    finally:
        db.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=["plan","ingest"])
    parser.add_argument("--db",type=Path,default=review.DEFAULT_DB)
    args = parser.parse_args()
    try:
        raw = sys.stdin.buffer.read(32*1024*1024+1)
        if len(raw)>32*1024*1024:
            raise ValueError("한 번에 처리할 수 있는 화면 크기를 초과했습니다.")
        result = run(args.command,args.db.expanduser(),json.loads(raw))
    except (OSError, UnicodeError, ValueError, sqlite3.Error) as e:
        print("로컬 직접 수집 실패: "+str(e), file=sys.stderr)
        return 1
    print(json.dumps(result))
    return 0


if __name__ == "__main__":
    sys.exit(main())
