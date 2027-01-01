"""Tests for WeChat Desk v1.0.0 modules: msg_parser, report 1.0 edition, doctor CLI, MCP 1.0."""
from __future__ import annotations

import datetime as dt
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

import msg_parser
import mcp_server
import report_engine


class V10FeatureTests(unittest.TestCase):
    def test_01_msg_parser_cleans_all_common_types(self) -> None:
        # Group prefix
        self.assertEqual(msg_parser.format_message_text("wxid_1:\n大家好", 1, is_group=True), "大家好")

        # Quote / reply
        q_xml = "<msg><appmsg><title>收到！</title><type>57</type><refermsg><content>明晚聚餐</content></refermsg></appmsg></msg>"
        self.assertEqual(msg_parser.format_message_text(q_xml, 49), "收到！（回复：明晚聚餐）")

        # File, link, forward, transfer, red packet, mini-program
        self.assertEqual(msg_parser.format_message_text("<msg><appmsg><type>6</type><title>预算.xlsx</title></appmsg></msg>", 49), "[文件] 预算.xlsx")
        self.assertEqual(msg_parser.format_message_text("<msg><appmsg><type>5</type><title>好文章</title></appmsg></msg>", 49), "[链接] 好文章")
        self.assertEqual(msg_parser.format_message_text("<msg><appmsg><type>19</type><title>群聊记录</title></appmsg></msg>", 49), "[合并转发] 群聊记录")
        self.assertEqual(msg_parser.format_message_text("<msg><appmsg><type>2000</type><feedesc>￥66.00</feedesc></appmsg></msg>", 49), "[转账] ￥66.00")
        self.assertEqual(msg_parser.format_message_text("<msg><appmsg><type>2001</type><sendertitle>生日快乐</sendertitle></appmsg></msg>", 49), "[红包] 生日快乐")
        self.assertEqual(msg_parser.format_message_text("<msg><appmsg><type>33</type><sourcedisplayname>外卖</sourcedisplayname><title>下单成功</title></appmsg></msg>", 49), "[外卖] 下单成功")

        # System & revoke
        sys_xml = "<sysmsg><sysmsgtemplate><content_template><template>${from} 拍了拍你</template></content_template></sysmsgtemplate></sysmsg>"
        self.assertIn("拍了拍你", msg_parser.format_message_text(sys_xml, 10000))
        rev_xml = "<sysmsg type=\"revokemsg\"><revokemsg><replacemsg>\"小王\" 撤回了一条消息</replacemsg></revokemsg></sysmsg>"
        self.assertIn("撤回了一条消息", msg_parser.format_message_text(rev_xml, 10002))

        # Location & contact card
        self.assertEqual(msg_parser.format_message_text("<msg><location label=\"西湖\"/></msg>", 48), "[位置] 西湖")
        self.assertEqual(msg_parser.format_message_text("<msg nickname=\"张三\"/>", 42), "[名片] 张三")

        # Keyword filter excludes XML and placeholders
        self.assertTrue(msg_parser.is_clean_keyword_text("周末去杭州玩", 1))
        self.assertFalse(msg_parser.is_clean_keyword_text("[图片]", 3))
        self.assertFalse(msg_parser.is_clean_keyword_text("<msg/>", 1))

    def test_02_report_v10_heatmap_archetype_analogy_darkmode_and_easter_egg(self) -> None:
        rows = []
        base = dt.datetime(2026, 6, 1, 1, 30, tzinfo=dt.timezone(dt.timedelta(hours=8)))
        for i in range(40):
            ts = base + dt.timedelta(days=i % 20, hours=0 if i < 30 else 12)
            rows.append({
                "time": ts.isoformat(),
                "conversation": "夜聊小分队",
                "is_self": (i % 2 == 0),
                "msg_type": 1,
                "kind": "文本",
                "text": "深夜写代码好爽 SwiftUI 玻璃质感" if i % 2 == 0 else "早点睡明天继续迭代",
            })
        stats = report_engine.compute_report_stats(rows, title="2026 年度回顾", owner_label="极客测试号")
        self.assertEqual(stats["archetype"]["title"], "深夜思想家")
        self.assertTrue(stats["analogy"])
        doc = report_engine.render_report_html(stats)
        self.assertIn('class="heatmap"', doc)
        self.assertIn('class="wordcloud"', doc)
        self.assertIn("prefers-color-scheme: dark", doc)
        self.assertIn("console.log", doc)
        self.assertNotIn("https://", doc)
        self.assertNotIn("http://", doc)

    def test_03_mcp_and_doctor_cli_report_100(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            init = mcp_server.handle_rpc({"jsonrpc": "2.0", "id": 1, "method": "initialize"}, Path(tmp))
            self.assertEqual(init["result"]["serverInfo"]["version"], "1.0.0")

        cli = Path(__file__).resolve().parent.parent / "scripts" / "desk_cli.py"
        proc = subprocess.run([sys.executable, "-I", "-B", str(cli), "doctor"], capture_output=True, text=True, check=True)
        payload = json.loads(proc.stdout)
        self.assertTrue(payload["ok"])
        self.assertIn(payload["version"], ("1.0.0", "2.0.0"))
        self.assertIn("sqlcipher", payload["env"])


if __name__ == "__main__":
    unittest.main()
