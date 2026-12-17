#!/usr/bin/env python3
"""Regenerate the export block of lib/scheme/internal/frontend.sld.

The shared reader + expansion frontend is one library: every top-level binding
of the sources it includes, and of its own body, is exported so that the AOT
compiler (src/compiler/main.scm), the evaluator ((scheme internal evaluator))
and the LSP analyzer all consume one definition instead of compiling their own
copy through a private include list.

    python3 tools/gen_frontend_exports.py           # rewrite the block
    python3 tools/gen_frontend_exports.py --check   # fail when it is stale

The export block lives between the two markers below inside the library's
(export ...) form; everything else in the file is hand written.
"""
import os
import sys

SLD = "lib/scheme/internal/frontend.sld"
BEGIN = "; BEGIN GENERATED EXPORTS"
END = "; END GENERATED EXPORTS"


def _skip_ws_and_comments(text, i):
    """Advance past whitespace, ';' line comments, and nested '#|...|#' blocks."""
    n = len(text)
    while i < n:
        c = text[i]
        if c.isspace():
            i += 1
        elif c == ";":
            while i < n and text[i] != "\n":
                i += 1
        elif text.startswith("#|", i):
            depth, i = 1, i + 2
            while i < n and depth:
                if text.startswith("#|", i):
                    depth += 1
                    i += 2
                elif text.startswith("|#", i):
                    depth -= 1
                    i += 2
                else:
                    i += 1
        else:
            break
    return i


def _scan_raw_token(text, i):
    """Scan one token starting at i (after ws/comments). Returns (kind, val, next_i)."""
    n = len(text)
    if i >= n:
        return None
    c = text[i]
    if text.startswith("#;", i):
        return ("datum-comment", "#;", i + 2)
    if text.startswith("#\\", i):
        j = i + 2
        if j < n:
            j += 1  # Always consume the character itself (including #\( and #\)).
            while j < n and not text[j].isspace() and text[j] not in '()[]";':
                j += 1
        return ("char", text[i:j], j)
    if c == '"':
        j = i + 1
        while j < n and text[j] != '"':
            j += 2 if text[j] == "\\" else 1
        end = min(j + 1, n)
        return ("string", text[i:end], end)
    if c == "|":
        j = i + 1
        while j < n and text[j] != "|":
            j += 2 if text[j] == "\\" else 1
        end = min(j + 1, n)
        return ("atom", text[i:end], end)
    if c in "([":
        return ("lparen", c, i + 1)
    if c in ")]":
        return ("rparen", c, i + 1)
    j = i
    while j < n and not text[j].isspace() and text[j] not in '()[]";|':
        j += 1
    return ("atom", text[i:j], j)


def skip_datum(text, i):
    """Return the index after the datum starting at i (#; datum comment)."""
    n = len(text)
    while True:
        i = _skip_ws_and_comments(text, i)
        if i >= n:
            return n
        if text.startswith("#;", i):
            i = skip_datum(text, i + 2)
            continue
        if text.startswith(",@", i):
            i += 2
            continue
        if text[i] in "'`,":
            i += 1
            continue
        tok = _scan_raw_token(text, i)
        if tok is None:
            return n
        kind, val, next_i = tok
        if kind == "atom" and val.startswith("#") and next_i < n and text[next_i] in "([":
            # Vector / bytevector / array literal prefix such as #(...) or #u8(...)
            i = next_i
            tok = _scan_raw_token(text, i)
            kind, val, next_i = tok
        if kind == "lparen":
            depth = 1
            i = next_i
            while i < n and depth > 0:
                i = _skip_ws_and_comments(text, i)
                if i >= n:
                    return n
                if text.startswith("#;", i):
                    i = skip_datum(text, i + 2)
                    continue
                inner = _scan_raw_token(text, i)
                if inner is None:
                    return n
                ikind, _, inext = inner
                if ikind == "lparen":
                    depth += 1
                elif ikind == "rparen":
                    depth -= 1
                i = inext
            return i
        return next_i


def tokenize(text):
    """Yield (kind, value) for one NPL source text.

    kind is 'lparen', 'rparen', 'atom' or 'string'.  Comments (#| ... |#,
    ; ... eol, #; datum) and character literals (#\\x) are dropped, so a walker
    never sees a paren that belongs to a comment or a string.
    """
    i, n = 0, len(text)
    while i < n:
        i = _skip_ws_and_comments(text, i)
        if i >= n:
            break
        tok = _scan_raw_token(text, i)
        if tok is None:
            break
        kind, val, next_i = tok
        if kind == "datum-comment":
            i = skip_datum(text, next_i)
        elif kind == "char":
            i = next_i
        else:
            yield (kind, val)
            i = next_i


def top_level_forms(text):
    """Yield each top-level form as a list of tokens (the head included)."""
    forms, stack = [], []
    for kind, value in tokenize(text):
        if kind == "lparen":
            stack.append([])
        elif kind == "rparen":
            if stack:
                form = stack.pop()
                if stack:
                    stack[-1].append(form)
                else:
                    forms.append(form)
        elif stack:
            stack[-1].append((kind, value))
    return forms


def form_head(form):
    return form[0][1] if form and form[0][0] == "atom" else None


def define_values_names(formals):
    """Collect binding names from a define-values formals specification."""
    if isinstance(formals, list):
        return [
            item[1]
            for item in formals
            if isinstance(item, tuple) and item[0] == "atom" and item[1] != "."
        ]
    if isinstance(formals, tuple) and formals[0] == "atom":
        return [formals[1]]
    return []


def defined_names(text):
    """Every top-level binding a form in `text` defines, in source order."""
    return names_of_tokens(top_level_forms(text))


def record_type_names(form):
    """The bindings lib/scheme/internal/frontend/derived.scm's define-record-type
    expands to: the type value, an optional constructor, the predicate, and
    one accessor (plus an optional modifier) per field."""
    names = [form[1][1]]
    rest = form[2:]
    if rest and isinstance(rest[0], list):
        constructor = rest[0]
        if constructor and constructor[0][0] == "atom":
            names.append(constructor[0][1])
        rest = rest[1:]
    if rest and rest[0][0] == "atom":
        names.append(rest[0][1])
        rest = rest[1:]
    for spec in rest:
        if not isinstance(spec, list):
            continue
        for item in spec[1:]:
            if isinstance(item, tuple) and item[0] == "atom":
                names.append(item[1])
    return names


def names_of_tokens(forms):
    """Collect every defined binding from tokenized forms, descending into begin."""
    names = []
    for form in forms:
        if not isinstance(form, list):
            continue
        head = form_head(form)
        if head == "begin":
            names.extend(names_of_tokens(form[1:]))
        elif head in ("define", "define-syntax") and len(form) > 1:
            target = form[1]
            if isinstance(target, list):
                if target and target[0][0] == "atom":
                    names.append(target[0][1])
            elif target[0] == "atom":
                names.append(target[1])
        elif head == "define-values" and len(form) > 1:
            names.extend(define_values_names(form[1]))
        elif head == "define-record-type" and len(form) > 3:
            names.extend(record_type_names(form))
    return names


def library_form(text):
    """The (define-library ...) form of a .sld file."""
    for form in top_level_forms(text):
        if form_head(form) == "define-library":
            return form
    return []


def includes_of(text):
    paths = []
    for form in library_form(text):
        if isinstance(form, list) and form_head(form) == "include":
            for item in form[1:]:
                if isinstance(item, tuple) and item[0] == "string":
                    paths.append(item[1][1:-1])
    return paths


def body_forms(text):
    """The library's own definitions: every form inside its (begin ...) parts,
    plus any definition written directly in the library form."""
    out = []
    for form in library_form(text):
        if not isinstance(form, list):
            continue
        head = form_head(form)
        if head == "begin":
            for inner in form[1:]:
                if isinstance(inner, list):
                    out.append(inner)
        elif head in ("define", "define-syntax", "define-values", "define-record-type"):
            out.append(form)
    return out


def generated_names(root):
    text = open(os.path.join(root, SLD)).read()
    base = os.path.dirname(os.path.join(root, SLD))
    names, seen = [], set()
    for path in includes_of(text):
        for name in defined_names(open(os.path.join(base, path)).read()):
            if name not in seen:
                seen.add(name)
                names.append(name)
    for name in names_of_tokens(body_forms(text)):
        if name not in seen:
            seen.add(name)
            names.append(name)
    return names


def render(names):
    lines = ["    " + BEGIN,
             "    ; %d names; regenerate with tools/gen_frontend_exports.py" % len(names)]
    lines.extend("    " + name for name in names)
    lines.append("    " + END)
    return "\n".join(lines) + "\n"


def rewrite(root, check):
    path = os.path.join(root, SLD)
    text = open(path).read()
    start = text.index(BEGIN)
    start = text.rindex("\n", 0, start) + 1
    end = text.index(END)
    end = text.index("\n", end) + 1
    if end == start:
        end = text.index("\n", text.index(END)) + 1
    block = render(generated_names(root))
    updated = text[:start] + block + text[end:]
    if check:
        if updated != text:
            sys.stderr.write("%s: generated export block is stale\n" % SLD)
            return 1
        return 0
    if updated != text:
        open(path, "w").write(updated)
    return 0


if __name__ == "__main__":
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    sys.exit(rewrite(root, "--check" in sys.argv[1:]))
