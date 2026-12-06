#!/usr/bin/env python3
"""Private, offline KakaoTalk CSV review queue. No network or publishing."""
import argparse
import collections
import csv
from datetime import datetime
import hmac
import ipaddress
import json
import os
from pathlib import Path
import re
import secrets
import sqlite3
import stat
import sys
import unicodedata
from urllib.parse import parse_qsl, unquote, urlencode, urlsplit, urlunsplit

DEFAULT_DB = Path.home() / "Library/Application Support/MileCatchOpenChat/state.sqlite3"
FILE_NAME = re.compile(r"^KakaoTalk_Chat_(.+)_\d{4}-\d{2}-\d{2}-\d{2}-\d{2}-\d{2}\.csv$", re.I)
URL = re.compile(r"""https?://[^\s<>"']+""", re.I)
CONTACT = re.compile(r"[\w.+-]+@[\w.-]+\.[A-Za-z]{2,}|(?:\+?82[- .]?)?0?1[016789][- .]?\d{3,4}[- .]?\d{4}|(?<!\d)(?:\d[- ]?){12,}(?!\d)")
MENTION = re.compile(r"@[^,\s]+(?:\s*/\s*[^\s,]+)?")
TOPIC = re.compile("마일|항공|발권|라운지|좌석|수하물|수화물|상품권|숙박|호텔|포인트|예약|공항")
TIP = re.compile("확인하|참고하|참고해|경유하|가능합|가능해|가능하|예약하|이용하|무료|신청하|주의|정리했|꿀팁|유효기간|보너스 핫픽|차감")
PRIVATE_DOMAINS = {"open.kakao.com", "drive.google.com", "docs.google.com", "forms.gle", "chat.whatsapp.com"}
# Store only recognized public content paths in the private queue. Event endpoints
# whose document identity depends on the query require manual source verification.
PUBLIC_PATHS = {
    "www.koreanair.com": ("/contents/",),
    "www.visakorea.com": ("/ko_kr/visa-offers-and-perks/",),
    "www.shinhancard.com": ("/pconts/html/benefit/event/",),
    "flyasiana.com": ("/C/KR/KO/contents/",),
}
PRIVATE_TOKEN = re.compile(r"(?i)(?:password|비밀번호|인증번호|예약번호|계좌번호|[?&](?:access_token|token|code)=)")
# A discussion may mention reservation numbers or passwords without revealing one.
SENSITIVE_VALUE = re.compile(
    r"(?:(?i:password|passcode)|비밀번호|인증번호|예약번호|계좌번호)\s*[:=：]\s*\S+"
    r"|(?:(?i:password|passcode)|비밀번호|인증번호|예약번호|계좌번호)(?:는|은)?\s+"
    r"(?:[0-9][0-9A-Z-]{2,}|[A-Z0-9]{5,}(?=\s|$|[,.]))",
)
DOCUMENT_KEYS = {
    "id", "no", "seq", "sn", "idx", "boardid", "boardno", "boardseq", "boardtype",
    "articleid", "articleno", "articleseq", "eventid", "eventno", "eventseq",
    "eventindex", "eventidx", "eventserial", "evtid", "evtno", "evtseq",
    "postid", "postno", "postseq", "nttid", "nttno", "bbsid", "bbsno",
    "noticeno", "noticeid", "contentid", "contentsid", "lang", "locale",
}
TRACKING_KEYS = {"fbclid", "gclid", "dclid", "msclkid", "igshid", "mc_cid", "mc_eid"}
PRIVATE_PATH = re.compile(r"/(?:invites?|joinchat|oauth|authorize|password-reset|reset-password)(?:/|$)", re.I)
MEDIA = re.compile(r"^(?:사진(?:\s*\d+장)?|동영상|이모티콘|삭제된 메시지입니다\.|메시지가 삭제되었습니다\.|관리자가 메시지를 가렸습니다\.)$")
SCHEMA = """
CREATE TABLE IF NOT EXISTS settings (name TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS seen (
  signature BLOB PRIMARY KEY, occurrences INTEGER NOT NULL
) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS candidates (
  id INTEGER PRIMARY KEY, signature BLOB NOT NULL, occurrence INTEGER NOT NULL,
  shared_at TEXT NOT NULL, kind TEXT NOT NULL, domains TEXT NOT NULL,
  excerpt TEXT NOT NULL, context TEXT NOT NULL, source_url TEXT NOT NULL, status TEXT NOT NULL DEFAULT 'pending',
  draft TEXT, UNIQUE(signature, occurrence)
);
CREATE INDEX IF NOT EXISTS candidate_status ON candidates(status, id);
"""


def norm(text):
    return unicodedata.normalize("NFC", text).strip()


def read_export(path):
    result = []
    skipped = 0
    with path.open(encoding="utf-8-sig", newline="") as stream:
        reader = csv.DictReader(stream, strict=True)
        if reader.fieldnames != ["Date", "User", "Message"]:
            raise ValueError("지원하는 CSV 열은 Date,User,Message 입니다.")
        for row in reader:
            if None in row or any(v is None for v in row.values()):
                raise ValueError(f"CSV 열 수가 다른 행이 있습니다 ({reader.line_num}).")
            date, author, msg = (norm(row[k]) for k in reader.fieldnames)
            if not date and not author and MEDIA.fullmatch(msg):
                skipped += 1
                continue
            try:
                stamp = datetime.strptime(date, "%Y-%m-%d %H:%M:%S")
            except ValueError:
                raise ValueError(f"날짜를 읽을 수 없는 행이 있습니다 ({reader.line_num}).") from None
            if not author:
                raise ValueError(f"작성자 표시가 누락된 행이 있습니다 ({reader.line_num}).")
            result.append((stamp, author, msg))
    if not result:
        raise ValueError("날짜가 있는 대화가 한 건 이상 필요합니다.")
    return result, skipped


def checked_file(path, create=False):
    # Never change the mode of an existing shared directory (e.g. Downloads).
    if create:
        path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    if path.parent.is_symlink() or not path.parent.is_dir():
        raise ValueError("개인용 상태 폴더가 필요합니다.")
    parent = path.parent.stat()
    if parent.st_uid != os.getuid() or stat.S_IMODE(parent.st_mode) & 0o077:
        raise ValueError("상태 파일을 현재 사용자 소유의 0700 폴더에 두세요.")
    if path.is_symlink():
        raise ValueError("상태 파일의 심볼릭 링크를 사용할 수 없습니다.")
    if create and not path.exists():
        try:
            fd = os.open(str(path), os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
            os.close(fd)
        except FileExistsError:
            pass
    if not path.is_file():
        raise ValueError("먼저 baseline 명령으로 기존 CSV를 등록하세요.")
    if path.stat().st_uid != os.getuid() or stat.S_IMODE(path.stat().st_mode) & 0o077:
        raise ValueError("상태 파일은 현재 사용자 소유이고 0600 권한이어야 합니다.")


def get_setting(db, name):
    row = db.execute("SELECT value FROM settings WHERE name=?", (name,)).fetchone()
    return row[0] if row else None


def public_host(url):
    try:
        parts = urlsplit(url.rstrip(".,;!)]}"))
        name = (parts.hostname or "").lower().rstrip(".")
        if parts.username or parts.password or parts.port not in (None, 80, 443):
            return ""
        if not re.fullmatch(r"(?:[a-z0-9-]+\.)+[a-z]{2,63}", name) or name.endswith((".local", ".localhost", ".internal", ".lan")):
            return ""
        if name in PRIVATE_DOMAINS:
            return ""
        try:
            ipaddress.ip_address(name)
            return ""
        except ValueError:
            return name
    except ValueError:
        return ""


def snippet(text):
    redacted = URL.sub(" [링크] ", text)
    redacted = MENTION.sub("[호칭]", CONTACT.sub("[개인정보]", redacted))
    if PRIVATE_TOKEN.search(redacted):
        return "[민감정보 가능성으로 발췌 생략]"
    return " ".join(redacted.split())[:110]


def recognized_source(links):
    for link in links:
        host = public_host(link)
        if host not in PUBLIC_PATHS:
            continue
        url = urlsplit(link.rstrip(".,;!)]}"))
        if url.scheme != "https" or not url.path.startswith(PUBLIC_PATHS[host]):
            continue
        path = unquote(url.path)
        if any(x in path for x in ("@", "?", "#", "\\", "..")) or CONTACT.search(path) or PRIVATE_TOKEN.search(path):
            continue
        return urlunsplit(("https", host, url.path, "", ""))
    return ""


def candidate_info(rows, i):
    stamp, author, msg = rows[i]
    links = URL.findall(msg)
    hosts = list(dict.fromkeys(h for h in map(public_host, links) if h))
    if links and not hosts:
        return None
    if hosts:
        kind = "link"
    elif TOPIC.search(msg) and TIP.search(msg) and len(msg) >= 12:
        kind = "tip"
    else:
        return None
    nearby = []
    if hosts:
        for other_time, other_author, other_msg in rows[i+1:i+6]:
            delta = (other_time - stamp).total_seconds()
            if other_author != author or delta < 0 or delta > 120 or URL.search(other_msg):
                break
            if other_msg and not MEDIA.fullmatch(other_msg):
                nearby.append(snippet(other_msg))
            if len(nearby) == 2:
                break
    return kind, ", ".join(hosts), snippet(msg), " / ".join(nearby), recognized_source(links)


def signature(key, row):
    stamp, author, msg = row
    value = json.dumps([stamp.isoformat(), author, msg], ensure_ascii=False, separators=(",", ":"))
    return hmac.digest(key, value.encode(), "sha256")


def import_file(db, path, room_override, baseline):
    rows, skipped = read_export(path)
    match = FILE_NAME.match(norm(path.name))
    named_room = norm(match[1]) if match else ""
    if room_override and named_room and norm(room_override) != named_room:
        raise ValueError("파일명의 방 이름과 지정한 방 이름이 다릅니다.")
    room = norm(room_override or named_room)
    prior = get_setting(db, "room")
    if baseline and prior:
        raise ValueError("이미 기준선이 있습니다. 이후 파일은 ingest 명령으로 가져오세요.")
    if not baseline and not prior:
        raise ValueError("먼저 baseline 명령을 실행하세요.")
    if baseline:
        if not room:
            raise ValueError("파일명에서 방을 식별할 수 없습니다. --room으로 지정하세요.")
        db.executemany("INSERT INTO settings VALUES (?,?)", [
            ("room", room), ("key", secrets.token_hex(32)), ("baseline", str(max(row[0] for row in rows)))])
        prior = room
    elif room and room != prior:
        raise ValueError("기준선에 등록된 방과 다른 CSV입니다.")
    key = bytes.fromhex(get_setting(db, "key"))
    signatures = [signature(key, r) for r in rows]
    seen = dict(db.execute("SELECT signature, occurrences FROM seen"))
    if not room and not any(s in seen for s in signatures):
        raise ValueError("방을 판별할 수 없습니다. 확인한 방 이름을 --room으로 지정하세요.")
    counts = collections.Counter()
    cutoff = datetime.fromisoformat(get_setting(db, "baseline"))
    new = added = historical = 0
    for i, (sig, row) in enumerate(zip(signatures, rows)):
        counts[sig] += 1
        occurrence = counts[sig]
        if occurrence <= seen.get(sig, 0):
            # A previous partial export may have ended just after a URL. Add local
            # context when the longer export arrives, without reopening approvals.
            if not baseline and URL.search(row[2]):
                info = candidate_info(rows, i)
                if info and info[3]:
                    db.execute("UPDATE candidates SET context=? WHERE signature=? AND occurrence=? AND status='pending' AND length(context)<length(?)", (info[3], sig, occurrence, info[3]))
            continue
        new += 1
        if baseline:
            continue
        if row[0] < cutoff:
            historical += 1
            continue
        info = candidate_info(rows, i)
        if info:
            db.execute("INSERT INTO candidates(signature,occurrence,shared_at,kind,domains,excerpt,context,source_url) VALUES (?,?,?,?,?,?,?,?)",
                       (sig, occurrence, str(row[0]), *info))
            added += 1
    db.executemany("INSERT OR REPLACE INTO seen VALUES (?,?)", [(k,v) for k,v in counts.items() if v > seen.get(k, 0)])
    return {"room": prior, "rows": len(rows), "skippedMarkers": skipped, "newRows": new,
            "historicalBeforeBaseline": historical, "candidatesAdded": added, "baselineThrough": str(cutoff)}


def draft_text(value, maximum):
    text = norm(value)
    if not text or len(text) > maximum:
        raise ValueError(f"직접 작성한 비어 있지 않은 텍스트({maximum}자 이하)가 필요합니다.")
    if CONTACT.search(text) or MENTION.search(text) or SENSITIVE_VALUE.search(text) or URL.search(text):
        raise ValueError("공개 초안에서 연락처·호칭·인증 정보·본문 URL을 빼고 출처는 --source-url로 입력하세요.")
    return text


def draft_url(value):
    if not value:
        return ""
    url = urlsplit(value)
    host = public_host(value)
    path = unquote(url.path)
    if (url.scheme != "https" or not host or url.fragment or len(value) > 2048
            or any(ord(c) < 32 or c.isspace() or c == "\\" for c in value)
            or PRIVATE_PATH.search(path) or CONTACT.search(path)
            or "@" in path or PRIVATE_TOKEN.search(path)):
        raise ValueError("개인 식별 정보·초대·인증 정보가 없는 공개 HTTPS 원출처가 필요합니다.")
    pairs = []
    for key, val in parse_qsl(url.query, keep_blank_values=True, max_num_fields=30):
        if key.lower().startswith("utm_") or key.lower() in TRACKING_KEYS:
            continue
        if (key.replace("_", "").replace("-", "").lower() not in DOCUMENT_KEYS
                or not re.fullmatch(r"[A-Za-z0-9_.-]{1,80}", val)
                or CONTACT.search(val)):
            raise ValueError("공개 문서 식별자 이외의 매개변수는 지운 뒤 입력하세요.")
        pairs.append((key, val))
    return urlunsplit(("https", host, url.path, urlencode(pairs), ""))


def get_candidate(db, num):
    row = db.execute("SELECT id, shared_at, kind, domains, excerpt, context, source_url, status, draft FROM candidates WHERE id=?", (num,)).fetchone()
    if row is None:
        raise ValueError("후보를 찾지 못했습니다.")
    return dict(row)


def run(args):
    os.umask(0o077)
    path = args.db.expanduser()
    checked_file(path, create=args.command == "baseline")
    db = sqlite3.connect(str(path), timeout=30)
    db.row_factory = sqlite3.Row
    try:
        if args.command == "baseline":
            db.executescript(SCHEMA)
        db.execute("BEGIN IMMEDIATE" if args.command in ("baseline", "ingest", "approve", "publish", "reject") else "BEGIN")
        if args.command in ("baseline", "ingest"):
            result = import_file(db, args.csv, args.room, args.command == "baseline")
        elif args.command == "list":
            result = [dict(r) for r in db.execute(
                "SELECT id,shared_at,kind,domains,status FROM candidates WHERE (?='all' OR status=?) ORDER BY shared_at DESC,id DESC LIMIT ?",
                (args.status, args.status, args.limit))]
        else:
            card = get_candidate(db, args.id)
            if getattr(args, "pending_only", False) and card["status"] != "pending":
                raise ValueError("이 후보는 다른 검토에서 이미 처리했습니다. 목록을 새로고침하세요.")
            if args.command in ("approve", "publish", "reject"):
                import publisher
                if publisher.status(db, args.id):
                    raise ValueError("공개 요청이 접수된 후보입니다. 게시물 관리는 운영 게시판을 이용하세요.")
            if args.command == "show":
                result = card
                if result["draft"]:
                    result["draft"] = json.loads(result["draft"])
            elif args.command in ("approve", "publish"):
                draft = {"title": draft_text(args.title, 120), "body": draft_text(args.body, 5000)}
                source = draft_url(args.source_url)
                if source:
                    draft["sourceUrl"] = source
                db.execute("UPDATE candidates SET draft=?, status='approved' WHERE id=?", (json.dumps(draft, ensure_ascii=False),args.id))
                if args.command == "publish":
                    if card["status"] not in ("pending", "approved"):
                        raise ValueError("검토 대기 또는 승인된 후보만 공개할 수 있습니다.")
                    publisher.enqueue(db, args.id, draft, getattr(args, "lesson_order", None))
                result = {"id": args.id, "status": "approved"}
            elif args.command == "reject":
                db.execute("UPDATE candidates SET status='rejected', draft=NULL WHERE id=?", (args.id,))
                result = {"id": args.id, "status": "rejected"}
            else:
                if card["status"] != "approved":
                    raise ValueError("검토자가 승인한 후보만 내보낼 수 있습니다.")
                result = json.loads(card["draft"])
                if args.output:
                    # Exclusive creation avoids clobbering or following a symlink.
                    with args.output.open("x", encoding="utf-8") as out:
                        out.write(json.dumps(result, ensure_ascii=False, indent=2)+"\n")
                    result = {"id": args.id, "file": str(args.output)}
        db.commit()
        return result
    finally:
        db.close()


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--db", type=Path, default=DEFAULT_DB)
    commands = p.add_subparsers(dest="command", required=True)
    for command in ("baseline", "ingest"):
        group = commands.add_parser(command)
        group.add_argument("csv", type=Path)
        group.add_argument("--room")
    sub = commands.add_parser("list")
    sub.add_argument("--status", choices=["pending", "approved", "rejected", "all"], default="pending")
    sub.add_argument("--limit", type=int, choices=range(1,1001), metavar="1..1000", default=50)
    for command in ("show", "reject", "approve", "draft"):
        group = commands.add_parser(command)
        group.add_argument("id", type=int)
        if command == "approve":
            group.add_argument("--title", required=True)
            group.add_argument("--body", required=True)
            group.add_argument("--source-url")
        if command == "draft":
            group.add_argument("--output", type=Path)
    try:
        print(json.dumps(run(p.parse_args()), ensure_ascii=False, indent=2))
    except (ValueError, OSError, csv.Error, sqlite3.Error) as error:
        print(str(error), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
