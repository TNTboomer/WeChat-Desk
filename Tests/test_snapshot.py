import datetime as dt
import hashlib
import json
from pathlib import Path
import sqlite3
from tempfile import TemporaryDirectory
import unittest
from contextlib import closing
import snapshot as av

class Cases(unittest.TestCase):
    def setUp(self):
        temp=TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.top=Path(temp.name)
        self.out=self.top/'records.jsonl'
        self.folder=self.make('one','第一份')
    def make(self, label, value):
        root=self.top/label
        root.mkdir()
        group='a@chatroom'
        self.t='Msg_'+hashlib.md5(group.encode()).hexdigest()
        with closing(sqlite3.connect(root/'contact.db')) as c:
            c.execute("create table contact(username,remark,nick_name)")
            c.execute("insert into contact values(?,?,?)",(group,'示例群','读书会'))
            c.commit()
        for num in (0,1):
            with closing(sqlite3.connect(root/('message_%s.db'%num))) as c:
                c.execute('create table '+self.t+'(server_id,local_id,create_time,local_type,message_content)')
                c.execute('insert into '+self.t+' values(?,?,?,?,?)',(2**60+1,1,1717171717,1,'demo:\n'+value))
                c.execute('insert into '+self.t+' values(?,?,?,?,?)',(3,2,1717171718,3,'PHOTO'))
                c.commit()
        return root
    def test_isolation(self):
        for src,root,body in [('A',self.folder,'第一份'),('B',self.make('two','第二份'),'第二份')]:
            path=self.top/(src+'.jsonl')
            self.assertEqual(av.export(root,src,path,'读书'),(1,1))
            v=json.loads(path.read_text())
            self.assertEqual((v['source'],v['text'],v['server_id']),(src,body,str(2**60+1)))
            self.assertFalse(path.stat().st_mode & 0o077)
    def test_nested_layout(self):
        for f in list(self.folder.iterdir()):
            sub=self.folder/f.stem.split('_')[0]
            sub.mkdir(exist_ok=True)
            f.rename(sub/f.name)
        self.assertEqual(av.export(self.folder,'A',self.out),(1,1))
    def test_changed_content(self):
        with closing(sqlite3.connect(self.folder/'message_1.db')) as c:
            c.execute('update '+self.t+' set message_content="edited"')
            c.commit()
        self.assertRaisesRegex(ValueError,'冲突',av.export,self.folder,'A',self.out)
        self.assertFalse(self.out.exists())
    def test_non_sqlite(self):
        (self.folder/'message_1.db').write_bytes(b'not a readable db')
        self.assertRaisesRegex(ValueError,'未尝试解密',av.export,self.folder,'A',self.out)
    def test_wal(self):
        (self.folder/'message_1.db-wal').write_bytes(b'busy')
        self.assertRaisesRegex(ValueError,'事务',av.export,self.folder,'A',self.out)
    def test_gap(self):
        (self.folder/'message_1.db').rename(self.folder/'message_2.db')
        self.assertRaisesRegex(ValueError,'连续',av.export,self.folder,'A',self.out)
    def test_no_empty(self):
        self.assertRaises(ValueError,av.export,self.folder,'A',self.out,'missing')
        self.assertRaises(ValueError,av.export,self.folder,'A',self.out,'',dt.date(2030,1,1))
        self.assertFalse(self.out.exists())
    def test_no_replace(self):
        self.out.write_text('preserve')
        self.assertRaises(ValueError,av.export,self.folder,'A',self.out)
        self.assertEqual(self.out.read_text(),'preserve')
    def test_no_symlink(self):
        f=self.folder/'message_1.db'
        other=self.top/'other.db'
        f.rename(other)
        f.symlink_to(other)
        self.assertRaises(ValueError,av.export,self.folder,'A',self.out)
    def test_contacts(self):
        key='Msg_'+hashlib.md5(b'friend').hexdigest()
        with closing(sqlite3.connect(self.folder/'contact.db')) as c:
            c.execute("insert into contact values('friend','联系人','test')")
            c.commit()
        with closing(sqlite3.connect(self.folder/'message_0.db')) as c:
            c.execute('create table '+key+'(server_id,local_id,create_time,local_type,message_content)')
            c.execute('insert into '+key+' values(?,?,?,?,?)',(17,2,1717171800,1,'hello:\nworld'))
            c.commit()
        report={}
        self.assertEqual(av.export(self.folder,'A',self.out,'联系人',contacts=True,report=report),(1,0))
        row=json.loads(self.out.read_text())
        self.assertEqual(row['text'],'hello:\nworld')
        self.assertEqual(report['latest'],row['time'])

    def test_recent_only_chosen(self):
        other = self.make('other', '不同的账号')
        self.assertEqual([r['text'] for r in av.recent(other, 'B')], ['不同的账号'])
        self.assertEqual([r['text'] for r in av.recent(self.folder, 'A')], ['第一份'])
        self.assertEqual(av.recent(self.folder, 'A', '不存在'), [])
        self.assertRaises(ValueError, av.recent, self.top, '不存在')
        self.assertFalse(self.out.exists())

    def test_recent_sorted_across_shards(self):
        for n in (0,1):
            with closing(sqlite3.connect(self.folder/('message_%s.db'%n))) as c:
                for i in range(n,140,2):
                    c.execute('insert into '+self.t+' values(?,?,?,?,?)',(i+100, i+10, 1717171900+i, 1, str(i)))
                c.commit()
        rows=av.recent(self.folder, 'work')
        self.assertEqual([int(r['text']) for r in rows],list(range(139,89,-1)))

    def test_recent_rejects_busy(self):
        (self.folder/'message_0.db-wal').write_bytes(b'busy')
        self.assertRaises(ValueError,av.recent,self.folder,'A')
