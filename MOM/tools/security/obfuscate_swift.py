#!/usr/bin/env python3
"""Swift 源码构建期标识符混淆：跨文件一致替换类型名与项目内方法名，跳过字符串/注释。"""
import hashlib
import json
import os
import re
import secrets
import sys

KEYWORDS = {
    "class", "struct", "enum", "actor", "protocol", "func", "var", "let", "subscript",
    "init", "deinit", "typealias", "associatedtype", "extension", "import", "in", "as",
    "is", "where", "for", "while", "repeat", "if", "else", "switch", "case", "default",
    "return", "throw", "throws", "rethrows", "try", "catch", "do", "defer", "guard",
    "break", "continue", "fallthrough", "public", "private", "fileprivate", "internal",
    "open", "final", "static", "mutating", "nonmutating", "convenience", "required",
    "override", "dynamic", "lazy", "weak", "unowned", "async", "await", "some", "any",
    "self", "Self", "super", "nil", "true", "false", "operator", "precedencegroup",
    "macro", "consume", "borrowing", "consuming", "nonisolated", "isolated", "sending",
}

EXCLUDE_NAMES = {
    "CodingKeys", "MOMApp", "MOMSceneDelegate", "App", "SceneDelegate",
    "AppDelegate", "PreviewProvider", "Coordinator",
}


SDK_TYPES = {
    "State", "Binding", "ObservedObject", "StateObject", "EnvironmentObject", "Environment",
    "Published", "AppStorage", "SceneStorage", "FocusState", "FetchRequest", "Coordinator",
    "Entry", "Request", "Response", "Session", "Task", "Result", "Error", "View", "App",
    "Scene", "Window", "Color", "Font", "Image", "Text", "Label", "Button", "List",
    "Section", "Form", "Group", "Stack", "Picker", "Toggle", "Menu", "Link", "Sheet",
    "Alert", "Animation", "Transition", "Shape", "Path", "Gradient", "Material",
    "Notification", "URL", "URLRequest", "URLResponse", "URLSession", "Data", "Date",
    "String", "Int", "Double", "Bool", "Array", "Dictionary", "Set", "Optional", "Key",
    "Lease", "PortBox", "Box", "Model", "Store", "Cache", "Client", "Service", "Manager",
    "Item", "Page", "Cell", "Row", "Card", "Header", "Footer", "Content", "State",
    "Context", "Target", "Action", "Event", "Option", "Options", "Config", "Settings",
    "Snapshot", "Record", "Message", "Payload", "Route", "Source", "Value", "Values",
    "Token", "Result", "Status", "Type", "Kind", "Mode", "Style", "Theme", "Size",
}

PREFERRED_METHODS = {
    "requestTicket", "unlockSource", "fetchSourcesFromCloud", "fetchSourcesDirect",
    "parseTicketError", "fetchAccountSummary", "invalidateSession", "seedURL", "importSeed",
    "decodePackage", "hubAccessKey", "cloudBaseURLString", "cloudFallbackURLString",
    "hubBaseURL", "updateRepository", "checkEnvironment", "quickCheck", "markTampered",
    "auditFull", "verifyBinaryText", "verifyBundleSealAndFiles", "bundledKey",
}

METHOD_TOKENS = ("Hub", "hub", "Cloud", "cloud", "Integrity", "integrity", "Vault", "vault",
                 "Ticket", "ticket", "Unlock", "unlock", "Seed", "seed", "Peach", "Jav",
                 "LTX", "GoSpeed", "Flash", "Box", "Huangguo", "BuyGua", "MOM", "TLS")

EXCLUDE_FUNCS = {
    "makeUIView", "updateUIView", "dismantleUIView", "makeUIViewController",
    "updateUIViewController", "dismantleUIViewController", "makeNSView", "updateNSView",
    "dismantleNSView", "makeCoordinator", "makeBody", "makeCache", "sizeThatFits",
    "placeSubviews", "transitionDuration", "animateTransition", "interruptibleAnimator",
    "isEqual", "isKind", "respondsToSelector", "methodSignatureForSelector",
    "forwardInvocation", "doesNotRecognizeSelector", "classForCoder",
    "replacementObjectForCoder", "awakeFromNib", "prepareForInterfaceBuilder",
    "encodeWithCoder", "initWithCoder", "valueForKey", "setValue", "observeValue",
    "willChangeValue", "didChangeValue", "mutableCopy", "copyWithZone",
    "preferredFocusEnvironments", "shouldUpdateFocusInContext", "didUpdateFocusInContext",
    "canBecomeFocused", "didUpdateFocus", "willUpdateFocus",
}


def tokenize(text):
    """返回 (tokens, strings)；tokens 为 (start,end,kind,value)，kind in code/string/comment。"""
    tokens = []
    strings = []
    i = 0
    n = len(text)
    while i < n:
        c = text[i]
        if c.isspace():
            i += 1
            continue
        if c == '/' and i + 1 < n and text[i + 1] == '/':
            j = text.find('\n', i)
            if j < 0:
                j = n
            tokens.append((i, j, "comment", text[i:j]))
            i = j
            continue
        if c == '/' and i + 1 < n and text[i + 1] == '*':
            depth = 1
            j = i + 2
            while j < n and depth > 0:
                if text.startswith('/*', j):
                    depth += 1
                    j += 2
                elif text.startswith('*/', j):
                    depth -= 1
                    j += 2
                else:
                    j += 1
            tokens.append((i, j, "comment", text[i:j]))
            i = j
            continue
        # raw string: #"..."# / #"""..."""#
        if c == '#':
            hashes = 0
            j = i
            while j < n and text[j] == '#':
                hashes += 1
                j += 1
            if j < n and text[j] == '"':
                quote = '"""' if text.startswith('"""', j) else '"'
                start = i
                k = j + len(quote)
                closing = quote + ('#' * hashes)
                while k < n:
                    if text.startswith(closing, k):
                        k += len(closing)
                        break
                    k += 1
                raw = text[start:k]
                tokens.append((start, k, "string", raw))
                strings.append(raw)
                i = k
                continue
        if c == '"':
            quote = '"""' if text.startswith('"""', i) else '"'
            k = i + len(quote)
            lit_start = k
            while k < n:
                if text.startswith(quote, k):
                    if k > lit_start:
                        seg = text[lit_start:k]
                        tokens.append((lit_start, k, "string", seg))
                        strings.append(seg)
                    k += len(quote)
                    break
                if text[k] == '\\':
                    if k + 1 < n and text[k + 1] == '(':
                        if k > lit_start:
                            seg = text[lit_start:k]
                            tokens.append((lit_start, k, "string", seg))
                            strings.append(seg)
                        depth = 1
                        p = k + 2
                        expr_start = p
                        while p < n and depth > 0:
                            ch = text[p]
                            if ch == '"':
                                q = '"""' if text.startswith('"""', p) else '"'
                                p += len(q)
                                while p < n:
                                    if text[p] == '\\':
                                        p += 2
                                        continue
                                    if text.startswith(q, p):
                                        p += len(q)
                                        break
                                    p += 1
                                continue
                            if ch == '(':
                                depth += 1
                            elif ch == ')':
                                depth -= 1
                                if depth == 0:
                                    break
                            p += 1
                        expr = text[expr_start:p]
                        sub_tokens, sub_strings = tokenize(expr)
                        for a, b, kind, val in sub_tokens:
                            tokens.append((a + expr_start, b + expr_start, kind, val))
                        strings.extend(sub_strings)
                        k = p + 1 if p < n else p
                        lit_start = k
                        continue
                    k += 2
                    continue
                k += 1
            else:
                if lit_start < n:
                    seg = text[lit_start:n]
                    tokens.append((lit_start, n, "string", seg))
                    strings.append(seg)
            i = k
            continue
        if c == '`':
            j = text.find('`', i + 1)
            if j < 0:
                j = n - 1
            tokens.append((i, j + 1, "code", text[i:j + 1]))
            i = j + 1
            continue
        if c.isalpha() or c == '_':
            j = i + 1
            while j < n and (text[j].isalnum() or text[j] == '_'):
                j += 1
            tokens.append((i, j, "code", text[i:j]))
            i = j
            continue
        if c.isdigit():
            j = i + 1
            while j < n and (text[j].isalnum() or text[j] in '._'):
                j += 1
            tokens.append((i, j, "code", text[i:j]))
            i = j
            continue
        tokens.append((i, i + 1, "code", c))
        i += 1
    return tokens, strings


def masked_code(text, tokens):
    """把字符串与注释内容清空，只保留代码，保持偏移不变。"""
    chars = list(text)
    for start, end, kind, _ in tokens:
        if kind in ("string", "comment"):
            for i in range(start, end):
                if chars[i] != '\n':
                    chars[i] = ' '
    return ''.join(chars)


def string_words(strings):
    joined = "\n".join(strings)
    return set(re.findall(r'[A-Za-z_][A-Za-z0-9_]*', joined))


def build_map(root):
    swift_files = []
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames.sort()
        for name in sorted(filenames):
            if name.endswith('.swift'):
                swift_files.append(os.path.join(dirpath, name))

    parsed = {}
    all_strings = []
    occurrences = {}
    property_names = set()
    decls = {}  # name -> list of (kind, file, context)
    for path in swift_files:
        text = open(path, encoding='utf-8').read()
        tokens, strings = tokenize(text)
        parsed[path] = (text, tokens)
        all_strings.extend(strings)
        for start, end, kind, value in tokens:
            if kind == 'code' and re.match(r'^[A-Za-z_][A-Za-z0-9_]*$', value):
                occurrences[value] = occurrences.get(value, 0) + 1
        masked = masked_code(text, tokens)
        for m in re.finditer(r'\b(?:var|let)\s+([A-Za-z_][A-Za-z0-9_]*)', masked):
            property_names.add(m.group(1))
        for m in re.finditer(r'\b(class|struct|enum|actor|protocol)\s+([A-Za-z_][A-Za-z0-9_]*)', masked):
            kw, name = m.group(1), m.group(2)
            if name in KEYWORDS or name in ('func', 'var', 'let', 'subscript', 'init', 'typealias'):
                continue
            ctx = masked[max(0, m.start() - 160):m.start()]
            decls.setdefault(name, []).append(('type', kw, ctx))
        for m in re.finditer(r'\bfunc\s+([A-Za-z_][A-Za-z0-9_]*)', masked):
            name = m.group(1)
            if name in KEYWORDS:
                continue
            ctx = masked[max(0, m.start() - 160):m.start()]
            decls.setdefault(name, []).append(('func', 'func', ctx))

    words_in_strings = string_words(all_strings)
    for sw in swift_files:
        text, tokens = parsed[sw]
        # string interpolation 中的代码不会参与重命名，因此整串出现过的标识符统一排除
        # （保守策略：宁可少改，不在插值里留下旧名导致编译失败）。

    def has_excluded_attr(ctx):
        tail = ctx[-180:]
        return any(x in tail for x in ('@objc', 'override', 'dynamic', '@NSManaged', '@IBAction',
                                       '@IBOutlet', '@IBSegueAction', '@objcMembers'))

    candidates = {}
    type_count = 0
    func_count = 0
    for name, entries in decls.items():
        if name in KEYWORDS or name in EXCLUDE_NAMES or name.startswith('_'):
            continue
        if name in words_in_strings:
            continue
        kinds = {e[0] for e in entries}
        if 'type' in kinds:
            if len(name) < 4 or name in SDK_TYPES:
                continue
            if name.endswith('CodingKeys') or name == 'CodingKeys':
                continue
            # 仅当名字自身是明确的类型声明且未遇 @objc/override 上下文
            if any(has_excluded_attr(e[2]) and 'objc' in e[2] for e in entries if e[0] == 'type'):
                continue
            # 若同名 token 还作为属性/枚举 case 声明，说明会与成员访问混淆，跳过
            if name in property_names:
                continue
            candidates[name] = 'type'
            type_count += 1
        elif 'func' in kinds and len(kinds) == 1:
            if name in property_names or name in EXCLUDE_FUNCS or len(name) < 6:
                continue
            if name not in PREFERRED_METHODS and not any(tok in name for tok in METHOD_TOKENS):
                continue
            # 避免与 SwiftUI/UIKit 同名成员冲突：只处理项目专有语义的方法名
            if any(has_excluded_attr(e[2]) for e in entries):
                continue
            if occurrences.get(name, 0) < 2 or occurrences.get(name, 0) > 1500:
                continue
            candidates[name] = 'func'
            func_count += 1

    salt = secrets.token_hex(8)
    used = set(occurrences.keys())
    mapping = {}
    for name, kind in sorted(candidates.items()):
        digest = hashlib.sha256((salt + ':' + name).encode()).hexdigest()
        if kind == 'type':
            new_name = 'Z' + digest[:11]
        else:
            new_name = 'm' + digest[:11]
        while new_name in used:
            digest = hashlib.sha256((salt + new_name).encode()).hexdigest()
            new_name = ('Z' if kind == 'type' else 'm') + digest[:11]
        used.add(new_name)
        mapping[name] = new_name

    renamed_files = {}
    for path in swift_files:
        text, tokens = parsed[path]
        out = []
        last = 0
        for start, end, kind, value in tokens:
            if kind != 'code':
                continue
            bare = value[1:-1] if value.startswith('`') and value.endswith('`') else value
            if bare in mapping and value == bare:
                out.append(text[last:start])
                out.append(mapping[bare])
                last = end
        out.append(text[last:])
        new_text = ''.join(out)
        digest = hashlib.sha256((salt + ':' + os.path.relpath(path, root)).encode()).hexdigest()[:10]
        new_path = os.path.join(os.path.dirname(path), 's' + digest + '.swift')
        renamed_files[path] = (new_path, new_text)

    for path, (new_path, new_text) in renamed_files.items():
        os.remove(path)
        with open(new_path, 'w', encoding='utf-8') as f:
            f.write(new_text)
    encrypted_strings, string_boxes = encrypt_strings_tree(root)
    return {
        "swift_files": len(swift_files),
        "renamed_types": type_count,
        "renamed_funcs": func_count,
        "total_renamed_identifiers": len(mapping),
        "encrypted_strings": encrypted_strings,
        "string_boxes": string_boxes,
        "salt": salt,
    }


def obfuscate_tree(src_root):
    stats = build_map(src_root)
    print(json.dumps(stats, ensure_ascii=False))
    return stats



# ---- 通用 Swift 字符串字面量构建期加密 ----

STRING_BOX_TEMPLATE = '''import Foundation

@_silgen_name("mom_core_string_decode")
private func momStrCoreDecode(_ enc: UnsafePointer<UInt8>,
                              _ mask: UnsafePointer<UInt8>,
                              _ len: Int,
                              _ mult: UInt32,
                              _ out: UnsafeMutablePointer<CChar>,
                              _ cap: Int)

enum MOMStrBox {
    @inline(never)
    static func open(_ enc: [UInt8], _ mask: [UInt8], _ mult: Int) -> String {
        let capacity = enc.count + 1
        let out = UnsafeMutablePointer<CChar>.allocate(capacity: capacity)
        defer { out.deallocate() }
        enc.withUnsafeBytes { encRaw in
            mask.withUnsafeBytes { maskRaw in
                guard let ep = encRaw.bindMemory(to: UInt8.self).baseAddress,
                      let mp = maskRaw.bindMemory(to: UInt8.self).baseAddress else { return }
                momStrCoreDecode(ep, mp, enc.count, UInt32(truncatingIfNeeded: mult), out, capacity)
            }
        }
        return String(cString: out)
    }
}
'''


def _encode_literal(text):
    data = text.encode("utf-8")
    mask = [secrets.randbelow(256) for _ in range(16)]
    mult = secrets.randbelow(200) + 17
    enc = [b ^ mask[i % 16] ^ ((i * mult + 0x5A) & 0xFF) for i, b in enumerate(data)]
    return "MOMStrBox.open([%s],[%s],%d)" % (
        ",".join(str(x) for x in enc), ",".join(str(x) for x in mask), mult
    )


def _line_spans(line):
    """返回一行中可替换的简单字符串字面量 (start, end, inner) 与注释前代码。"""
    spans = []
    i = 0
    n = len(line)
    while i < n:
        c = line[i]
        if c == '/' and i + 1 < n and line[i + 1] == '/':
            break
        if c == '"':
            if line.startswith('"""', i):
                return []
            j = i + 1
            escaped = False
            closed = False
            while j < n:
                ch = line[j]
                if escaped:
                    escaped = False
                    j += 1
                    continue
                if ch == '\\':
                    escaped = True
                    j += 1
                    continue
                if ch == '"':
                    closed = True
                    break
                j += 1
            if not closed:
                return []
            inner = line[i + 1:j]
            spans.append((i, j + 1, inner))
            i = j + 1
            continue
        i += 1
    return spans


def _transform_line(line):
    if '\\(' in line:
        return line, 0
    stripped = line.lstrip()
    if not stripped or stripped.startswith(('//', '/*', '*', '@', '#')):
        return line, 0
    if '"""' in line or '#"' in line:
        return line, 0
    if 'case ' in line or '@available' in line or '@AppStorage' in line or '@SceneStorage' in line:
        return line, 0
    if 'MOM_SEAL_' in line or 'MOM_SEAL_TEXT_SHA256_' in line:
        return line, 0
    spans = _line_spans(line)
    if not spans:
        return line, 0
    out = []
    last = 0
    count = 0
    for start, end, inner in spans:
        if not inner or '\\' in inner or '\n' in inner or '\r' in inner:
            continue
        # 跳过纯空白/单字符占位与明显需要编译期字面量的上下文
        if len(inner) < 2:
            continue
        prefix = line[:start]
        # 默认参数值中的字符串不能调用模块内 helper（含 = URL(string: "...") 等嵌套表达式）
        if not re.search(r'\b(?:let|var)\b', prefix):
            if prefix.rstrip().endswith('=') and ':' in prefix:
                continue
            if re.search(r'(?:^|[(,])\s*[A-Za-z_]\w*\s*:\s*[^=,()]+?=', prefix):
                continue
        out.append(line[last:start])
        out.append(_encode_literal(inner))
        last = end
        count += 1
    if count == 0:
        return line, 0
    out.append(line[last:])
    return ''.join(out), count


def encrypt_strings_tree(root):
    total = 0
    modules = 0
    for module in sorted(os.listdir(root)):
        mdir = os.path.join(root, module)
        if not os.path.isdir(mdir) or module == "MOMSecureCore":
            continue
        if not any(name.endswith('.swift') for _, _, names in os.walk(mdir) for name in names):
            continue
        module_count = 0
        for dirpath, dirnames, filenames in os.walk(mdir):
            dirnames.sort()
            for name in sorted(filenames):
                if not name.endswith('.swift'):
                    continue
                path = os.path.join(dirpath, name)
                text = open(path, encoding='utf-8').read()
                if 'MOMStrBox.open(' in text:
                    continue
                lines = text.splitlines(keepends=True)
                new_lines = []
                in_block = False
                in_triple = False
                changed = 0
                for line in lines:
                    if in_triple:
                        new_lines.append(line)
                        if '"""' in line:
                            in_triple = False
                        continue
                    if line.count('"""') % 2 == 1:
                        in_triple = True
                        new_lines.append(line)
                        continue
                    if in_block:
                        new_lines.append(line)
                        if '*/' in line:
                            in_block = False
                        continue
                    if '/*' in line and '*/' not in line.split('/*', 1)[1]:
                        in_block = True
                        new_lines.append(line)
                        continue
                    transformed, count = _transform_line(line)
                    new_lines.append(transformed)
                    changed += count
                if changed:
                    with open(path, 'w', encoding='utf-8') as f:
                        f.write(''.join(new_lines))
                    module_count += changed
        box_path = os.path.join(mdir, 'z_%s_strbox.swift' % secrets.token_hex(5))
        with open(box_path, 'w', encoding='utf-8') as f:
            f.write(STRING_BOX_TEMPLATE)
        modules += 1
        total += module_count
    return total, modules


if __name__ == '__main__':
    if len(sys.argv) != 2:
        print("usage: obfuscate_swift.py <SourcesDir>", file=sys.stderr)
        sys.exit(2)
    obfuscate_tree(sys.argv[1])


