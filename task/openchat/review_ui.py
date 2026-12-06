#!/usr/bin/env python3
"""Run the operator's private review screen on this Mac."""
import argparse
import json
import secrets
import sqlite3
import threading
import webbrowser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

import review
import publisher


PAGE = """<!doctype html><html lang="ko"><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>마일캐치 · 꿀팁 검토</title>
<style nonce="NONCE">
:root{color-scheme:light;font:16px/1.55 -apple-system,BlinkMacSystemFont,'Apple SD Gothic Neo',sans-serif;color:#252b29;background:#f7f8f4}
*{box-sizing:border-box}body{margin:auto;max-width:1024px;padding:26px 20px 60px}header{display:flex;align-items:center;justify-content:space-between;gap:12px;border-bottom:2px solid #24382d;padding-bottom:15px}h1{font-size:clamp(25px,4vw,35px);margin:0}h2{font-size:19px;margin:0 0 8px}.muted,small{color:#59675e}main{display:grid;grid-template-columns:minmax(210px,1fr) minmax(0,2.5fr);gap:18px;margin-top:18px}.panel{background:white;border:1px solid #d7dfd7;border-radius:12px;padding:18px;min-width:0}label{display:block;font-weight:650;margin-top:14px}input,textarea,select,button,a.action{font:inherit}input,textarea,select{display:block;width:100%;margin-top:5px;border:1px solid #a6b1a8;border-radius:6px;padding:9px;background:#fff;color:inherit}textarea{resize:vertical;line-height:1.55}.actions{display:flex;gap:8px;margin-top:16px;flex-wrap:wrap}button,a.action{display:inline-block;text-decoration:none;background:#f4f7f1;border:1px solid #b7c4b9;border-radius:7px;padding:7px 12px;color:#21382a;cursor:pointer}.primary{background:#1b5039;color:white;border-color:#1b5039}.item{display:block;width:100%;text-align:left;margin-top:6px;overflow-wrap:anywhere}.item[aria-current=true]{border-color:#24694b;background:#e4f2e6}button:focus-visible,a:focus-visible{outline:3px solid #e4a52d}button:disabled{opacity:.55;cursor:default}.excerpt{white-space:pre-wrap;overflow-wrap:anywhere;max-height:250px;overflow:auto;padding:12px;background:#f5f6f2;border-radius:6px}#items{max-height:65vh;overflow:auto}#status{min-height:1.6em;margin:8px 0;color:#285738}[hidden]{display:none!important}@media(max-width:640px){main{grid-template-columns:1fr}#items{max-height:170px}.panel{padding:14px}}
</style>
<header><h1>마일캐치 꿀팁 검토</h1><small>이 Mac에서만 열림</small></header>
<p id="status" role="status" aria-live="polite"></p>
<main><nav class="panel" aria-label="후보 목록"><h2>검토 목록</h2><label for="filter">상태</label><select id="filter"><option value="pending">검토 대기</option><option value="approved">승인됨</option><option value="rejected">제외됨</option></select><p id="count"></p><p id="photos" class="muted"></p><div id="items"></div><div class="actions"><button id="reload">새로고침</button></div></nav>
<section class="panel"><p id="empty">검토할 항목을 선택하세요.</p><div id="detail" hidden>
<h2 id="head"></h2><small id="meta"></small><details><summary>대화 맥락 확인</summary><div id="excerpt" class="excerpt"></div></details>
<form id="form"><label for="title">게시할 제목</label><input id="title" autocomplete="off" maxlength="120" required>
<label for="body">게시할 본문</label><textarea id="body" rows="9" maxlength="5000" placeholder="질문, 확인한 답, 적용 조건을 자신의 말로 정리하세요." required></textarea>
<label for="source">공개 출처 URL (선택)</label><input type="url" id="source" placeholder="https://" autocomplete="off">
<label for="order">도쿄님의 금포리 강의 회차 (해당하는 글만)</label><input type="number" id="order" min="1" max="9999" placeholder="일반 꿀팁은 비워두세요">
<p class="muted">아래 버튼을 누르면 입력한 제목·본문·출처가 운영자 명의로 자유게시판과 공개 꿀팁 자료실에 등록됩니다.</p>
<div class="actions" id="edits"><button class="primary" id="approve" type="submit">승인하고 공개 발행</button><button type="button" id="reject">후보 제외</button></div></form>
<div id="copybox" hidden><p id="delivery" role="status"></p><a class="action" id="boardLink" hidden target="_blank" rel="noopener noreferrer">자유게시판 글 보기 ↗</a></div>
</div></section></main>
<script nonce="NONCE">
'use strict';
const $ = id=>document.getElementById(id);
let token=location.hash.slice(1) || sessionStorage.getItem('review-session') || '';
if (token){sessionStorage.setItem('review-session',token);history.replaceState(null,'',location.pathname);}
let rows=[], active=null, busy=false, dirty=false, loadEpoch=0, detailEpoch=0;
function note(txt){$('status').textContent=txt;}
async function api(action,data={}){
 const r=await fetch('/api',{method:'POST',cache:'no-store',headers:{'Content-Type':'application/json','X-Review-Session':token},body:JSON.stringify({action,...data})});
 const v=await r.json();if(!r.ok) throw Error(v.error || '요청을 처리하지 못했습니다.');return v;
}
function renderList(){
 const box=$('items');box.replaceChildren();$('count').textContent=(rows.length===1000?'최근 ':'')+rows.length+'건';
 for(const r of rows){const b=document.createElement('button');b.className='item';b.type='button';b.textContent=r.summary;b.setAttribute('aria-current',String(active?.id===r.id));b.onclick=()=>{if(!busy && (!dirty || confirm('수정 중인 내용을 닫을까요?'))) openRow(r.id);};box.append(b);}
}
function selectRow(r){
 active=r;dirty=false;renderList();$('empty').hidden=!!r;$('detail').hidden=!r;if(!r)return;
 $('head').textContent=r.title || r.summary || '후보 내용';$('meta').textContent=r.date||'';$('excerpt').textContent=r.context || r.summary || '기록된 맥락이 없습니다.';
 $('title').value=r.title || '';$('body').value=r.body || '';$('source').value=r.source || '';
 $('order').value=r.publication?.order||'';
 const editable=r.status==='pending'||(r.status==='approved'&&!r.publication); for(const id of ['title','body','source','order']) $(id).readOnly=!editable;
 $('edits').hidden=!editable;$('reject').hidden=r.status!=='pending';$('copybox').hidden=r.status!=='approved';
 $('delivery').textContent=r.publication?.label||'이전에 로컬에 저장한 승인본입니다. 내용을 확인한 뒤 공개 발행할 수 있습니다.';
 const link=$('boardLink'), n=r.publication?.number;link.hidden=r.publication?.state!=='live';
 if(n)link.href='https://milecatch.com/free/'+encodeURIComponent(n)+'.html';
}
async function openRow(id){
 const seq=++detailEpoch;try{const row=await api('show',{id});if(seq===detailEpoch)selectRow(row);}catch(e){if(seq===detailEpoch){selectRow(null);note(e.message);}}
}
async function load(prefer){
 const seq=++loadEpoch;try{const data=await api('list',{status:$('filter').value});if(seq!==loadEpoch)return;rows=data.items;$('photos').textContent=data.retryPhotos ? '사진 '+data.retryPhotos+'건 판독 대기 · 방에 다시 보이면 재시도합니다.' : '';const first=rows.find(r=>r.id===prefer)||rows[0];if(first)await openRow(first.id);else{++detailEpoch;selectRow(null);}}catch(e){note(e.message);selectRow(null);}
}
async function change(action){
 if(!active||busy)return;
 const fields={id:active.id,title:$('title').value.trim(),body:$('body').value.trim(),source:$('source').value.trim(),lessonOrder:$('order').value?Number($('order').value):null};
 if(action==='publish' && (!fields.title||!fields.body)){note('공개할 제목과 본문을 입력하세요.');return;}
 busy=true;for(const id of ['approve','reject','reload','filter']) $(id).disabled=true;
 try{await api(action,fields);dirty=false;$('filter').value=action==='publish'?'approved':'rejected';await load(fields.id);note(action==='publish'?'공개 발행을 접수했습니다. 목록을 새로고침하면 진행 상태를 확인할 수 있습니다.':'검토 목록에서 제외했습니다.');}
 catch(e){note(e.message);}finally{busy=false;for(const id of ['approve','reject','reload','filter']) $(id).disabled=false;}
}
$('form').onsubmit=e=>{e.preventDefault();change('publish');};$('form').oninput=()=>{dirty=true;};
$('reject').onclick=()=>{if(confirm('이 후보를 검토 목록에서 제외할까요?'))change('reject');};
let oldFilter=$('filter').value;
$('filter').onfocus=()=>{oldFilter=$('filter').value;};$('filter').onchange=()=>{if(dirty&&!confirm('수정 중인 내용을 닫을까요?')){$('filter').value=oldFilter;return;}load();};
$('reload').onclick=()=>{if(!dirty||confirm('수정 중인 내용을 다시 불러올까요?'))load(active?.id);};
window.addEventListener('beforeunload',e=>{if(dirty){e.preventDefault();e.returnValue='';}});
load();
</script></html>"""


class ReviewHttpServer(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = False

    def __init__(self, callback):
        super().__init__(("127.0.0.1", 0), ReviewHandler)
        self.callback = callback
        self.lock = threading.Lock()
        self.token = secrets.token_urlsafe(32)
        self.hostport = "127.0.0.1:%d" % self.server_port
        self.origin = "http://" + self.hostport


class ReviewHandler(BaseHTTPRequestHandler):
    def log_message(self, *_args):
        pass

    def reply(self, status, body, mime, **headers):
        self.send_response(status)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("X-Frame-Options", "DENY")
        for k, v in headers.items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def json(self, status, data):
        self.reply(status, json.dumps(data, ensure_ascii=False).encode(), "application/json; charset=utf-8")

    def do_GET(self):
        if self.headers.get("Host") != self.server.hostport or self.path != "/":
            return self.json(404, {"error": "화면을 찾을 수 없습니다."})
        nonce = secrets.token_urlsafe(16)
        csp = "default-src 'none'; script-src 'nonce-%s'; style-src 'nonce-%s'; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'" % (nonce, nonce)
        self.reply(200, PAGE.replace("NONCE", nonce).encode(), "text/html; charset=utf-8", **{"Content-Security-Policy": csp})

    def do_POST(self):
        if self.path != "/api":
            return self.json(404, {"error": "요청 경로를 확인하세요."})
        if (self.headers.get("Host") != self.server.hostport or
                self.headers.get("Origin") != self.server.origin or
                not secrets.compare_digest(self.headers.get("X-Review-Session", "").encode(), self.server.token.encode())):
            return self.json(403, {"error": "실행 파일을 다시 열어 이 Mac 전용 검토 링크로 접속하세요."})
        if self.headers.get_content_type() != "application/json":
            return self.json(415, {"error": "JSON 요청만 받습니다."})
        try:
            size = int(self.headers.get("Content-Length", "0"))
            if not 0 < size <= 131072:
                raise ValueError("요청 크기를 확인하세요.")
            request = json.loads(self.rfile.read(size))
            if not isinstance(request, dict):
                raise ValueError("요청 형식을 확인하세요.")
            with self.server.lock:
                result = self.server.callback(request)
        except (ValueError, KeyError) as e:
            return self.json(400, {"error": str(e)})
        except Exception:
            return self.json(500, {"error": "검토함을 읽거나 저장할 수 없습니다. 파일 권한과 설치 상태를 확인하세요."})
        self.json(200, result)


def direct_metadata(path, ids):
    """Add direct capture timestamps without changing the previous export queue."""
    conn = sqlite3.connect(str(path), timeout=10)
    try:
        if not conn.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='direct_events'").fetchone():
            return {}, 0
        retry = conn.execute("""SELECT COUNT(*) FROM direct_events WHERE epoch=
            (SELECT CAST(value AS INTEGER) FROM direct_settings WHERE name='epoch')
            AND photo_state NOT IN ('text','ok','no_text','visual_hint')""").fetchone()[0]
        dates = {}
        for start in range(0, len(ids), 400):
            chunk = ids[start:start+400]
            places = ",".join("?" for _ in chunk)
            for cid, observed, room_time in conn.execute(
                    "SELECT candidate_id,observed_at,room_time FROM direct_events WHERE candidate_id IN (" + places + ")", chunk):
                dates[cid] = (observed, room_time)
        return dates, retry
    finally:
        conn.close()


def make_callback(db, wake=None):
    def handle(data):
        def call(command, **values):
            return review.run(argparse.Namespace(db=db, command=command, **values))

        action = data.get("action")
        if action == "list":
            status = data.get("status")
            if status not in ("pending", "approved", "rejected"):
                raise ValueError("검토 상태를 확인하세요.")
            items = call("list", status=status, limit=1000)
            direct, retry = direct_metadata(db, [row["id"] for row in items])
            for row in items:
                when = row["shared_at"][5:16].replace("T", " ")
                label = "관찰 " if row["id"] in direct else "대화 "
                row["summary"] = " · ".join(filter(None, [label + when, row["kind"], row["domains"]]))
            return {"items": items, "retryPhotos": retry}
        if action not in ("show", "approve", "publish", "reject"):
            raise ValueError("잘못된 검토 요청입니다.")
        num = data.get("id")
        if type(num) is not int or num < 1:
            raise ValueError("후보 번호가 잘못되었습니다.")
        row = call("show", id=num)
        if action == "show":
            draft = row.get("draft") or {}
            direct, _ = direct_metadata(db, [num])
            when = "대화 시각 " + row["shared_at"]
            if num in direct:
                observed, room_time = direct[num]
                when = "기기 관찰 " + observed + " · 대화 표시 " + (room_time or "정보 없음")
            return {"id": num, "status": row["status"], "summary": row["kind"],
                    "date": " · ".join(filter(None, [when, row["domains"]])), "publication": publisher.summary(db, num),
                    "context": "\n".join(filter(None, [row["excerpt"], row["context"]])),
                    "title": draft.get("title", ""), "body": draft.get("body", ""),
                    "source": draft.get("sourceUrl", "") if row["status"] != "pending" else row.get("source_url", "")}
        if row["status"] != "pending" and not (action=="publish" and row["status"]=="approved"):
            raise ValueError("이미 검토한 후보입니다. 목록을 새로고침하세요.")
        if action in ("approve", "publish"):
            title, body, source = (data.get(k, "") for k in ("title", "body", "source"))
            if not all(isinstance(v, str) for v in (title, body, source)) or len(title.strip()) > 120:
                raise ValueError("제목은 120자 이내로 입력하세요.")
            result=call(action, id=num, title=title, body=body, source_url=source,
                        pending_only=(row["status"]=="pending"), lesson_order=data.get("lessonOrder"))
            if wake and action=="publish":
                wake()
            return result
        return call("reject", id=num, pending_only=True)
    return handle


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--db", type=Path, default=review.DEFAULT_DB)
    parser.add_argument("--no-browser", action="store_true")
    args = parser.parse_args()
    wake=threading.Event()
    def deliver():
        while True:
            try:
                publisher.drain(args.db)
            except (OSError, ValueError, sqlite3.Error):
                pass
            wake.wait(60)
            wake.clear()
    threading.Thread(target=deliver,daemon=True).start()
    with ReviewHttpServer(make_callback(args.db, wake.set)) as server:
        address = server.origin + "/#" + server.token
        print("이 터미널 창을 닫거나 Control-C를 누르면 검토 서버가 종료됩니다.", flush=True)
        if args.no_browser or not webbrowser.open(address):
            print(address, flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass


if __name__ == "__main__":
    main()
