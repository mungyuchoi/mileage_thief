import argparse
import json
from pathlib import Path
import sqlite3
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import publisher
import review
import review_ui

class PublisherTest(unittest.TestCase):
    def setUp(self):
        self.tmp=TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.db=Path(self.tmp.name)/'state.sqlite3'
        review.checked_file(self.db,create=True)
        with sqlite3.connect(self.db) as conn:
            conn.executescript(review.SCHEMA)
            for i in range(3):
                conn.execute("""INSERT INTO candidates(signature,occurrence,shared_at,kind,domains,excerpt,context,source_url)
                        VALUES(?,1,'2026-01-01','테스트','private.domain','비공개발췌','비공개맥락','')""",(bytes([i]),))
        self.ui=review_ui.make_callback(self.db)
        self.copy={'action':'publish','id':1,'title':'운영 시간','body':'출발 전 현지 영업시간을 확인하세요.',
                   'source':'https://www.example.com/view?articleNo=12&utm_source=test','lessonOrder':2}
    def send(self, **overrides):
        return self.ui(dict(self.copy,**overrides))
    def test_explicit_public_approval_only_and_immutable(self):
        review.run(argparse.Namespace(command='approve',id=2,db=self.db,title='비공개 예전 초안',body='예전 초안',source_url=''))
        self.assertIsNone(self.ui(dict(action='show',id=2))['publication'])
        self.assertEqual(publisher.drain(self.db,send_board=lambda x:self.fail('legacy approval published')),{'pending':0})
        with self.assertRaises(ValueError):
            self.send(lessonOrder=0)
        self.assertEqual(self.ui({'action':'show','id':1})['status'],'pending')
        self.assertEqual(self.send()['status'],'approved')
        for action in ('publish','reject','approve'):
            with self.assertRaises(ValueError):
                self.send(action=action)
        with self.assertRaises(ValueError):
            self.send(id=3)
        self.assertEqual(self.ui({'action':'show','id':3})['status'],'pending')
        with self.assertRaises(ValueError):
            review.run(argparse.Namespace(command='reject',db=self.db,id=1))
        self.send(id=2,lessonOrder=None)

    def test_failure_recovery_same_id_no_duplicate_and_public_only(self):
        self.send()
        observed=[]; distinct={}; pushed=[]
        def board(copy):
            observed.append(copy)
            distinct.setdefault(copy['id'],{'postId':copy['id'],'postNumber':'817','boardId':'free'})
            return distinct[copy['id']]
        def temporary(_):
            raise RuntimeError('서비스 연결 확인')
        self.assertEqual(publisher.drain(self.db,board,temporary)['pending'],1)
        self.assertEqual(publisher.summary(self.db,1)['state'],'board')
        def feed(item):
            pushed.append(item)
            return 'abcd'
        publisher.drain(self.db,board,feed)
        self.assertEqual(len(distinct),1)
        self.assertEqual(observed[0],observed[1])
        item=pushed[0]
        self.assertEqual(item['lessonOrder'],2)
        self.assertEqual(item['sourceUrl'],'https://www.example.com/view?articleNo=12')
        self.assertEqual(item['boardUrl'],'/free/817.html')
        self.assertNotIn('비공개',json.dumps(item,ensure_ascii=False))
        self.assertNotIn('private.domain',json.dumps(observed))
        for field in ('context','excerpt','author','domain','nickname','shared_at','candidate_id'):
            self.assertNotIn(field,item)
        retries=[]
        self.assertEqual(publisher.drain(self.db,board,feed,lambda _:False,retries.append)['pending'],1)
        self.assertEqual(retries,['abcd'])
        self.assertEqual(publisher.drain(self.db,board,feed,lambda x:x==item,retries.append)['pending'],0)
        self.assertEqual(len(observed),2)
        self.assertEqual(publisher.summary(self.db,1)['state'],'live')

    def test_github_optimistic_merge_and_lost_success(self):
        self.send(lessonOrder=None)
        with sqlite3.connect(self.db) as conn:
            conn.row_factory=sqlite3.Row
            conn.execute("UPDATE publications SET post_number='901'")
            item=publisher.projection(conn.execute('SELECT * FROM publications').fetchone())
        feed={'version':1,'items':[]};puts=[]
        def gh(endpoint,payload=None):
            if '/commits?' in endpoint:return [{'sha':'abc'}]
            if payload is None:
                import base64
                return {'sha':'b' * 40,'content':base64.b64encode(json.dumps(feed).encode()).decode()}
            puts.append(payload)
            if len(puts)==1:
                feed['items'].append(dict(item,id='another'))
                raise RuntimeError('서비스 연결 확인')
            import base64
            feed.update(json.loads(base64.b64decode(payload['content'])))
            raise RuntimeError('서비스 연결 확인')
        with patch.object(publisher,'gh',gh), patch.object(publisher.time,'sleep'):
            self.assertEqual(publisher.push_feed(item),'abc')
        self.assertEqual([x['id'] for x in feed['items']],['another',item['id']])
        self.assertEqual(len(puts),2)

    def test_redact_local_email(self):
        self.assertEqual(review.snippet('문의 person123@example.com'), '문의 [개인정보]')

if __name__=='__main__':
    unittest.main()
