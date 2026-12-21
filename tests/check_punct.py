#!/usr/bin/env python3
"""扫描 L10n.t("中文", "English")：
1. 第一个参数（中文）出现「中文字符 + 半角标点」报错（保留原规则）。
2. 第二个参数（英文）出现 CJK 字符或全角标点报错（允许显式语言名如「中文」）。
3. 任一参数出现旧品牌名 PopBar 报错。
4. 第二个参数出现英式拼写 cancelled / Cancelled 报错。
"""
import re, sys, pathlib

CJK = re.compile(r'[一-鿿㐀-䶿]')
FULLWIDTH_PUNCT = re.compile(r'[，。：；！？（）【】「」『』、]')
PUNCT = ',.:;!?'
ALLOW_EN_CJK = {'中文', '简体中文', '繁体中文', '日本語', '한국어'}
BRAND_RE = re.compile(r'\bPopBar\b')
BRITISH_CANCEL_RE = re.compile(r'\b[Cc]ancelled\b')

def parse_literal(src, i):
    """src[i] 是开头的引号；返回 (顶层文本片段列表, 结束位置)"""
    assert src[i] == '"'
    i += 1
    depth = 0
    top = []
    buf = ''
    while i < len(src):
        c = src[i]
        if depth == 0:
            if c == '\\' and i + 1 < len(src):
                if src[i + 1] == '(':
                    top.append(buf); buf = ''
                    depth = 1; i += 2; continue
                buf += src[i:i + 2]; i += 2; continue
            if c == '"':
                top.append(buf)
                return top, i + 1
            buf += c
        else:
            if c == '(':
                depth += 1
            elif c == ')':
                depth -= 1
            elif c == '"':
                j = i + 1
                while j < len(src) and src[j] != '"':
                    j += 2 if src[j] == '\\' else 1
                i = j
        i += 1
    return top, i

def skip_ws_and_comma(src, i):
    while i < len(src) and src[i] in ' \t\r\n':
        i += 1
    if i < len(src) and src[i] == ',':
        i += 1
        while i < len(src) and src[i] in ' \t\r\n':
            i += 1
    return i

def main(root):
    bad = 0
    for path in sorted(pathlib.Path(root).rglob('*.swift')):
        src = path.read_text(encoding='utf-8')
        for m in re.finditer(r'L10n\.t\(\s*"', src):
            start = m.end() - 1
            if src[start - 1:start + 3] == '""""':
                continue
            zh_parts, end1 = parse_literal(src, start)
            line = src.count('\n', 0, start) + 1
            # 1) ZH halfwidth punctuation after CJK
            for part in zh_parts:
                for k in range(1, len(part)):
                    if part[k] in PUNCT and CJK.match(part[k - 1]):
                        print(f'  ✗ {path}:{line} 「{part[max(0, k - 6):k + 4]}」中文后用了半角「{part[k]}」')
                        bad += 1
                        break
            # 2) ZH old brand
            zh_text = ''.join(zh_parts)
            if BRAND_RE.search(zh_text):
                print(f'  ✗ {path}:{line} 中文文案仍含旧品牌名 PopBar：「{zh_text[:40]}」')
                bad += 1
            # Parse second arg if it is a string literal
            arg2 = skip_ws_and_comma(src, end1)
            if arg2 < len(src) and src[arg2] == '"' and src[arg2:arg2 + 3] != '"""':
                en_parts, _ = parse_literal(src, arg2)
                en_text = ''.join(en_parts)
                # 3) EN old brand
                if BRAND_RE.search(en_text):
                    print(f'  ✗ {path}:{line} 英文文案仍含旧品牌名 PopBar：「{en_text[:50]}」')
                    bad += 1
                # 4) EN British cancelled
                if BRITISH_CANCEL_RE.search(en_text):
                    print(f'  ✗ {path}:{line} 英文文案使用了英式拼写 cancelled：「{en_text[:50]}」')
                    bad += 1
                # 5) EN CJK or fullwidth punctuation
                for part in en_parts:
                    if part.strip() in ALLOW_EN_CJK:
                        continue
                    fw = FULLWIDTH_PUNCT.search(part)
                    cj = CJK.search(part)
                    if fw or cj:
                        hit = fw.group(0) if fw else cj.group(0)
                        print(f'  ✗ {path}:{line} 英文文案含中文或全角标点「{hit}」：「{part[:50]}」')
                        bad += 1
                        break
    if bad == 0:
        print('  ✓ L10n.t 中英文文案、标点、品牌名与美式拼写检查通过')
    return bad

if __name__ == '__main__':
    sys.exit(1 if main(sys.argv[1] if len(sys.argv) > 1 else 'Sources') else 0)
