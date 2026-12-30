# SPDX-License-Identifier: MIT
"""Bilingual macOS resources, version reporting and generated product packaging."""
import json
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[2]
LANGUAGES = ROOT / 'apps/macos/Localization'


class LanguageTests(unittest.TestCase):
    def table(self, language):
        data = {}
        source = LANGUAGES / (language + '.lproj') / 'Localizable.strings'
        for line in source.read_text().splitlines():
            if not line.strip() or line.startswith('/*'):
                continue
            key, value = map(json.loads, line.removesuffix(';').split(' = ', 1))
            self.assertNotIn(key, data)
            self.assertTrue(value.strip(), key)
            self.assertEqual(re.findall(r'%(@|lld)', key), re.findall(r'%(@|lld)', value), key)
            data[key] = value
        return data

    def test_keys_and_interpolation(self):
        zh, en = self.table('zh-Hans'), self.table('en')
        self.assertEqual(set(zh), set(en))
        self.assertTrue(all(k == v for k, v in zh.items()))
        self.assertFalse(any(re.search('[一-龥]', text) for text in en.values()))
        self.assertFalse(any('语言跟随 Mac' in key or '跟随 macOS。' in key for key in en))
        for key in ['策略', '直连', '代理', '关闭', '查看全部 %lld 条规则', '分流已关闭', '语言', '仅更改 VPN Splitter 的显示语言。', '本地构建 · 需确认', '资源异常 · 需确认',
                    '无签名 · 规则将停用', '确认这些应用的使用范围？', '确认并保存', '复制版本信息', '规则', '未匹配的连接', '试算', '规则测试', '开始测试', '试试优先',
                    '确认更改方案顺序？', '应用此顺序…', '搜索规则，或输入一句话', '处理规则…', '网络有变化',
                    '已下发 %lld 条规则 · %@ 试用', '第 %lld 条「%@」', '导入规则…', '查网站走哪条路…']:
            self.assertIn(key, en)

    def test_both_builds_package_the_languages(self):
        for script in ['build.py', 'flow_project.py']:
            plan = (ROOT / 'tools/external' / script).read_text()
            for word in ['CFBundleDevelopmentRegion', 'CFBundleLocalizations', 'zh-Hans', 'en', 'apps/macos/Localization']:
                self.assertIn(word, plan)
        for locale in ['zh-Hans', 'en']:
            text = (LANGUAGES / (locale + '.lproj') / 'InfoPlist.strings').read_text()
            self.assertIn('NSSystemExtensionUsageDescription', text)
