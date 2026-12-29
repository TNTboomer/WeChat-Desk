import csv
import datetime as dt
import json
from pathlib import Path
import tempfile
import unittest
import snapshot


class ArchiveImport(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.path = self.root / 'sample.jsonl'
        self.out = self.root / 'filtered.jsonl'
        self.base = dict(source='Second', account='B', group='示例合作群', text='仅供测试',
                         time='2026-12-26T18:00:00Z', server_id=2**60+1)

    def save(self,*rows):
        self.path.write_text(''.join(json.dumps(r)+'\n' for r in rows))

    def test_identity_and_round_trip(self):
        self.save(self.base,self.base)
        date = dt.date(2026,12,27)
        self.assertEqual(snapshot.export(self.path,'custom',self.out,'合作',date,date,
                                         expected=['Second']),(1,1))
        row = json.loads(self.out.read_text())
        self.assertEqual((row['source'],row['account'],row['server_id']),('Second','B',str(2**60+1)))
        self.assertEqual(row['time'],'2026-12-27T02:00:00+08:00')
        self.assertFalse(self.out.stat().st_mode & 0o077)
        self.assertEqual(snapshot.recent(self.out,'other'),[row])

    def test_wrong_source(self):
        self.save(self.base)
        self.assertRaisesRegex(ValueError,'标签',snapshot.recent,self.path,'test',expected=['First'])

    def test_mixed_outside_filter(self):
        self.save(self.base,dict(self.base,account='A',group='无关内容'))
        self.assertRaisesRegex(ValueError,'多个来源',snapshot.export,self.path,'test',self.out,'合作')
        self.assertFalse(self.out.exists())

    def test_conflict(self):
        self.save(self.base,dict(self.base,text='另一个版本'))
        self.assertRaisesRegex(ValueError,'冲突',snapshot.recent,self.path,'test')

    def test_csv(self):
        path=self.root/'records.csv'
        with path.open('w',encoding='utf-8-sig',newline='') as f:
            w=csv.writer(f)
            w.writerow(['导出账号名称','会话名称','完整本地时间','内容','类型'])
            w.writerow(['Second','合作','2026-12-27 02:00:00','第一行\n第二行','文本'])
        self.assertEqual(snapshot.recent(path,'test')[0]['text'],'第一行\n第二行')

    def test_json_and_sort(self):
        path=self.root/'records.json'
        path.write_text(json.dumps([dict(self.base,server_id=i+1,
            time='2026-12-26T18:00:%02dZ'%i) for i in range(60)]))
        rows=snapshot.recent(path,'test')
        self.assertEqual(len(rows),50)
        self.assertEqual(rows[0]['server_id'],'60')

    def test_empty_or_nontext_does_not_export(self):
        for row in [dict(self.base,text='  '),dict(self.base,kind='图片')]:
            self.save(row)
            self.assertRaisesRegex(ValueError,'未找到',snapshot.export,self.path,'test',self.out)
            self.assertFalse(self.out.exists())

    def test_no_source(self):
        self.save(dict(self.base,account='',source=''))
        self.assertRaisesRegex(ValueError,'缺少来源',snapshot.recent,self.path,'test')

    def test_no_partial_preview(self):
        self.save(self.base)
        with self.path.open('a') as f:
            f.write('{"incomplete":')
        self.assertRaisesRegex(ValueError,'格式错误',snapshot.recent,self.path,'test')
