#!/usr/bin/python3
"""Deliver explicit public approvals to the community and travel tips library."""
import argparse
import base64
import fcntl
import json
import os
from pathlib import Path
import re
import shutil
import sqlite3
import subprocess
import sys
import time
from datetime import datetime, timezone
from urllib.request import Request, urlopen
import uuid

import review

ROOT = review.DEFAULT_DB.parent
BRIDGE = Path(__file__).with_name('publish_board.cjs')
REPO = 'mungyuchoi/milecatch'
FILE = 'public/tips/published.json'
WORKFLOW = 'deploy-production.yml'
LIVE = 'https://milecatch.com/tips/published.json'
DDL = """CREATE TABLE IF NOT EXISTS publications (
 candidate_id INTEGER PRIMARY KEY REFERENCES candidates(id), public_id TEXT UNIQUE NOT NULL,
 approved_at TEXT NOT NULL, copy TEXT NOT NULL, lesson_order INTEGER UNIQUE,
 state TEXT NOT NULL DEFAULT 'queued', post_number TEXT, commit_sha TEXT, error TEXT NOT NULL DEFAULT ''
)"""
LABELS = {'queued':'자유게시판 등록 대기', 'board':'자유게시판 등록 완료 · 꿀팁 목록 반영 대기',
          'committed':'자유게시판 등록 완료 · 웹 배포 확인 중', 'live':'자유게시판·꿀팁 자료실 공개 완료'}

def utcnow():
    return datetime.now(timezone.utc).isoformat(timespec='seconds')

def enqueue(db, cid, copy, order=None):
    db.execute(DDL)
    if order is not None and (type(order) is not int or not 1 <= order <= 9999):
        raise ValueError('도쿄님 강의 회차는 1~9999 사이 정수로 입력하세요.')
    if order is not None and db.execute('SELECT 1 FROM publications WHERE lesson_order=?',(order,)).fetchone():
        raise ValueError('이미 발행 요청한 회차입니다.')
    public = {k:copy[k] for k in ('title','body','sourceUrl') if k in copy}
    if order:
        public.update(seriesId='tokyo',lessonOrder=order)
    db.execute('INSERT INTO publications(candidate_id,public_id,approved_at,copy,lesson_order) VALUES(?,?,?,?,?)',
               (cid,str(uuid.uuid4()),utcnow(),json.dumps(public,ensure_ascii=False),order))

def status(db, cid):
    if not db.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='publications'").fetchone():
        return None
    return db.execute('SELECT state,error,post_number,lesson_order FROM publications WHERE candidate_id=?',(cid,)).fetchone()

def summary(db_path, cid):
    conn=sqlite3.connect(str(db_path))
    try:
        r=status(conn,cid)
        return {'label':LABELS[r[0]] + (' · 재시도 예정 (' + r[1] + ')' if r[1] else ''),
                'number':r[2], 'order':r[3], 'state':r[0]} if r else None
    finally:
        conn.close()

def binary(name):
    result = shutil.which(name) or next((str(Path(p)/name) for p in ('/opt/homebrew/bin','/usr/local/bin') if (Path(p)/name).is_file()), None)
    if not result:
        raise RuntimeError('실행 도구 확인')
    return result

def invoke(args, payload=None, timeout=55):
    data=json.dumps(payload,ensure_ascii=False).encode() if payload is not None else b''
    result=subprocess.run(args,input=data,stdout=subprocess.PIPE,stderr=subprocess.PIPE,timeout=timeout)
    if result.returncode:
        raise RuntimeError('서비스 연결 또는 권한 확인')
    return json.loads(result.stdout) if result.stdout.strip() else {}

def board(copy):
    return invoke([binary('node'),str(BRIDGE),'publish'],copy)

def gh(endpoint, payload=None):
    args=[binary('gh'),'api',endpoint]
    return invoke(args+(['--method','PUT','--input','-'] if payload is not None else []),payload)

def projection(r):
    copy=json.loads(r['copy'])
    item=dict(id=r['public_id'],title=copy['title'],body=copy['body'],summary=' '.join(copy['body'].split())[:140],
              topic='방 꿀팁',kind='tip',postNumber=r['post_number'],boardUrl='/free/'+r['post_number']+'.html',
              updatedAt=r['approved_at'],publishedAt=r['approved_at'])
    if copy.get('sourceUrl'):
        item.update(sourceUrl=copy['sourceUrl'],sourceName='원문')
    if copy.get('seriesId')=='tokyo':
        item.update(kind='lesson',seriesId='tokyo',seriesName='도쿄님의 금포리 강의',lessonOrder=copy['lessonOrder'])
    return item

def push_feed(item):
    ep='repos/'+REPO+'/contents/'+FILE
    for attempt in range(4):
        meta=gh(ep+'?ref=main')
        content=meta.get('content') or gh('repos/'+REPO+'/git/blobs/'+meta['sha'])['content']
        feed=json.loads(base64.b64decode(content))
        if not isinstance(feed,dict) or feed.get('version')!=1 or not isinstance(feed.get('items'),list):
            raise RuntimeError('공개 목록 형식 확인')
        other=next((x for x in feed['items'] if x['id']==item['id']),None)
        if other:
            if other!=item:
                raise RuntimeError('공개 항목 충돌')
            # A previous request may have succeeded even though its response was lost.
            revisions=gh('repos/'+REPO+'/commits?sha=main&per_page=1&path='+FILE)
            return revisions[0]['sha']
        if item.get('lessonOrder') and any(x.get('seriesId')=='tokyo' and x.get('lessonOrder')==item['lessonOrder'] for x in feed['items']):
            raise RuntimeError('공개 강의 회차 중복')
        feed['items'].append(item)
        encoded=base64.b64encode((json.dumps(feed,ensure_ascii=False,indent=2)+'\n').encode()).decode()
        try:
            result=gh(ep,dict(branch='main',sha=meta['sha'],message='Publish approved MileCatch community tip',content=encoded))
            return result['commit']['sha']
        except RuntimeError:
            if attempt==3:
                raise
            time.sleep(0.2*(attempt+1))

def is_live(item):
    req=Request(LIVE+'?rev='+item['id'],headers={'Accept':'application/json','Cache-Control':'no-cache'})
    try:
        with urlopen(req,timeout=10) as resp:
            feed=json.load(resp)
        return any(entry==item for entry in feed.get('items',[]))
    except (OSError,ValueError,AttributeError):
        return False

def retry_failed_build(sha):
    ep='repos/'+REPO+'/actions/workflows/'+WORKFLOW+'/runs?branch=main&head_sha='+sha+'&per_page=1'
    runs=gh(ep).get('workflow_runs',[])
    if runs and runs[0].get('conclusion') in ('failure','timed_out','cancelled') and runs[0].get('run_attempt',1)<4:
        invoke([binary('gh'),'api','--method','POST','repos/'+REPO+'/actions/runs/'+str(runs[0]['id'])+'/rerun'])
        return
    if runs and runs[0].get('conclusion') in ('failure','timed_out','cancelled'):
        raise RuntimeError('웹 배포 실패 확인')

def drain(db_path, send_board=board, send_feed=push_feed, visible=is_live, retry=retry_failed_build):
    if not db_path.exists():
        return {'pending':0}
    review.checked_file(db_path)
    f = os.open(str(db_path)+'.publish-lock',os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW,0o600)
    with os.fdopen(f,'r+') as lock:
        try:
            fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        except BlockingIOError:
            return {'busy':True}
        db=sqlite3.connect(str(db_path),timeout=10)
        db.row_factory=sqlite3.Row
        try:
            db.execute(DDL)
            ids=[r[0] for r in db.execute("SELECT candidate_id FROM publications WHERE state!='live' ORDER BY candidate_id")]
            for cid in ids:
                try:
                    r=db.execute("""SELECT p.* FROM publications p JOIN candidates c ON c.id=p.candidate_id
                                    WHERE c.status='approved' AND p.candidate_id=?""",(cid,)).fetchone()
                    if not r:
                        raise RuntimeError('승인 상태 확인')
                    if r['state'] in ('queued','board'):
                        public=dict(json.loads(r['copy']),id=r['public_id'],approvedAt=r['approved_at'])
                        result=send_board(public)
                        number=str(result['postNumber'])
                        if not re.fullmatch('[1-9][0-9]*',number) or result.get('postId')!=public['id'] or result.get('boardId')!='free':
                            raise RuntimeError('게시 번호 확인')
                        db.execute("UPDATE publications SET state='board',post_number=?,error='' WHERE candidate_id=?",(number,cid))
                        db.commit()
                        r=db.execute('SELECT * FROM publications WHERE candidate_id=?',(cid,)).fetchone()
                        sha=send_feed(projection(r))
                        db.execute("UPDATE publications SET state='committed',commit_sha=?,error='' WHERE candidate_id=?",(sha,cid))
                        db.commit()
                    else:
                        if visible(projection(r)):
                            db.execute("UPDATE publications SET state='live',error='' WHERE candidate_id=?",(cid,))
                        else:
                            retry(r['commit_sha'])
                            db.execute("UPDATE publications SET error='' WHERE candidate_id=?",(cid,))
                        db.commit()
                except Exception as exc:
                    # Never include remote payloads, authorization details, or chat data in logs.
                    msg=str(exc) if type(exc) is RuntimeError and re.fullmatch('[가-힣 ·]+',str(exc)) else '서비스 연결 확인'
                    db.execute('UPDATE publications SET error=? WHERE candidate_id=?',(msg,cid))
                    db.commit()
            return {'pending':db.execute("SELECT COUNT(*) FROM publications WHERE state!='live'").fetchone()[0]}
        finally:
            db.close()

def configure():
    # Keep credentials at their existing location. Only the private config has their path.
    email=json.loads((Path.home()/'.config/configstore/firebase-tools.json').read_text())['user']['email'].strip().lower()
    runtime=ROOT/'publisher-runtime'
    runtime.mkdir(mode=0o700,exist_ok=True)
    module=runtime/'node_modules/firebase-admin'
    if not module.exists():
        npm=binary('npm')
        subprocess.run([npm,'install','--prefix',str(runtime),'--ignore-scripts','--no-audit','--no-fund',
                        '--loglevel=error','firebase-admin@12.7.0'],env={**os.environ,'PATH':str(Path(binary('node')).parent)+':'+os.environ.get('PATH','')},
                       stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,check=True,timeout=240)
    keys=list((Path.home()/'Downloads').glob('mileagethief-firebase-adminsdk-*.json'))
    existing=ROOT/'publisher-config.json'
    pinned=json.loads(existing.read_text()) if existing.is_file() else {}
    key_file=pinned.get('keyFile') or os.environ.get('GOOGLE_APPLICATION_CREDENTIALS') or (str(keys[0]) if len(keys)==1 else None)
    if not key_file:
        raise ValueError('운영용 Firebase 서비스 계정 파일 경로가 필요합니다.')
    cfg=dict(email=email,keyFile=key_file,adminModule=str(module))
    if pinned.get('uid'):
        cfg['uid']=pinned['uid']
    return invoke([binary('node'),str(BRIDGE),'configure'],cfg)

if __name__=='__main__':
    os.umask(0o077)
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument('command',choices=['drain','configure','verify'])
    cli.add_argument('--db',type=Path,default=review.DEFAULT_DB)
    args=cli.parse_args()
    try:
        result=configure() if args.command=='configure' else (invoke([binary('node'),str(BRIDGE),'verify']) if args.command=='verify' else drain(args.db))
        print(json.dumps(result))
    except (KeyError,ValueError,OSError,RuntimeError,subprocess.SubprocessError):
        print('publisher_configuration_or_service_unavailable',file=sys.stderr);sys.exit(1)
