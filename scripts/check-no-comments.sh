#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
exec python3 - "$@" <<'PY'
import io
import os
import re
import sys
import tokenize

SWIFT_STRING_OPEN = re.compile(r'(#*)("""|")')
HEREDOC = re.compile(r"<<(?!<)(-?)\s*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\2")


def swift_spans(t):
    spans = []
    i = 0
    n = len(t)
    stack = []
    depth = 0
    cur = None
    while i < n:
        if cur is None:
            c = t[i]
            if t.startswith("//", i):
                j = t.find("\n", i)
                j = n if j < 0 else j
                spans.append((i, j))
                i = j
                continue
            if t.startswith("/*", i):
                d = 0
                j = i
                while j < n:
                    if t.startswith("/*", j):
                        d += 1
                        j += 2
                    elif t.startswith("*/", j):
                        d -= 1
                        j += 2
                        if d == 0:
                            break
                    else:
                        j += 1
                spans.append((i, j))
                i = j
                continue
            if c in '#"':
                m = SWIFT_STRING_OPEN.match(t, i)
                if m and (c == '"' or m.group(1)):
                    cur = (len(m.group(1)), m.group(2) == '"""')
                    i = m.end()
                    continue
            if stack and c == "(":
                depth += 1
            elif stack and c == ")":
                if depth == 0:
                    cur, depth = stack.pop()
                    i += 1
                    continue
                depth -= 1
            i += 1
        else:
            hashes, multiline = cur
            escape = "\\" + "#" * hashes
            if t.startswith(escape, i):
                k = i + len(escape)
                if k < n and t[k] == "(":
                    stack.append((cur, depth))
                    cur = None
                    depth = 0
                    i = k + 1
                    continue
                i = k + 1
                continue
            close = ('"""' if multiline else '"') + "#" * hashes
            if t.startswith(close, i):
                i += len(close)
                cur = None
                continue
            if not multiline and t[i] == "\n":
                cur = None
            i += 1
    return spans


def shell_spans(t):
    spans = []
    i = 0
    n = len(t)
    stack = []
    mode = "code"
    pending_heredocs = []
    while i < n:
        c = t[i]
        if mode == "code":
            if c == "\n" and pending_heredocs:
                i += 1
                for strip_tabs, word in pending_heredocs:
                    while i < n:
                        j = t.find("\n", i)
                        j = n if j < 0 else j
                        line = t[i:j]
                        i = min(j + 1, n)
                        if (line.lstrip("\t") if strip_tabs else line) == word:
                            break
                pending_heredocs = []
                continue
            if c == "\\":
                i += 2
                continue
            if c == "#":
                prev = t[i - 1] if i > 0 else "\n"
                if prev in " \t\n;|&(":
                    j = t.find("\n", i)
                    j = n if j < 0 else j
                    spans.append((i, j))
                    i = j
                    continue
                i += 1
                continue
            if t.startswith("((", i) or t.startswith("$((", i):
                depth = 0
                j = i + (c == "$")
                while j < n:
                    depth += {"(": 1, ")": -1}.get(t[j], 0)
                    j += 1
                    if depth == 0:
                        break
                i = j
                continue
            if c == "<":
                m = HEREDOC.match(t, i)
                if m:
                    pending_heredocs.append((m.group(1) == "-", m.group(3)))
                    i = m.end()
                    continue
                if t.startswith("<<<", i):
                    i += 3
                    continue
            if c == "'":
                j = t.find("'", i + 1)
                i = n if j < 0 else j + 1
                continue
            if c == '"':
                mode = "dq"
                i += 1
                continue
            if c == "`":
                mode = "bt"
                i += 1
                continue
            if stack and c == "(":
                stack[-1][1] += 1
            elif stack and c == ")":
                if stack[-1][1] == 0:
                    mode = stack.pop()[0]
                    i += 1
                    continue
                stack[-1][1] -= 1
            elif t.startswith("$(", i):
                stack.append(["code", 0])
                i += 2
                continue
            i += 1
        elif mode == "dq":
            if c == "\\":
                i += 2
                continue
            if c == '"':
                mode = "code"
                i += 1
                continue
            if t.startswith("$(", i):
                stack.append(["dq", 0])
                mode = "code"
                i += 2
                continue
            i += 1
        elif mode == "bt":
            if c == "\\":
                i += 2
                continue
            if c == "`":
                mode = "code"
            i += 1
    return spans


def python_spans(t):
    spans = []
    offsets = [0]
    for line in t.splitlines(keepends=True):
        offsets.append(offsets[-1] + len(line))
    for tok in tokenize.generate_tokens(io.StringIO(t).readline):
        if tok.type == tokenize.COMMENT:
            (r1, c1), (r2, c2) = tok.start, tok.end
            spans.append((offsets[r1 - 1] + c1, offsets[r2 - 1] + c2))
    return spans


def hash_line_spans(t, allow_inline=True):
    spans = []
    pos = 0
    block_indent = None
    block_is_shell = False
    for line in t.splitlines(keepends=True):
        body = line.rstrip("\n")
        stripped = body.lstrip(" ")
        indent = len(body) - len(stripped)
        if block_indent is not None:
            if stripped == "" or indent > block_indent:
                if block_is_shell:
                    for a, b in shell_spans(body):
                        spans.append((pos + a, pos + b))
                pos += len(line)
                continue
            block_indent = None
        quote = None
        skip = False
        for k, ch in enumerate(body):
            if skip:
                skip = False
                continue
            if quote:
                if ch == quote == "'" and body[k + 1 : k + 2] == "'":
                    skip = True
                elif ch == quote:
                    quote = None
                continue
            if ch in "'\"" and allow_inline and (k == 0 or body[k - 1] in " \t[{,=("):
                quote = ch
                continue
            if ch == "#" and (k == 0 or (allow_inline and body[k - 1] in " \t")):
                spans.append((pos + k, pos + len(body)))
                break
        code = body
        for a, b in spans:
            if pos <= a < pos + len(body):
                code = body[: a - pos]
        if allow_inline and re.search(r":\s*[|>][-+]?\s*$", code):
            block_is_shell = re.match(r"\s*(- )?run:", code) is not None
            block_indent = len(code) - len(code.lstrip(" "))
            if code.lstrip(" ").startswith("- "):
                block_indent += 2
        pos += len(line)
    return spans


def js_spans(t):
    spans = []
    i = 0
    n = len(t)
    stack = []
    prev = ""
    while i < n:
        c = t[i]
        if t.startswith("//", i):
            j = t.find("\n", i)
            j = n if j < 0 else j
            spans.append((i, j))
            i = j
            continue
        if t.startswith("/*", i):
            j = t.find("*/", i + 2)
            j = n if j < 0 else j + 2
            spans.append((i, j))
            i = j
            continue
        if c in "'\"":
            j = i + 1
            while j < n and t[j] != c:
                j += 2 if t[j] == "\\" else 1
            i = j + 1
            prev = "a"
            continue
        if c == "`":
            j = i + 1
            while j < n:
                if t[j] == "\\":
                    j += 2
                    continue
                if t[j] == "`":
                    break
                if t.startswith("${", j):
                    stack.append(0)
                    break
                j += 1
            if j < n and t[j] == "`":
                i = j + 1
                prev = "a"
                continue
            i = j + 2
            prev = "("
            continue
        if stack and c == "{":
            stack[-1] += 1
        elif stack and c == "}":
            if stack[-1] == 0:
                stack.pop()
                j = i + 1
                while j < n:
                    if t[j] == "\\":
                        j += 2
                        continue
                    if t[j] == "`":
                        break
                    if t.startswith("${", j):
                        stack.append(0)
                        break
                    j += 1
                if j < n and t[j] == "`":
                    i = j + 1
                    prev = "a"
                else:
                    i = j + 2
                    prev = "("
                continue
            stack[-1] -= 1
        if c == "/" and (prev == "" or prev in "(,=:[!&|?{};+-*%<>~^" or prev == "kw"):
            j = i + 1
            in_class = False
            while j < n and t[j] != "\n":
                if t[j] == "\\":
                    j += 2
                    continue
                if t[j] == "[":
                    in_class = True
                elif t[j] == "]":
                    in_class = False
                elif t[j] == "/" and not in_class:
                    break
                j += 1
            i = j + 1
            prev = "a"
            continue
        if not c.isspace():
            m = re.compile(r"[A-Za-z_$][A-Za-z0-9_$]*").match(t, i)
            if m:
                word = m.group(0)
                prev = "kw" if word in ("return", "typeof", "case", "of", "in", "delete", "void", "throw", "new", "else", "do", "yield", "await") else "a"
                i = m.end()
                continue
            prev = c if not c.isalnum() else "a"
        i += 1
    return spans


def css_spans(t):
    spans = []
    i = 0
    n = len(t)
    while i < n:
        c = t[i]
        if c in "'\"":
            j = i + 1
            while j < n and t[j] != c:
                j += 2 if t[j] == "\\" else 1
            i = j + 1
            continue
        if t.startswith("/*", i):
            j = t.find("*/", i + 2)
            j = n if j < 0 else j + 2
            spans.append((i, j))
            i = j
            continue
        i += 1
    return spans


def xml_spans(t):
    return [(m.start(), m.end()) for m in re.finditer(r"<!--.*?-->", t, re.S)]


def kind_of(path):
    name = os.path.basename(path)
    if name.endswith(".swift"):
        return "swift"
    if name.endswith(".sh"):
        return "shell"
    if name.endswith(".py"):
        return "python"
    if name.endswith((".yml", ".yaml", ".toml")):
        return "yaml"
    if name in (".gitignore",):
        return "gitignore"
    if name.endswith((".js", ".mjs", ".m", ".h")):
        return "js"
    if name.endswith(".css"):
        return "css"
    if name.endswith((".html", ".entitlements", ".plist")):
        return "xml"
    return None


def spans_for(path, text):
    kind = kind_of(path)
    if kind == "swift":
        return swift_spans(text)
    if kind == "shell":
        return shell_spans(text)
    if kind == "python":
        return python_spans(text)
    if kind == "yaml":
        return hash_line_spans(text)
    if kind == "gitignore":
        return hash_line_spans(text, allow_inline=False)
    if kind == "js":
        return js_spans(text)
    if kind == "css":
        return css_spans(text)
    if kind == "xml":
        return xml_spans(text)
    return []


def allowed(path, text, span):
    a, b = span
    body = text[a:b]
    first_line = text.count("\n", 0, a) == 0
    if first_line and body.startswith("#!"):
        return True
    if first_line and path.endswith(".swift") and body.startswith("// swift-tools-version:"):
        return True
    if re.fullmatch(r"// swift-format-ignore(-file)?(: [A-Za-z, ]+)?", body):
        return True
    if re.fullmatch(r"#\s*shellcheck\s+[^#]*", body) and kind_of(path) == "shell":
        return True
    return False


def comments_in(path, text):
    return [
        (text.count("\n", 0, a) + 1, text[a:b].split("\n")[0])
        for a, b in spans_for(path, text)
        if not allowed(path, text, (a, b))
    ]


SCOPE = ["Sources", "Tests", "scripts", "bench", "Package.swift", ".github", ".gitignore"]


def tracked_files():
    import subprocess

    out = subprocess.run(
        ["git", "ls-files", "--cached", "--others", "--exclude-standard", "--"] + SCOPE,
        check=True,
        capture_output=True,
        text=True,
    ).stdout
    return [p for p in out.splitlines() if kind_of(p) and os.path.isfile(p)]


MUST_FAIL = [
    ("a.swift", "let a = 1\n// note\n"),
    ("a.swift", "/// Doc comment.\nstruct A {}\n"),
    ("a.swift", "/* block\n comment */\nlet a = 1\n"),
    ("a.swift", "let a = 1 // trailing\n"),
    ("a.swift", 'let a = "\\(b) x" // after interpolation\n'),
    ("a.swift", 'let s = """\n  text\n  """\n// after a multi-line string\n'),
    ("a.swift", "// swift-tools-version: 6.2\n// second line is not allowed\n"),
    ("a.sh", "#!/bin/bash\n# note\necho hi\n"),
    ("a.sh", "echo hi # trailing\n"),
    ("a.sh", "# shellcheck disable=SC2016 # reason\n"),
    ("a.py", "x = 1  # note\n"),
    ("a.yml", "# note\nname: CI\n"),
    ("a.yml", "on:\n  push: [main] # trailing\n"),
    ("a.yml", "steps:\n  - run: |\n      echo hi\n      # inside a run block\n"),
    ("a.yml", "name: Don't build # note\n"),
    ("a.yml", "name: 'Don''t' # note\n"),
    ("a.sh", "x=$(( 1 << n ))\n# note\nn\n"),
    ("a.js", "const a = 1; // note\n"),
    ("a.js", "/* note */ const a = 1;\n"),
    ("a.mjs", "const a = 1;\n// note\n"),
    ("a.m", "#import <A/A.h>\n// note\n"),
    ("a.h", "/* note */\n@interface A : NSObject\n@end\n"),
    ("a.css", "/* note */\nbody { color: red; }\n"),
    ("a.html", "<!-- note -->\n<p>hi</p>\n"),
    (".gitignore", "# note\n.build/\n"),
]

MUST_PASS = [
    ("Package.swift", "// swift-tools-version: 6.2\nimport PackageDescription\n"),
    ("a.swift", 'let url = "https://example.com/a//b"\n'),
    ("a.swift", "#if DEBUG\nlet a = 1\n#endif\n"),
    ("a.swift", "#expect(a == 1)\ntry #require(b)\nlet s = #selector(f)\nlet f = #file\n"),
    ("a.swift", "if #available(macOS 15, *) {}\n"),
    ("a.swift", 'let colour = "#ff0000"\nlet md = "# Heading"\n'),
    ("a.swift", 'let raw = #"a // b " c"#\n'),
    ("a.swift", 'let s = """\n    // not a comment\n    # Markdown heading\n    /* nor this */\n    """\n'),
    ("a.swift", 'let s = "\\("x // y") and \\(f("/* z */"))"\n'),
    ("a.swift", 'let s = ##"""\n  "# // "##\n  """##\n'),
    ("a.swift", "    // swift-format-ignore: NeverForceUnwrap\n    return x!\n"),
    ("a.swift", "let ratio = a / b / c\n"),
    ("a.sh", "#!/bin/bash\necho $# ${#x} \"a # b\" 'c # d' e#f\n"),
    ("a.sh", "# shellcheck source=scripts/lib/app-process.sh\n. lib.sh\n"),
    ("a.sh", "cat <<'EOF'\n# heading in a heredoc\nEOF\necho \"$(printf '%s' \"#x\")\"\n"),
    ("a.sh", "grep -q x <<<\"$y\"\n"),
    ("a.py", "#!/usr/bin/env python3\nx = '# not'\ny = \"a#b\"\n"),
    ("a.yml", 'name: "a # b"\nurl: http://x#y\ngroup: ci-${{ github.ref }}\n'),
    ("a.yml", "steps:\n  - run: |\n      echo \"$#\"\n"),
    ("a.yml", "body:\n  - type: markdown\n    value: |\n      # Heading\n"),
    ("a.yml", "x: [a, 'b # c']\ny: it's\n"),
    ("a.yml", "name: 'Don''t # x'\nrun-name: ${{ format('a # {0}', x) }}\n"),
    ("a.toml", "name=\"a # b\"\nother='a # b'\n"),
    ("a.js", 'const u = "http://x//y"; const t = `${a}//${b}`; const r = /\\/\\//g;\n'),
    ("a.mjs", 'const u = "http://x//y"; const r = /^[a-z+/]{4}"$/;\n'),
    ("a.m", '#import <A/A.h>\nNSString *u = @"http://x//y"; char q = \'"\'; int r = a / b;\n'),
    ("a.css", 'a { color: #fff; background: url("http://x/y"); }\n'),
    ("a.html", '<a href="http://x/#top">x</a>\n'),
    (".gitignore", ".build/\nnot#comment\n"),
]


def self_test():
    failures = 0
    for path, text in MUST_FAIL:
        if not comments_in(path, text):
            print(f"FAIL (missed a comment) {path}: {text!r}")
            failures += 1
    for path, text in MUST_PASS:
        found = comments_in(path, text)
        if found:
            print(f"FAIL (false alarm) {path}: {text!r} -> {found}")
            failures += 1
    total = len(MUST_FAIL) + len(MUST_PASS)
    print(f"self-test: {total - failures} of {total} cases passed")
    return 1 if failures else 0


def check(paths):
    count = 0
    for path in paths:
        with open(path, encoding="utf-8") as handle:
            text = handle.read()
        for line, body in comments_in(path, text):
            print(f"{path}:{line}: {body}")
            count += 1
    if count:
        print(f"{count} comment(s) found. Move the reason to ARCHITECTURE.md or a file in docs/decisions/.")
        return 1
    print(f"No comments in {len(paths)} files.")
    return 0


if __name__ == "__main__":
    args = sys.argv[1:]
    if args == ["--self-test"]:
        sys.exit(self_test())
    sys.exit(check(args or tracked_files()))
PY
